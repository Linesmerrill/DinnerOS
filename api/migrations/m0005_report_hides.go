package migrations

import (
	"context"
	"fmt"
	"log/slog"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
)

// ReportHidesID gives each report from before build 124 the hide it now
// makes.
const ReportHidesID = "report-hides-124"

// ReportHides keeps every reported recipe hidden from the household that
// reported it (build 124). A report used to hide the recipe by itself; now it
// hides it through a hide the household can undo in Household > Hidden
// Recipes, so each earlier report gets one. A flagged photo's report belongs
// to no household and gets none. Re-running writes nothing new.
func ReportHides() Migration {
	return Migration{ID: ReportHidesID, Run: func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		cur, err := db.Collection(catalog.ReportsCollection).Find(ctx,
			bson.D{{Key: "householdId", Value: bson.D{{Key: "$ne", Value: bson.NilObjectID}}}})
		if err != nil {
			return "", err
		}
		var reports []struct {
			CatalogID   bson.ObjectID `bson:"catalogId"`
			HouseholdID bson.ObjectID `bson:"householdId"`
			UserID      string        `bson:"userId,omitempty"`
			At          bson.DateTime `bson:"at"`
		}
		if err := cur.All(ctx, &reports); err != nil {
			return "", err
		}
		hides := db.Collection(catalog.HidesCollection)
		added := 0
		for _, r := range reports {
			key := bson.D{{Key: "householdId", Value: r.HouseholdID}, {Key: "catalogId", Value: r.CatalogID}}
			res, err := hides.UpdateOne(ctx, key,
				bson.D{{Key: "$setOnInsert", Value: bson.D{{Key: "userId", Value: r.UserID}, {Key: "at", Value: r.At}}}},
				options.UpdateOne().SetUpsert(true))
			if err != nil && !mongo.IsDuplicateKeyError(err) {
				return "", err
			}
			if err == nil && res.UpsertedCount > 0 {
				added++
			}
		}
		return fmt.Sprintf("hid %d reported recipes from the households that reported them (%d reports)", added, len(reports)), nil
	}}
}
