package migrations

import (
	"bytes"
	"context"
	"log/slog"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

func TestRecipeCannedAmountsIsLastAndScoped(t *testing.T) {
	if m := RecipeCannedAmounts("", time.Now); m.NotReady == "" || m.Run != nil {
		t.Fatalf("no starter household: %+v", m)
	}
	all := All(merrillHousehold, time.Now)
	if all[len(all)-2].ID != RecipeCannedAmountsID || RecipeCannedAmountsID != "recipe-canned-amounts" {
		t.Errorf("second to last migration = %s", all[len(all)-2].ID)
	}
	if all[len(all)-3].ID != RecipeProofreadID {
		t.Errorf("recipe-proofread must run before it: %s", all[len(all)-3].ID)
	}
}

func cannedMigration(starter bson.ObjectID) Migration {
	return Migration{ID: RecipeCannedAmountsID, Run: func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		return runRecipeCannedAmounts(ctx, db, rec, log, []bson.ObjectID{starter}, time.Now)
	}}
}

func cornAmounts(d proofreadDoc) [2]string {
	a := d.Ingredients[1].Amounts
	return [2]string{a[0].Quantity + " " + a[0].Unit, a[1].Quantity + " " + a[1].Unit}
}

// The proofread fixture's Corn is "1" and "2" with no unit, drained in its
// steps: one can, two cans.
func TestIntegrationRecipeCannedAmounts(t *testing.T) {
	f := proofreadSetup(t)
	ctx := t.Context()
	coll := f.db.Collection(recipes.RecipesCollection)
	// A starter whose canned item has no oz size anywhere, and one whose
	// corn is ears: both left for a person or alone.
	kidney := bson.NewObjectID()
	kd := proofreadRecipe(kidney, f.starter, "hellofresh:test-chili")
	for i, e := range kd {
		if e.Key == "ingredients" {
			kd[i].Value = bson.A{bson.D{{Key: "name", Value: "Kidney Beans"}, {Key: "amounts", Value: bson.A{
				bson.D{{Key: "servings", Value: 2}, {Key: "quantity", Value: "1"}, {Key: "unit", Value: "count"}}}}}}
		}
	}
	ears := bson.NewObjectID()
	ed := proofreadRecipe(ears, f.starter, "hellofresh:test-elote")
	for i, e := range ed {
		if e.Key == "steps" {
			ed[i].Value = bson.A{bson.D{{Key: "index", Value: 1}, {Key: "text", Value: "Shuck corn and grill the ears."}}}
		}
	}
	for _, d := range []bson.D{kd, ed} {
		if _, err := coll.InsertOne(ctx, d); err != nil {
			t.Fatal(err)
		}
	}
	kidneyBefore := f.raw(t, recipes.RecipesCollection, kidney)
	earsBefore := f.raw(t, recipes.RecipesCollection, ears)
	otherEntryBefore := f.raw(t, catalog.RecipesCollection, f.otherEntry)
	entryBefore := f.load(t, catalog.RecipesCollection, f.entry)

	var logs bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logs, nil))
	if err := Run(ctx, f.db, []Migration{cannedMigration(f.starter)}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	day := time.Now().UTC().Format("20060102")
	recipesBackup := "recipes_backup_" + day + "_cannedamounts"
	entriesBackup := "recipe_catalog_backup_" + day + "_cannedamounts"
	want := "migration recipe-canned-amounts done: backups " + recipesBackup + " (1 docs) and " + entriesBackup + " (1 docs); " +
		"changed 1 recipes (2 changes) and 1 recipe_catalog Shared Recipes entries (2 changes, 1 re-published); " +
		"0 changes left alone because the recipe changed since; 2 canned items in recipes left for a person; other households' recipes not touched"
	if !strings.Contains(logs.String(), want) {
		t.Errorf("logs = %s\nwant %s", logs.String(), want)
	}
	if got := cornAmounts(f.load(t, recipes.RecipesCollection, f.starterRecipe)); got != [2]string{"67/5 oz", "134/5 oz"} {
		t.Errorf("starter corn = %v", got)
	}
	var raw struct {
		Ingredients []struct {
			Amounts []struct {
				QuantityValue float64 `bson:"quantityValue"`
				RawText       string  `bson:"rawText"`
			} `bson:"amounts"`
		} `bson:"ingredients"`
	}
	_ = bson.Unmarshal(f.raw(t, recipes.RecipesCollection, f.starterRecipe), &raw)
	if a := raw.Ingredients[1].Amounts[1]; a.QuantityValue != 26.8 || a.RawText != "26.8 ounce Corn" {
		t.Errorf("starter corn at 4 = %+v", a)
	}
	entry := f.load(t, catalog.RecipesCollection, f.entry)
	if got := cornAmounts(entry); got != [2]string{"67/5 oz", "134/5 oz"} || entry.ContentHash == entryBefore.ContentHash {
		t.Errorf("entry corn = %v, hash re-made %v", got, entry.ContentHash != entryBefore.ContentHash)
	}
	// Other households, kidney beans and corn on the cob are untouched.
	for _, c := range []struct {
		coll   string
		id     bson.ObjectID
		before bson.Raw
		what   string
	}{
		{recipes.RecipesCollection, f.copy, f.copyBefore, "another household's copy"},
		{recipes.RecipesCollection, f.otherOwn, f.otherOwnBefore, "another household's recipe"},
		{catalog.RecipesCollection, f.otherEntry, otherEntryBefore, "another household's Shared Recipes entry"},
		{recipes.RecipesCollection, kidney, kidneyBefore, "kidney beans with no size"},
		{recipes.RecipesCollection, ears, earsBefore, "corn on the cob"},
	} {
		if !bytes.Equal(f.raw(t, c.coll, c.id), c.before) {
			t.Errorf("%s changed", c.what)
		}
	}
	if got := cornAmounts(f.load(t, recipes.RecipesCollection, f.edited)); got != [2]string{"1 count", "2 count"} {
		t.Errorf("edited copy corn = %v", got)
	}
	// The backups hold the originals.
	var d proofreadDoc
	if err := f.db.Collection(recipesBackup).FindOne(ctx, bson.D{{Key: "_id", Value: f.starterRecipe}}).Decode(&d); err != nil || cornAmounts(d) != [2]string{"1 count", "2 count"} {
		t.Errorf("backup = %+v, %v", d, err)
	}
	var row bson.M
	if err := f.db.Collection(Collection).FindOne(ctx, bson.D{{Key: "_id", Value: RecipeCannedAmountsID}}).Decode(&row); err != nil {
		t.Fatal(err)
	}
	if row["status"] != "done" || row["backup_recipes"] != recipesBackup || row["backupCount_recipe_catalog"] != int64(1) {
		t.Errorf("row = %v", row)
	}
	if p, _ := row["needsPerson"].(bson.A); len(p) != 2 || !strings.Contains(p[0].(string), "Corn") || !strings.Contains(p[0].(string), "ears") || !strings.Contains(p[1].(string), "Kidney Beans") {
		t.Errorf("needsPerson = %v", row["needsPerson"])
	}

	// A rerun with the row cleared plans and changes nothing.
	after := f.raw(t, recipes.RecipesCollection, f.starterRecipe)
	if _, err := f.db.Collection(Collection).UpdateByID(ctx, RecipeCannedAmountsID, bson.D{{Key: "$set", Value: bson.D{{Key: "status", Value: "failed"}}}}); err != nil {
		t.Fatal(err)
	}
	logs.Reset()
	if err := Run(ctx, f.db, []Migration{cannedMigration(f.starter)}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(logs.String(), "changed 0 recipes (0 changes) and 0 recipe_catalog Shared Recipes entries (0 changes, 0 re-published)") {
		t.Errorf("rerun: %s", logs.String())
	}
	if !bytes.Equal(f.raw(t, recipes.RecipesCollection, f.starterRecipe), after) {
		t.Error("a rerun changed the starter recipe")
	}
	if n, _ := f.db.Collection(recipesBackup).CountDocuments(ctx, bson.D{}); n != 1 {
		t.Errorf("%s holds %d docs after the rerun", recipesBackup, n)
	}
}
