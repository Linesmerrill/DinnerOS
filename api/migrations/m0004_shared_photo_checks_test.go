package migrations

import (
	"bytes"
	"log/slog"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
)

func TestIntegrationSharedPhotoChecks(t *testing.T) {
	client := mongotest.Client(t)
	ctx := t.Context()
	db := client.Database()
	coll := db.Collection(catalog.RecipesCollection)
	ids := map[string]bson.ObjectID{}
	doc := func(key string, fields ...bson.E) any {
		ids[key] = bson.NewObjectID()
		return append(bson.D{{Key: "_id", Value: ids[key]}, {Key: "name", Value: key}}, fields...)
	}
	passed := bson.D{{Key: "imageUrl", Value: "https://cdn.example.com/checked.jpg"}, {Key: "status", Value: catalog.PhotoPassed}}
	if _, err := coll.InsertMany(ctx, []any{
		doc("photo", bson.E{Key: "imageUrl", Value: "https://cdn.example.com/a.jpg"}),
		doc("web-picked", bson.E{Key: "imageUrl", Value: "https://api.example.com/api/v1/recipe-photos/0123456789abcdef0123456789abcdef"}),
		doc("no photo"),
		doc("empty photo", bson.E{Key: "imageUrl", Value: ""}),
		doc("checked", bson.E{Key: "imageUrl", Value: "https://cdn.example.com/checked.jpg"}, bson.E{Key: "photoCheck", Value: passed}),
	}); err != nil {
		t.Fatal(err)
	}
	var logs bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logs, nil))
	if err := Run(ctx, db, []Migration{SharedPhotoChecks()}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	if want := "queued 2 Shared Recipes photos"; !strings.Contains(logs.String(), want) {
		t.Errorf("logs = %q, want %q", logs.String(), want)
	}
	type stored struct {
		ImageURL   string `bson:"imageUrl"`
		PhotoCheck *struct {
			ImageURL string `bson:"imageUrl"`
			Status   string `bson:"status"`
		} `bson:"photoCheck"`
	}
	read := func(key string) stored {
		var d stored
		if err := coll.FindOne(ctx, bson.D{{Key: "_id", Value: ids[key]}}).Decode(&d); err != nil {
			t.Fatal(err)
		}
		return d
	}
	for _, key := range []string{"photo", "web-picked"} {
		d := read(key)
		if d.PhotoCheck == nil || d.PhotoCheck.Status != catalog.PhotoPending || d.PhotoCheck.ImageURL != d.ImageURL {
			t.Errorf("%s: photoCheck = %+v", key, d.PhotoCheck)
		}
	}
	for _, key := range []string{"no photo", "empty photo"} {
		if d := read(key); d.PhotoCheck != nil {
			t.Errorf("%s got a check: %+v", key, d.PhotoCheck)
		}
	}
	if d := read("checked"); d.PhotoCheck == nil || d.PhotoCheck.Status != catalog.PhotoPassed {
		t.Errorf("an already-checked photo was queued again: %+v", d.PhotoCheck)
	}
	// The worker reads what it queued.
	queued, err := catalog.NewMongoStore(db).QueuedPhotoChecks(ctx, time.Now(), 10)
	if err != nil || len(queued) != 2 {
		t.Errorf("queued = %+v, %v", queued, err)
	}
}
