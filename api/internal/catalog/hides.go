package catalog

import (
	"context"
	"errors"
	"fmt"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
)

// Hidden recipes (build 124): a member hides one recipe from their
// household's Shared Recipes, with or without a report. It is kept on the
// server per household, so every member's devices stop showing it, and it is
// undone from Household > Hidden Recipes. Reporting a recipe hides it the same
// way, so a reported recipe can be shown again too; the report itself stays
// for the operators.
//
// Hiding a cook (decision 744) is separate: it hides every recipe they share.

// Hide is a household hiding one catalog recipe.
type Hide struct {
	HouseholdID string
	UserID      string
	CatalogID   string
	At          time.Time
}

// HideStore keeps hidden recipes.
type HideStore interface {
	// Add stores h; hiding a recipe twice keeps the first.
	Add(ctx context.Context, h Hide) error
	// Remove takes the household's hide of catalogID away, and reports
	// whether there was one.
	Remove(ctx context.Context, householdID, catalogID string) (bool, error)
	// List returns the household's hides, newest first.
	List(ctx context.Context, householdID string) ([]Hide, error)
}

// WithHides turns on hiding single recipes and returns s.
func (s *Service) WithHides(h HideStore) *Service {
	s.hides = h
	return s
}

var errHidesOff = errors.New("catalog: hides are not wired")

// Hide hides a catalog recipe from the household's Shared Recipes and
// returns it.
func (s *Service) Hide(ctx context.Context, householdID, userID, catalogID string) (Recipe, error) {
	if s.hides == nil {
		return Recipe{}, errHidesOff
	}
	e, err := s.store.Get(ctx, catalogID)
	if err != nil {
		return Recipe{}, err
	}
	if err := s.hides.Add(ctx, Hide{HouseholdID: householdID, UserID: userID, CatalogID: e.ID, At: s.now().UTC()}); err != nil {
		return Recipe{}, err
	}
	return e, nil
}

// Unhide shows a hidden recipe in the household's Shared Recipes again. A
// recipe that wasn't hidden is not an error.
func (s *Service) Unhide(ctx context.Context, householdID, catalogID string) error {
	if s.hides == nil {
		return errHidesOff
	}
	_, err := s.hides.Remove(ctx, householdID, catalogID)
	return err
}

// HiddenRecipe is one row of Household > Hidden Recipes.
type HiddenRecipe struct {
	CatalogID string
	Name      string
	// ImageURL is the photo Shared Recipes would show (ShownImage).
	ImageURL string
	At       time.Time
}

// Hidden lists the household's hidden recipes, newest first. A recipe no
// longer in the catalog is left out.
func (s *Service) Hidden(ctx context.Context, householdID string) ([]HiddenRecipe, error) {
	if s.hides == nil {
		return nil, errHidesOff
	}
	list, err := s.hides.List(ctx, householdID)
	if err != nil {
		return nil, err
	}
	out := make([]HiddenRecipe, 0, len(list))
	for _, h := range list {
		e, err := s.store.Get(ctx, h.CatalogID)
		if errors.Is(err, ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, err
		}
		out = append(out, HiddenRecipe{CatalogID: e.ID, Name: e.Content.Name, ImageURL: ShownImage(e), At: h.At})
	}
	return out, nil
}

// hiddenIDs are the catalog entries the household hid one by one. A failed
// read hides nothing extra.
func (s *Service) hiddenIDs(ctx context.Context, householdID string) []string {
	if s.hides == nil {
		return nil
	}
	list, err := s.hides.List(ctx, householdID)
	if err != nil {
		return nil
	}
	ids := make([]string, 0, len(list))
	for _, h := range list {
		ids = append(ids, h.CatalogID)
	}
	return ids
}

// --- MongoDB --------------------------------------------------------------------

// HidesCollection holds hidden recipes.
const HidesCollection = "catalog_hides"

// HideIndexes returns the indexes MongoHides relies on.
func HideIndexes() []mongodb.IndexSet {
	return []mongodb.IndexSet{{Collection: HidesCollection, Indexes: []mongo.IndexModel{{
		Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "catalogId", Value: 1}},
		Options: options.Index().SetUnique(true).SetName("householdId_catalogId_unique"),
	}}}}
}

// MongoHides is the MongoDB HideStore.
type MongoHides struct{ coll *mongo.Collection }

var _ HideStore = (*MongoHides)(nil)

// NewMongoHides returns a store using db.
func NewMongoHides(db *mongo.Database) *MongoHides {
	return &MongoHides{coll: db.Collection(HidesCollection)}
}

type hideDoc struct {
	HouseholdID bson.ObjectID `bson:"householdId"`
	UserID      string        `bson:"userId,omitempty"`
	CatalogID   bson.ObjectID `bson:"catalogId"`
	At          time.Time     `bson:"at"`
}

// Add implements HideStore.
func (s *MongoHides) Add(ctx context.Context, h Hide) error {
	hid, err := mongodb.ParseID(h.HouseholdID)
	if err != nil {
		return fmt.Errorf("catalog: bad household id")
	}
	cid, err := mongodb.ParseID(h.CatalogID)
	if err != nil {
		return ErrNotFound
	}
	_, err = s.coll.InsertOne(ctx, hideDoc{HouseholdID: hid, UserID: h.UserID, CatalogID: cid, At: h.At})
	if err != nil && !mongo.IsDuplicateKeyError(err) {
		return fmt.Errorf("add catalog hide: %w", err)
	}
	return nil
}

// Remove implements HideStore.
func (s *MongoHides) Remove(ctx context.Context, householdID, catalogID string) (bool, error) {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return false, nil
	}
	cid, err := mongodb.ParseID(catalogID)
	if err != nil {
		return false, nil
	}
	res, err := s.coll.DeleteOne(ctx, bson.D{{Key: "householdId", Value: hid}, {Key: "catalogId", Value: cid}})
	if err != nil {
		return false, fmt.Errorf("remove catalog hide: %w", err)
	}
	return res.DeletedCount > 0, nil
}

// List implements HideStore.
func (s *MongoHides) List(ctx context.Context, householdID string) ([]Hide, error) {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil, nil
	}
	cur, err := s.coll.Find(ctx, bson.D{{Key: "householdId", Value: hid}},
		options.Find().SetSort(bson.D{{Key: "at", Value: -1}, {Key: "_id", Value: -1}}))
	if err != nil {
		return nil, fmt.Errorf("list catalog hides: %w", err)
	}
	var docs []hideDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, fmt.Errorf("decode catalog hides: %w", err)
	}
	out := make([]Hide, 0, len(docs))
	for _, d := range docs {
		out = append(out, Hide{HouseholdID: d.HouseholdID.Hex(), UserID: d.UserID, CatalogID: d.CatalogID.Hex(), At: d.At.UTC()})
	}
	return out, nil
}

// PurgeHousehold implements account.HouseholdPurger: a deleted household's
// hidden recipes go with it.
func (s *MongoHides) PurgeHousehold(ctx context.Context, householdID string) error {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil
	}
	_, err = s.coll.DeleteMany(ctx, bson.D{{Key: "householdId", Value: hid}})
	return err
}
