package migrations

import (
	"bytes"
	"log/slog"
	"slices"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/cuisine"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
)

// Each starter, as the meal kit filed it: a region only, which never shows,
// and a title that names no cuisine. After the fix each shows its cuisine.
func TestStarterRegionCuisinesShowACuisine(t *testing.T) {
	stored := map[string][]string{
		"Ginger Chicken & Rice Bowls":            {"East Asian"},
		"Orange and Cashew Chicken Stir-Fry":     {"Asian", "Fusion"},
		"Surinamese-Style Chicken Bami Stir-Fry": {"Latin American"},
		"Lemon-Dill Chicken Sausage Couscous":    {"Southern European"},
	}
	want := map[string]string{
		"Ginger Chicken & Rice Bowls":            "japanese",
		"Orange and Cashew Chicken Stir-Fry":     "chinese",
		"Surinamese-Style Chicken Bami Stir-Fry": "indonesian",
		"Lemon-Dill Chicken Sausage Couscous":    "mediterranean",
	}
	if len(stored) != len(starterRegionCuisines) {
		t.Fatalf("table has %d recipes, the test %d", len(starterRegionCuisines), len(stored))
	}
	for name, c := range starterRegionCuisines {
		if got := cuisine.Fill(stored[name], false, name, nil); got != nil {
			t.Errorf("%s before = %v, want none", name, got)
		}
		if got := cuisine.Fill([]string{c}, false, name, nil); !slices.Equal(got, []string{want[name]}) {
			t.Errorf("%s after = %v, want %s", name, got, want[name])
		}
		if !cuisine.IsStandard(cuisine.Canonical(c)) {
			t.Errorf("%s: %q isn't a cuisine people see", name, c)
		}
	}
}

func TestIntegrationStarterRegionCuisines(t *testing.T) {
	client := mongotest.Client(t)
	ctx := t.Context()
	db := client.Database()
	ids := map[string]bson.ObjectID{}
	doc := func(key, name string, cuisines bson.A, chosen bool) any {
		ids[key] = bson.NewObjectID()
		d := bson.D{{Key: "_id", Value: ids[key]}, {Key: "name", Value: name}, {Key: "cuisines", Value: cuisines}}
		if chosen {
			d = append(d, bson.E{Key: "cuisinesChosen", Value: true})
		}
		return d
	}
	if _, err := db.Collection("recipes").InsertMany(ctx, []any{
		doc("ginger", "Ginger Chicken & Rice Bowls", bson.A{"East Asian"}, false),
		doc("orange", "Orange and Cashew Chicken Stir-Fry", bson.A{"Asian", "Fusion"}, false),
		doc("bami", "Surinamese-Style Chicken Bami Stir-Fry", bson.A{"Latin American"}, false),
		doc("couscous", "Lemon-Dill Chicken Sausage Couscous", bson.A{"Southern European"}, false),
		// Someone picked a cuisine: left alone.
		doc("edited", "Orange and Cashew Chicken Stir-Fry", bson.A{"Thai"}, false),
		// Someone chose a region themselves: left alone.
		doc("chosen", "Ginger Chicken & Rice Bowls", bson.A{"East Asian"}, true),
		// Another recipe: not in the table.
		doc("other", "Sesame Noodle Bowls", bson.A{"East Asian"}, false),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Collection(catalog.RecipesCollection).InsertMany(ctx, []any{
		doc("entry", "Orange and Cashew Chicken Stir-Fry", bson.A{"Asian", "Fusion"}, false),
		// Not in the table, and nothing to guess from: noted as still hidden.
		doc("hidden", "Sesame Noodle Bowls", bson.A{"East Asian"}, false),
		// A region, but the title says Thai: shows, so not noted.
		doc("guessed", "Thai Basil Chicken", bson.A{"Southeast Asian"}, false),
	}); err != nil {
		t.Fatal(err)
	}
	var logs bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logs, nil))
	for range 2 { // a second start changes nothing
		if err := Run(ctx, db, []Migration{StarterRegionCuisines()}, log, time.Now); err != nil {
			t.Fatal(err)
		}
	}
	if want := "gave 4 recipes and 1 Shared Recipes entries a cuisine in place of a region; 1 Shared Recipes entries still show none"; !strings.Contains(logs.String(), want) {
		t.Errorf("logs = %q, want %q", logs.String(), want)
	}
	for _, c := range []struct {
		coll, key, want string
	}{
		{"recipes", "ginger", "Japanese"},
		{"recipes", "orange", "Chinese"},
		{"recipes", "bami", "Indonesian"},
		{"recipes", "couscous", "Mediterranean"},
		{"recipes", "edited", "Thai"},
		{"recipes", "chosen", "East Asian"},
		{"recipes", "other", "East Asian"},
		{catalog.RecipesCollection, "entry", "Chinese"},
		{catalog.RecipesCollection, "hidden", "East Asian"},
		{catalog.RecipesCollection, "guessed", "Southeast Asian"},
	} {
		var d struct {
			Cuisines []string `bson:"cuisines"`
		}
		if err := db.Collection(c.coll).FindOne(ctx, bson.D{{Key: "_id", Value: ids[c.key]}}).Decode(&d); err != nil {
			t.Fatal(err)
		}
		if got := strings.Join(d.Cuisines, ","); got != c.want {
			t.Errorf("%s %s cuisines = %q, want %q", c.coll, c.key, got, c.want)
		}
	}
	var row bson.M
	if err := db.Collection(Collection).FindOne(ctx, bson.D{{Key: "_id", Value: StarterRegionCuisinesID}}).Decode(&row); err != nil {
		t.Fatal(err)
	}
	changed, _ := row["changed"].(bson.A)
	hidden, _ := row["stillHidden"].(bson.A)
	if row["status"] != "done" || len(changed) != 5 || len(hidden) != 1 || hidden[0] != "Sesame Noodle Bowls" {
		t.Errorf("row = %v", row)
	}
	// Both collections were copied first, once, with the cuisines from before.
	day := time.Now().UTC().Format("20060102")
	for coll, want := range map[string]int64{"recipes": 7, catalog.RecipesCollection: 3} {
		name := coll + "_backup_" + day + "_regioncuisines"
		if n, err := db.Collection(name).CountDocuments(ctx, bson.D{}); err != nil || n != want {
			t.Errorf("%s holds %d docs (%v), want %d", name, n, err, want)
		}
	}
	var before struct {
		Cuisines []string `bson:"cuisines"`
	}
	if err := db.Collection("recipes_backup_"+day+"_regioncuisines").FindOne(ctx, bson.D{{Key: "_id", Value: ids["ginger"]}}).Decode(&before); err != nil || strings.Join(before.Cuisines, ",") != "East Asian" {
		t.Errorf("backed up ginger cuisines = %v (%v), want East Asian", before.Cuisines, err)
	}
	if !strings.Contains(logs.String(), "migration starter-region-cuisines: backed up recipes_backup_"+day+"_regioncuisines (7 docs)") {
		t.Errorf("logs = %q, want the backup line", logs.String())
	}
}
