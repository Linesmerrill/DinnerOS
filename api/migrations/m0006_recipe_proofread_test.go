package migrations

import (
	"bytes"
	"context"
	"log/slog"
	"slices"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipeproofread"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// merrillHousehold is Merrill's household on production, which is also the
// starter household there (the one holding his own typed recipe).
const merrillHousehold = "6aa940907895ff325b652912"

func TestRecipeProofreadScope(t *testing.T) {
	if recipeproofread.MerrillHouseholdID != merrillHousehold {
		t.Fatalf("Merrill's household = %s", recipeproofread.MerrillHouseholdID)
	}
	if m := RecipeProofread("", time.Now); m.NotReady == "" || m.Run != nil {
		t.Fatalf("no starter household: %+v", m)
	}
	// On production the starter household is Merrill's: one household.
	hh, err := ProofreadHouseholds(merrillHousehold)
	if err != nil || len(hh) != 1 || hh[0].Hex() != merrillHousehold {
		t.Fatalf("households = %v, %v", hh, err)
	}
	other := bson.NewObjectID()
	hh, err = ProofreadHouseholds(other.Hex())
	if err != nil || len(hh) != 2 || !slices.Contains(hh, other) {
		t.Fatalf("households = %v, %v", hh, err)
	}
	ids := map[string]bool{}
	for _, m := range All(merrillHousehold, time.Now) {
		if ids[m.ID] {
			t.Errorf("id %s twice", m.ID)
		}
		ids[m.ID] = true
	}
	if !ids[RecipeProofreadID] {
		t.Error("recipe-proofread isn't in All")
	}
}

// The shipped plan loads, so the migration can't fail on its own file.
func TestTheShippedProofreadPlanLoads(t *testing.T) {
	p, hash, err := recipeproofread.Load()
	if err != nil || len(p.Recipes) < 100 || hash == "" {
		t.Fatalf("plan: %d recipes, %v", len(p.Recipes), err)
	}
}

const proofreadKey = "hellofresh:test-burgers"

var proofreadPlan = recipeproofread.Plan{Name: "test", Recipes: []recipeproofread.PlanRecipe{{CatalogKey: proofreadKey, Title: "Bacon Buckaroo Burgers", Ops: []recipeproofread.Op{
	{Op: recipeproofread.OpSetAmount, Items: []int{1}, Pattern: "unit but no amount",
		Ingredient: "Bacon", Servings: 4, Unit: "oz", Quantity: "8", RawTextFrom: "ounce Bacon", RawText: "8 ounce Bacon"},
	{Op: recipeproofread.OpSetUnit, Items: []int{2}, Pattern: "count of a packaged food with no package word",
		Ingredient: "Corn", From: "count", To: "can"},
	{Op: recipeproofread.OpEditStep, Items: []int{3}, Pattern: "step names a protein the list doesn't have",
		Step: 2, From: "Pat pork dry. Add pork.", To: "Pat chicken dry. Add chicken."},
}}}}

func proofreadRecipe(id, household bson.ObjectID, key string, extra ...bson.E) bson.D {
	ing := func(name string, amounts ...bson.D) bson.D {
		a := bson.A{}
		for _, x := range amounts {
			a = append(a, x)
		}
		return bson.D{{Key: "ingredientId", Value: bson.NewObjectID()}, {Key: "name", Value: name}, {Key: "pantryStaple", Value: false}, {Key: "amounts", Value: a}}
	}
	at := time.Date(2026, 9, 1, 0, 0, 0, 0, time.UTC)
	return append(bson.D{
		{Key: "_id", Value: id}, {Key: "householdId", Value: household}, {Key: "source", Value: "hellofresh"},
		{Key: "sourceRecipeId", Value: strings.TrimPrefix(key, "hellofresh:")}, {Key: "catalogKey", Value: key}, {Key: "name", Value: "Bacon Buckaroo Burgers"},
		{Key: "servings", Value: bson.A{2, 4}},
		{Key: "ingredients", Value: bson.A{
			ing("Bacon",
				bson.D{{Key: "servings", Value: 2}, {Key: "quantity", Value: "4"}, {Key: "quantityValue", Value: 4.0}, {Key: "unit", Value: "oz"}, {Key: "rawText", Value: "4 ounce Bacon"}},
				bson.D{{Key: "servings", Value: 4}, {Key: "unit", Value: "oz"}, {Key: "rawText", Value: "ounce Bacon"}}),
			ing("Corn",
				bson.D{{Key: "servings", Value: 2}, {Key: "quantity", Value: "1"}, {Key: "unit", Value: "count"}},
				bson.D{{Key: "servings", Value: 4}, {Key: "quantity", Value: "2"}, {Key: "unit", Value: "count"}}),
		}},
		{Key: "steps", Value: bson.A{
			bson.D{{Key: "index", Value: 1}, {Key: "text", Value: "Drain corn."}},
			bson.D{{Key: "index", Value: 2}, {Key: "text", Value: "Pat pork dry. Add pork."}},
		}},
		{Key: "timesOrdered", Value: 0}, {Key: "lastOrderedWeek", Value: ""},
		{Key: "createdAt", Value: at}, {Key: "updatedAt", Value: at},
	}, extra...)
}

type proofreadFixture struct {
	db                         *mongo.Database
	starter                    bson.ObjectID
	starterRecipe, entry       bson.ObjectID
	copy, edited, otherOwn     bson.ObjectID
	otherEntry                 bson.ObjectID
	copyBefore, otherOwnBefore bson.Raw
}

// setup makes the starter's recipe and its Shared Recipes entry, another
// household's untouched copy of it, an edited copy, and a recipe of the same
// dish only another household has, with its own Shared Recipes entry.
func proofreadSetup(t *testing.T) proofreadFixture {
	t.Helper()
	ctx := t.Context()
	db := mongotest.Client(t).Database()
	f := proofreadFixture{db: db, starter: bson.NewObjectID(), starterRecipe: bson.NewObjectID(),
		copy: bson.NewObjectID(), edited: bson.NewObjectID(), otherOwn: bson.NewObjectID()}
	other := bson.NewObjectID()
	otherKey := "hellofresh:test-burgers-2"
	coll := db.Collection(recipes.RecipesCollection)
	for _, d := range []bson.D{
		proofreadRecipe(f.starterRecipe, f.starter, proofreadKey),
		proofreadRecipe(f.copy, other, proofreadKey),
		proofreadRecipe(f.edited, bson.NewObjectID(), proofreadKey, bson.E{Key: "editedAt", Value: time.Now()}),
		proofreadRecipe(f.otherOwn, other, otherKey),
	} {
		if _, err := coll.InsertOne(ctx, d); err != nil {
			t.Fatal(err)
		}
	}
	store := recipes.NewMongoStore(db)
	for _, p := range []struct {
		hh, id bson.ObjectID
		key    string
		out    *bson.ObjectID
	}{{f.starter, f.starterRecipe, proofreadKey, &f.entry}, {other, f.otherOwn, otherKey, &f.otherEntry}} {
		r, err := store.GetRecipe(ctx, p.hh.Hex(), p.id.Hex())
		if err != nil {
			t.Fatal(err)
		}
		if _, err := catalog.NewMongoStore(db).Upsert(ctx, []catalog.Recipe{{CatalogKey: p.key, Content: catalog.Content(r)}}, time.Now()); err != nil {
			t.Fatal(err)
		}
		var e struct {
			ID bson.ObjectID `bson:"_id"`
		}
		if err := db.Collection(catalog.RecipesCollection).FindOne(ctx, bson.D{{Key: "catalogKey", Value: p.key}}).Decode(&e); err != nil {
			t.Fatal(err)
		}
		*p.out = e.ID
	}
	f.copyBefore = f.raw(t, recipes.RecipesCollection, f.copy)
	f.otherOwnBefore = f.raw(t, recipes.RecipesCollection, f.otherOwn)
	return f
}

// The test plan also fixes the dish only another household has, which must
// stay out of scope.
func (f proofreadFixture) plan() recipeproofread.Plan {
	p := proofreadPlan
	other := p.Recipes[0]
	other.CatalogKey = "hellofresh:test-burgers-2"
	p.Recipes = []recipeproofread.PlanRecipe{p.Recipes[0], other}
	return p
}

func (f proofreadFixture) migration() Migration {
	return Migration{ID: RecipeProofreadID, Run: func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		p := f.plan()
		return runRecipeProofread(ctx, db, rec, log, &p, "testhash", []bson.ObjectID{f.starter}, time.Now)
	}}
}

func (f proofreadFixture) raw(t *testing.T, coll string, id bson.ObjectID) bson.Raw {
	t.Helper()
	raw, err := f.db.Collection(coll).FindOne(t.Context(), bson.D{{Key: "_id", Value: id}}).Raw()
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

type proofreadDoc struct {
	ContentHash string `bson:"contentHash"`
	Ingredients []struct {
		Amounts []struct {
			Quantity string `bson:"quantity"`
			Unit     string `bson:"unit"`
			RawText  string `bson:"rawText"`
		} `bson:"amounts"`
	} `bson:"ingredients"`
	Steps []struct {
		Text string `bson:"text"`
	} `bson:"steps"`
}

func (f proofreadFixture) load(t *testing.T, coll string, id bson.ObjectID) proofreadDoc {
	t.Helper()
	var d proofreadDoc
	if err := bson.Unmarshal(f.raw(t, coll, id), &d); err != nil {
		t.Fatal(err)
	}
	return d
}

func proofreadFixed(d proofreadDoc) bool {
	return d.Ingredients[0].Amounts[1].Quantity == "8" && d.Ingredients[0].Amounts[1].RawText == "8 ounce Bacon" &&
		d.Ingredients[1].Amounts[0].Unit == "can" && d.Ingredients[1].Amounts[1].Unit == "can" &&
		d.Steps[1].Text == "Pat chicken dry. Add chicken."
}

func TestIntegrationRecipeProofread(t *testing.T) {
	f := proofreadSetup(t)
	ctx := t.Context()
	entryBefore := f.load(t, catalog.RecipesCollection, f.entry)
	otherEntryBefore := f.raw(t, catalog.RecipesCollection, f.otherEntry)
	var logs bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logs, nil))
	if err := Run(ctx, f.db, []Migration{f.migration()}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	day := time.Now().UTC().Format("20060102")
	recipesBackup := "recipes_backup_" + day + "_proofread"
	entriesBackup := "recipe_catalog_backup_" + day + "_proofread"
	want := "migration recipe-proofread done: backups " + recipesBackup + " (1 docs) and " + entriesBackup + " (1 docs); " +
		"changed 1 recipes (4 changes) and 1 recipe_catalog Shared Recipes entries (4 changes, 1 re-published); " +
		"0 changes left alone because the recipe changed since; other households' recipes not touched"
	if !strings.Contains(logs.String(), want) {
		t.Errorf("logs = %s\nwant %s", logs.String(), want)
	}

	// The starter's recipe and its entry are fixed, and the entry's search
	// fields re-made.
	if !proofreadFixed(f.load(t, recipes.RecipesCollection, f.starterRecipe)) {
		t.Error("starter recipe not fixed")
	}
	entry := f.load(t, catalog.RecipesCollection, f.entry)
	if !proofreadFixed(entry) || entry.ContentHash == entryBefore.ContentHash {
		t.Errorf("entry fixed %v, hash %q (was %q)", proofreadFixed(entry), entry.ContentHash, entryBefore.ContentHash)
	}
	// Other households are untouched: the untouched copy byte for byte, the
	// edited copy, the dish only they have, and its Shared Recipes entry.
	if !bytes.Equal(f.raw(t, recipes.RecipesCollection, f.copy), f.copyBefore) {
		t.Error("another household's untouched copy changed")
	}
	if proofreadFixed(f.load(t, recipes.RecipesCollection, f.edited)) {
		t.Error("an edited copy changed")
	}
	if !bytes.Equal(f.raw(t, recipes.RecipesCollection, f.otherOwn), f.otherOwnBefore) {
		t.Error("another household's recipe changed")
	}
	if !bytes.Equal(f.raw(t, catalog.RecipesCollection, f.otherEntry), otherEntryBefore) {
		t.Error("a Shared Recipes entry another household published changed")
	}

	// The backups hold exactly the documents changed, as they were.
	for _, b := range []struct {
		name string
		id   bson.ObjectID
	}{{recipesBackup, f.starterRecipe}, {entriesBackup, f.entry}} {
		if n, err := f.db.Collection(b.name).CountDocuments(ctx, bson.D{}); err != nil || n != 1 {
			t.Errorf("%s holds %d docs (%v), want 1", b.name, n, err)
		}
		var d proofreadDoc
		if err := f.db.Collection(b.name).FindOne(ctx, bson.D{{Key: "_id", Value: b.id}}).Decode(&d); err != nil {
			t.Fatalf("%s: %v", b.name, err)
		}
		if proofreadFixed(d) || d.Steps[1].Text != "Pat pork dry. Add pork." || d.Ingredients[0].Amounts[1].Quantity != "" {
			t.Errorf("%s doesn't hold the original: %+v", b.name, d)
		}
	}
	var row bson.M
	if err := f.db.Collection(Collection).FindOne(ctx, bson.D{{Key: "_id", Value: RecipeProofreadID}}).Decode(&row); err != nil {
		t.Fatal(err)
	}
	if row["status"] != "done" || row["backup_recipes"] != recipesBackup || row["backup_recipe_catalog"] != entriesBackup ||
		row["backupCount_recipes"] != int64(1) || row["backupCount_recipe_catalog"] != int64(1) {
		t.Errorf("row = %v", row)
	}

	// Run again, even with the row cleared so it runs: nothing changes.
	starterAfter := f.raw(t, recipes.RecipesCollection, f.starterRecipe)
	if err := Run(ctx, f.db, []Migration{f.migration()}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(logs.String(), "migration recipe-proofread not run: already done") {
		t.Errorf("second start: %s", logs.String())
	}
	if _, err := f.db.Collection(Collection).UpdateByID(ctx, RecipeProofreadID, bson.D{{Key: "$set", Value: bson.D{{Key: "status", Value: "failed"}}}}); err != nil {
		t.Fatal(err)
	}
	logs.Reset()
	if err := Run(ctx, f.db, []Migration{f.migration()}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(logs.String(), "changed 0 recipes (0 changes) and 0 recipe_catalog Shared Recipes entries (0 changes, 0 re-published)") {
		t.Errorf("rerun: %s", logs.String())
	}
	if !bytes.Equal(f.raw(t, recipes.RecipesCollection, f.starterRecipe), starterAfter) {
		t.Error("a rerun changed the starter recipe")
	}
	// The rerun kept the first backup, holding the originals.
	if n, _ := f.db.Collection(recipesBackup).CountDocuments(ctx, bson.D{}); n != 1 {
		t.Errorf("%s holds %d docs after the rerun", recipesBackup, n)
	}
}

// A field someone changed after it was read keeps their change: the write's
// filter no longer matches. The rest of the recipe is still fixed.
func TestIntegrationRecipeProofreadLeavesAFieldChangedSince(t *testing.T) {
	f := proofreadSetup(t)
	ctx := t.Context()
	p := f.plan()
	docs, err := recipeproofread.Gather(ctx, f.db, &p, []bson.ObjectID{f.starter}, false)
	if err != nil {
		t.Fatal(err)
	}
	targets := recipeproofread.Writable(docs)
	if len(targets) != 2 {
		t.Fatalf("targets = %d, want the starter recipe and its entry", len(targets))
	}
	if _, err := f.db.Collection(recipes.RecipesCollection).UpdateByID(ctx, f.starterRecipe,
		bson.D{{Key: "$set", Value: bson.D{{Key: "steps.1.text", Value: "Pat the pork chops dry."}}}}); err != nil {
		t.Fatal(err)
	}
	res, err := recipeproofread.Apply(ctx, f.db, targets, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if res.Conflicts != 1 || res.Writes[recipes.RecipesCollection] != 3 || res.Writes[catalog.RecipesCollection] != 4 {
		t.Errorf("result = %+v, want 3 recipe writes, 4 entry writes and 1 left alone", res)
	}
	d := f.load(t, recipes.RecipesCollection, f.starterRecipe)
	if d.Steps[1].Text != "Pat the pork chops dry." || d.Ingredients[1].Amounts[0].Unit != "can" {
		t.Errorf("recipe = %+v", d)
	}
}

// A run after a failure keeps its first backup and adds only documents it
// doesn't hold.
func TestIntegrationRecipeProofreadBackupIsKeptOnRetry(t *testing.T) {
	f := proofreadSetup(t)
	ctx := t.Context()
	coll := f.db.Collection(Collection)
	if _, err := coll.InsertOne(ctx, bson.D{{Key: "_id", Value: "t"}}); err != nil {
		t.Fatal(err)
	}
	rec := &Record{coll: coll, id: "t", Doc: bson.M{}}
	at := time.Date(2026, 12, 8, 15, 0, 0, 0, time.UTC)
	b, err := backUpDocs(ctx, f.db, rec, recipes.RecipesCollection, []bson.ObjectID{f.starterRecipe}, at, "proofread")
	if err != nil || b.name != "recipes_backup_20261208_proofread" || b.count != 1 {
		t.Fatalf("backup = %+v, %v", b, err)
	}
	// The recipe changes (as a partial run would), then a retry the next day.
	if _, err := f.db.Collection(recipes.RecipesCollection).UpdateByID(ctx, f.starterRecipe,
		bson.D{{Key: "$set", Value: bson.D{{Key: "steps.1.text", Value: "changed"}}}}); err != nil {
		t.Fatal(err)
	}
	b, err = backUpDocs(ctx, f.db, rec, recipes.RecipesCollection, []bson.ObjectID{f.starterRecipe, f.copy}, at.AddDate(0, 0, 1), "proofread")
	if err != nil || b.name != "recipes_backup_20261208_proofread" || b.count != 2 {
		t.Fatalf("retry backup = %+v, %v", b, err)
	}
	var d proofreadDoc
	if err := f.db.Collection(b.name).FindOne(ctx, bson.D{{Key: "_id", Value: f.starterRecipe}}).Decode(&d); err != nil || d.Steps[1].Text != "Pat pork dry. Add pork." {
		t.Errorf("backup lost the original: %+v %v", d, err)
	}
	if rec.Doc["backupCount_recipes"] != int64(2) {
		t.Errorf("row = %v", rec.Doc)
	}
}
