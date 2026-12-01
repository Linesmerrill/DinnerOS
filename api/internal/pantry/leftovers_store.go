package pantry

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

// LeftoversCollection holds households' leftover choices (leftovers.go): one
// document per household and ingredient key, and one with an empty key for
// the household default.
const LeftoversCollection = "pantry_leftovers"

// LeftoverStore persists leftover preferences.
type LeftoverStore interface {
	// ListLeftoverPreferences returns the household's rows, by key.
	ListLeftoverPreferences(ctx context.Context, householdID string) ([]LeftoverPreference, error)
	// PutLeftoverPreference creates or replaces the row for (HouseholdID,
	// Key).
	PutLeftoverPreference(ctx context.Context, p LeftoverPreference) (LeftoverPreference, error)
	// DeleteLeftoverPreference removes a row; ErrNotFound when there's none.
	DeleteLeftoverPreference(ctx context.Context, householdID, key string) error
}

func leftoverIndexes() []mongodb.IndexSet {
	return []mongodb.IndexSet{{
		Collection: LeftoversCollection,
		Indexes: []mongo.IndexModel{{
			Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "key", Value: 1}},
			Options: options.Index().SetUnique(true).SetName("householdId_key_unique"),
		}},
	}}
}

// LeftoverMongoStore is the MongoDB LeftoverStore.
type LeftoverMongoStore struct {
	coll *mongo.Collection
}

var _ LeftoverStore = (*LeftoverMongoStore)(nil)

// NewLeftoverMongoStore returns a store using db.
func NewLeftoverMongoStore(db *mongo.Database) *LeftoverMongoStore {
	return &LeftoverMongoStore{coll: db.Collection(LeftoversCollection)}
}

type leftoverDoc struct {
	HouseholdID bson.ObjectID  `bson:"householdId"`
	Key         string         `bson:"key"`
	Name        string         `bson:"name,omitempty"`
	Choice      string         `bson:"choice,omitempty"`
	Once        string         `bson:"once,omitempty"`
	UpdatedBy   *bson.ObjectID `bson:"updatedBy,omitempty"`
	UpdatedAt   time.Time      `bson:"updatedAt"`
}

func (d leftoverDoc) toPreference() LeftoverPreference {
	p := LeftoverPreference{
		HouseholdID: d.HouseholdID.Hex(), Key: d.Key, Name: d.Name, Choice: LeftoverChoice(d.Choice),
		Once: LeftoverOnce(d.Once), UpdatedAt: d.UpdatedAt.UTC(),
	}
	if d.UpdatedBy != nil {
		p.UpdatedBy = d.UpdatedBy.Hex()
	}
	return p
}

// ListLeftoverPreferences implements LeftoverStore.
func (s *LeftoverMongoStore) ListLeftoverPreferences(ctx context.Context, householdID string) ([]LeftoverPreference, error) {
	hh, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil, nil
	}
	cur, err := s.coll.Find(ctx, bson.D{{Key: "householdId", Value: hh}}, options.Find().SetSort(bson.D{{Key: "key", Value: 1}}))
	if err != nil {
		return nil, fmt.Errorf("find leftover preferences: %w", err)
	}
	var docs []leftoverDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, fmt.Errorf("decode leftover preferences: %w", err)
	}
	out := make([]LeftoverPreference, 0, len(docs))
	for _, d := range docs {
		out = append(out, d.toPreference())
	}
	return out, nil
}

// PutLeftoverPreference implements LeftoverStore.
func (s *LeftoverMongoStore) PutLeftoverPreference(ctx context.Context, p LeftoverPreference) (LeftoverPreference, error) {
	hh, err := mongodb.ParseID(p.HouseholdID)
	if err != nil {
		return LeftoverPreference{}, fmt.Errorf("pantry: householdId: %w", err)
	}
	d := leftoverDoc{HouseholdID: hh, Key: p.Key, Name: p.Name, Choice: string(p.Choice), Once: string(p.Once), UpdatedAt: p.UpdatedAt.UTC()}
	if p.UpdatedBy != "" {
		by, err := mongodb.ParseID(p.UpdatedBy)
		if err != nil {
			return LeftoverPreference{}, fmt.Errorf("pantry: updatedBy: %w", err)
		}
		d.UpdatedBy = &by
	}
	filter := bson.D{{Key: "householdId", Value: hh}, {Key: "key", Value: p.Key}}
	if _, err := s.coll.ReplaceOne(ctx, filter, d, options.Replace().SetUpsert(true)); err != nil {
		return LeftoverPreference{}, fmt.Errorf("put leftover preference: %w", err)
	}
	return d.toPreference(), nil
}

// DeleteLeftoverPreference implements LeftoverStore.
func (s *LeftoverMongoStore) DeleteLeftoverPreference(ctx context.Context, householdID, key string) error {
	hh, err := mongodb.ParseID(householdID)
	if err != nil {
		return ErrNotFound
	}
	res, err := s.coll.DeleteOne(ctx, bson.D{{Key: "householdId", Value: hh}, {Key: "key", Value: key}})
	if err != nil {
		return fmt.Errorf("delete leftover preference: %w", err)
	}
	if res.DeletedCount == 0 {
		return ErrNotFound
	}
	return nil
}

// errLeftoversNotConfigured means SetLeftovers wasn't called.
var errLeftoversNotConfigured = errors.New("pantry: leftover preferences are not configured")

// PurgeHousehold deletes the household's leftover choices. Account deletion
// calls it when the household's last member deletes their account. It is
// idempotent.
func (s *LeftoverMongoStore) PurgeHousehold(ctx context.Context, householdID string) error {
	return mongodb.DeleteByID(ctx, "householdId", householdID, s.coll)
}
