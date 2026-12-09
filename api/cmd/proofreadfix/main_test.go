package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipeproofread"
)

func TestParseNeedsNothing(t *testing.T) {
	o, err := parse([]string{"-report", "r.md"}, func(k string) string {
		if k == "STARTER_RECIPES_HOUSEHOLD_ID" {
			return recipeproofread.MerrillHouseholdID
		}
		return ""
	}, &bytes.Buffer{})
	if err != nil || o.report != "r.md" || o.starter != recipeproofread.MerrillHouseholdID {
		t.Fatalf("parse = %+v, %v", o, err)
	}
	if _, err := parse([]string{"-apply"}, func(string) string { return "" }, &bytes.Buffer{}); err == nil {
		t.Error("-apply is gone: the migration writes")
	}
}

// The report tool only reads: an empty database stays empty, and the report
// still lists what is left alone and what needs a person.
func TestIntegrationReportWritesNothing(t *testing.T) {
	db := mongotest.Client(t).Database()
	report := filepath.Join(t.TempDir(), "r.md")
	var out bytes.Buffer
	if err := runOn(t.Context(), db, "dinneros_test", options{report: report, starter: bson.NewObjectID().Hex()}, &out, time.Now); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "dry run: 0 changes in 0 documents") {
		t.Errorf("out = %s", out.String())
	}
	names, err := db.ListCollectionNames(t.Context(), bson.D{})
	if err != nil || len(names) != 0 {
		t.Errorf("collections = %v, %v", names, err)
	}
	rep, _ := os.ReadFile(report)
	if !strings.Contains(string(rep), "## Needs a person (30)") {
		t.Errorf("report:\n%.500s", rep)
	}
}

// The canned dry run only reads too, and counts a starter's bare can.
func TestIntegrationCannedReportWritesNothing(t *testing.T) {
	db := mongotest.Client(t).Database()
	starter := bson.NewObjectID()
	if _, err := db.Collection("recipes").InsertOne(t.Context(), bson.D{
		{Key: "_id", Value: bson.NewObjectID()}, {Key: "householdId", Value: starter}, {Key: "catalogKey", Value: "hellofresh:beans"},
		{Key: "name", Value: "Black Bean Tacos"},
		{Key: "ingredients", Value: bson.A{bson.D{{Key: "name", Value: "Black Beans"}, {Key: "amounts", Value: bson.A{
			bson.D{{Key: "servings", Value: 2}, {Key: "quantity", Value: "1"}, {Key: "unit", Value: "count"}},
			bson.D{{Key: "servings", Value: 4}, {Key: "quantity", Value: "2"}, {Key: "unit", Value: "count"}}}}}}},
		{Key: "steps", Value: bson.A{bson.D{{Key: "index", Value: 1}, {Key: "text", Value: "Drain 1 can black beans."}}}},
	}); err != nil {
		t.Fatal(err)
	}
	before, _ := db.Collection("recipes").FindOne(t.Context(), bson.D{}).Raw()
	report := filepath.Join(t.TempDir(), "c.md")
	var out bytes.Buffer
	if err := runOn(t.Context(), db, "dinneros_test", options{report: report, starter: starter.Hex(), canned: true}, &out, time.Now); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "dry run: starter recipes 1 (2 lines, 1 step edits)") {
		t.Errorf("out = %s", out.String())
	}
	after, _ := db.Collection("recipes").FindOne(t.Context(), bson.D{}).Raw()
	if !bytes.Equal(before, after) {
		t.Error("the dry run wrote")
	}
	names, _ := db.ListCollectionNames(t.Context(), bson.D{})
	if len(names) != 1 {
		t.Errorf("collections = %v", names)
	}
	rep, _ := os.ReadFile(report)
	if !strings.Contains(string(rep), "Drain 13.4 oz black beans.") {
		t.Errorf("report:\n%s", rep)
	}
}
