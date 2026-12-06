package recommendations

import (
	"context"
	"errors"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
)

// UseIngredientsCollection holds each week's "Use these ingredients" list:
// the pantry items the household asked Autopilot to cook with.
const UseIngredientsCollection = "autopilot_use_ingredients"

// UseIngredientStore persists each week's chosen pantry items. It is kept
// apart from the week context, so changing or clearing the context never
// touches it.
type UseIngredientStore interface {
	// GetUseIngredients returns a week's chosen pantry item IDs in the order
	// they were chosen, or nil when there are none.
	GetUseIngredients(ctx context.Context, householdID, week string) ([]string, error)
	// SaveUseIngredients replaces a week's list. An empty list deletes it.
	SaveUseIngredients(ctx context.Context, householdID, week string, pantryItemIDs []string, userID string, at time.Time) error
	// DeleteUseIngredients removes a week's list; it is not an error when
	// there is none.
	DeleteUseIngredients(ctx context.Context, householdID, week string) error
}

var _ UseIngredientStore = (*MongoStore)(nil)

func useIngredientsIndexes() mongodb.IndexSet {
	return mongodb.IndexSet{Collection: UseIngredientsCollection, Indexes: []mongo.IndexModel{{
		Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "week", Value: 1}},
		Options: options.Index().SetUnique(true).SetName("householdId_week_unique"),
	}}}
}

type useIngredientsDoc struct {
	HouseholdID   bson.ObjectID `bson:"householdId"`
	Week          string        `bson:"week"`
	PantryItemIDs []string      `bson:"pantryItemIds"`
	UpdatedBy     bson.ObjectID `bson:"updatedBy"`
	UpdatedAt     time.Time     `bson:"updatedAt"`
}

// GetUseIngredients implements UseIngredientStore.
func (s *MongoStore) GetUseIngredients(ctx context.Context, householdID, week string) ([]string, error) {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil, nil
	}
	var d useIngredientsDoc
	err = s.useIngredients.FindOne(ctx, bson.D{{Key: "householdId", Value: hid}, {Key: "week", Value: week}}).Decode(&d)
	if err = translate(err); errors.Is(err, ErrNotFound) {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	return d.PantryItemIDs, nil
}

// SaveUseIngredients implements UseIngredientStore.
func (s *MongoStore) SaveUseIngredients(ctx context.Context, householdID, week string, pantryItemIDs []string, userID string, at time.Time) error {
	if len(pantryItemIDs) == 0 {
		return s.DeleteUseIngredients(ctx, householdID, week)
	}
	var in ids
	d := useIngredientsDoc{
		HouseholdID: in.parse("household id", householdID), Week: week, PantryItemIDs: pantryItemIDs,
		UpdatedBy: in.parse("updated by", userID), UpdatedAt: at,
	}
	if in.err != nil {
		return in.err
	}
	filter := bson.D{{Key: "householdId", Value: d.HouseholdID}, {Key: "week", Value: week}}
	_, err := s.useIngredients.ReplaceOne(ctx, filter, d, options.Replace().SetUpsert(true))
	if errors.Is(translate(err), ErrConflict) {
		// Two first saves raced; the retry replaces the winner's.
		_, err = s.useIngredients.ReplaceOne(ctx, filter, d, options.Replace().SetUpsert(true))
	}
	return translate(err)
}

// DeleteUseIngredients implements UseIngredientStore.
func (s *MongoStore) DeleteUseIngredients(ctx context.Context, householdID, week string) error {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil
	}
	_, err = s.useIngredients.DeleteOne(ctx, bson.D{{Key: "householdId", Value: hid}, {Key: "week", Value: week}})
	return translate(err)
}
