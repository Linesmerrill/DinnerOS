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

func TestIntegrationReportHides(t *testing.T) {
	client := mongotest.Client(t)
	ctx := t.Context()
	db := client.Database()
	if err := client.EnsureIndexes(ctx, catalog.HideIndexes()...); err != nil {
		t.Fatal(err)
	}
	recipe, other := bson.NewObjectID(), bson.NewObjectID()
	ada, bob := bson.NewObjectID(), bson.NewObjectID()
	at := time.Date(2026, 11, 1, 12, 0, 0, 0, time.UTC)
	if _, err := db.Collection(catalog.ReportsCollection).InsertMany(ctx, []any{
		bson.D{{Key: "catalogId", Value: recipe}, {Key: "householdId", Value: ada}, {Key: "userId", Value: "u1"}, {Key: "reason", Value: "spam"}, {Key: "at", Value: at}},
		bson.D{{Key: "catalogId", Value: recipe}, {Key: "householdId", Value: bob}, {Key: "reason", Value: "other"}, {Key: "at", Value: at}},
		bson.D{{Key: "catalogId", Value: other}, {Key: "householdId", Value: ada}, {Key: "reason", Value: "spam"}, {Key: "at", Value: at}},
		// A flagged photo's report belongs to no household.
		bson.D{{Key: "catalogId", Value: other}, {Key: "householdId", Value: bson.NilObjectID}, {Key: "reason", Value: catalog.PhotoFlaggedReason}, {Key: "at", Value: at}},
	}); err != nil {
		t.Fatal(err)
	}
	// Ada already hid the other recipe herself.
	if err := catalog.NewMongoHides(db).Add(ctx, catalog.Hide{HouseholdID: ada.Hex(), CatalogID: other.Hex(), At: at.Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	var logs bytes.Buffer
	if err := Run(ctx, db, []Migration{ReportHides()}, slog.New(slog.NewTextHandler(&logs, nil)), time.Now); err != nil {
		t.Fatal(err)
	}
	if want := "hid 2 reported recipes from the households that reported them (3 reports)"; !strings.Contains(logs.String(), want) {
		t.Errorf("logs = %q, want %q", logs.String(), want)
	}
	hides := catalog.NewMongoHides(db)
	adaList, _ := hides.List(ctx, ada.Hex())
	bobList, _ := hides.List(ctx, bob.Hex())
	if len(adaList) != 2 || len(bobList) != 1 || bobList[0].CatalogID != recipe.Hex() {
		t.Errorf("ada = %+v, bob = %+v", adaList, bobList)
	}
	for _, h := range adaList {
		if h.CatalogID == recipe.Hex() && (h.UserID != "u1" || !h.At.Equal(at)) {
			t.Errorf("ada's hide = %+v; want the report's member and time", h)
		}
		if h.CatalogID == other.Hex() && !h.At.Equal(at.Add(time.Hour)) {
			t.Errorf("ada's own hide was changed: %+v", h)
		}
	}
	if list, _ := hides.List(ctx, bson.NilObjectID.Hex()); len(list) != 0 {
		t.Errorf("the system got hides: %+v", list)
	}
}
