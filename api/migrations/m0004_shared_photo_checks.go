package migrations

import (
	"context"
	"fmt"
	"log/slog"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
)

// SharedPhotoChecksID queues the explicit-image check for Shared Recipes
// entries shared before it existed.
const SharedPhotoChecksID = "shared-photo-checks-124"

// photoQueueBatch is how many entries one write queues.
const photoQueueBatch = 500

// SharedPhotoChecks queues every Shared Recipes entry with a photo and no
// check yet (build 124). It only marks them pending: the server's check
// worker does the checking, one photo at a time at its rate limit (200 ms
// apart with Vision), so a large catalog can't run past the quota. Until a
// photo passes, Shared Recipes shows placeholder art for it.
func SharedPhotoChecks() Migration {
	return Migration{ID: SharedPhotoChecksID, Run: func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		// A dated copy of Shared Recipes first, checked by count, once (Merrill's rule for data changes).
		b, err := backUpAs(ctx, db, rec, catalog.RecipesCollection, time.Now(), "photochecks")
		if err != nil {
			return "", fmt.Errorf("backing up %s: %w", catalog.RecipesCollection, err)
		}
		log.Info(fmt.Sprintf("migration %s: backed up %s (%d docs)", SharedPhotoChecksID, b.name, b.count))
		coll := db.Collection(catalog.RecipesCollection)
		queued := 0
		for {
			cur, err := coll.Find(ctx, catalog.QueuePhotoChecksFilter(),
				options.Find().SetProjection(bson.D{{Key: "_id", Value: 1}}).SetLimit(photoQueueBatch))
			if err != nil {
				return "", err
			}
			var docs []struct {
				ID bson.ObjectID `bson:"_id"`
			}
			if err := cur.All(ctx, &docs); err != nil {
				return "", err
			}
			if len(docs) == 0 {
				break
			}
			ids := make(bson.A, 0, len(docs))
			for _, d := range docs {
				ids = append(ids, d.ID)
			}
			filter := append(catalog.QueuePhotoChecksFilter(), bson.E{Key: "_id", Value: bson.D{{Key: "$in", Value: ids}}})
			res, err := coll.UpdateMany(ctx, filter, catalog.QueuePhotoChecksUpdate())
			if err != nil {
				return "", err
			}
			queued += int(res.ModifiedCount)
			if err := rec.Set(ctx, "queued", queued); err != nil {
				return "", err
			}
		}
		return fmt.Sprintf("backup %s (%d docs); queued %d Shared Recipes photos for the explicit-image check", b.name, b.count, queued), nil
	}}
}
