package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

const testKey = "hellofresh:test-burgers"

func testPlan(t *testing.T) []byte {
	t.Helper()
	p := Plan{Name: "test", Recipes: []PlanRecipe{{CatalogKey: testKey, Title: "Bacon Buckaroo Burgers", Ops: []Op{
		withItems(opAmount, 1, "unit but no amount"),
		withItems(opUnit, 2, "count of a packaged food with no package word"),
		withItems(opStep, 3, "step names a protein the list doesn't have"),
	}}}}
	raw, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func withItems(op Op, n int, pattern string) Op {
	op.Items, op.Pattern = []int{n}, pattern
	return op
}

func recipeDoc(id, household bson.ObjectID, extra ...bson.E) bson.D {
	ing := func(name string, amounts ...bson.D) bson.D {
		a := bson.A{}
		for _, x := range amounts {
			a = append(a, x)
		}
		return bson.D{{Key: "ingredientId", Value: bson.NewObjectID()}, {Key: "name", Value: name}, {Key: "pantryStaple", Value: false}, {Key: "amounts", Value: a}}
	}
	doc := bson.D{
		{Key: "_id", Value: id}, {Key: "householdId", Value: household}, {Key: "source", Value: "hellofresh"},
		{Key: "sourceRecipeId", Value: "test-burgers"}, {Key: "catalogKey", Value: testKey}, {Key: "name", Value: "Bacon Buckaroo Burgers"},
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
		{Key: "createdAt", Value: time.Date(2026, 9, 1, 0, 0, 0, 0, time.UTC)}, {Key: "updatedAt", Value: time.Date(2026, 9, 1, 0, 0, 0, 0, time.UTC)},
	}
	return append(doc, extra...)
}

type fixture struct {
	db                                   *mongo.Database
	starter, other                       bson.ObjectID
	starterID, copyID, editedID, entryID bson.ObjectID
}

func setup(t *testing.T) fixture {
	t.Helper()
	ctx := context.Background()
	db := mongotest.Client(t).Database()
	f := fixture{db: db, starter: bson.NewObjectID(), other: bson.NewObjectID(),
		starterID: bson.NewObjectID(), copyID: bson.NewObjectID(), editedID: bson.NewObjectID()}
	coll := db.Collection(recipes.RecipesCollection)
	for _, d := range []bson.D{
		recipeDoc(f.starterID, f.starter),
		recipeDoc(f.copyID, f.other),
		recipeDoc(f.editedID, bson.NewObjectID(), bson.E{Key: "editedAt", Value: time.Now()}),
	} {
		if _, err := coll.InsertOne(ctx, d); err != nil {
			t.Fatal(err)
		}
	}
	// The Shared Recipes entry, published the way the API does it.
	store := recipes.NewMongoStore(db)
	r, err := store.GetRecipe(ctx, f.starter.Hex(), f.starterID.Hex())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := catalog.NewMongoStore(db).Upsert(ctx, []catalog.Recipe{{CatalogKey: testKey, Content: catalog.Content(r)}}, time.Now()); err != nil {
		t.Fatal(err)
	}
	var e struct {
		ID bson.ObjectID `bson:"_id"`
	}
	if err := db.Collection(catalog.RecipesCollection).FindOne(ctx, bson.D{{Key: "catalogKey", Value: testKey}}).Decode(&e); err != nil {
		t.Fatal(err)
	}
	f.entryID = e.ID
	return f
}

func usePlan(t *testing.T, raw []byte) {
	old := planJSON
	planJSON = raw
	t.Cleanup(func() { planJSON = old })
}

func (f fixture) run(t *testing.T, o options) (string, error) {
	t.Helper()
	o.starter = f.starter.Hex()
	if o.maxAge == 0 {
		o.maxAge = time.Hour
	}
	var out bytes.Buffer
	err := runOn(context.Background(), f.db, "dinneros_test", o, &out, time.Now)
	return out.String(), err
}

func (f fixture) load(t *testing.T, coll string, id bson.ObjectID) target {
	t.Helper()
	var d target
	if err := f.db.Collection(coll).FindOne(context.Background(), bson.D{{Key: "_id", Value: id}}).Decode(&d); err != nil {
		t.Fatal(err)
	}
	return d
}

func fixed(d target) bool {
	return d.Ingredients[0].Amounts[1].Quantity == "8" && d.Ingredients[0].Amounts[1].RawText == "8 ounce Bacon" &&
		d.Ingredients[1].Amounts[0].Unit == "can" && d.Ingredients[1].Amounts[1].Unit == "can" &&
		d.Steps[1].Text == "Pat chicken dry. Add chicken."
}

func TestIntegrationDryRunBackupApplyAgainAndRestore(t *testing.T) {
	f := setup(t)
	usePlan(t, testPlan(t))
	dir := t.TempDir()
	backup := filepath.Join(dir, "backup.jsonl")
	report := filepath.Join(dir, "report.md")
	entryBefore := entryHash(t, f)

	// Apply refuses without a backup.
	if _, err := f.run(t, options{apply: true}); err == nil {
		t.Fatal("apply ran without a backup")
	}
	if _, err := f.run(t, options{apply: true, backup: filepath.Join(dir, "missing.jsonl")}); err == nil {
		t.Fatal("apply ran with a missing backup")
	}

	// The dry run writes nothing but the backup and the report.
	out, err := f.run(t, options{backup: backup, report: report})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out, "dry run: 8 changes in 2 documents") {
		t.Errorf("dry run said:\n%s", out)
	}
	if fixed(f.load(t, recipes.RecipesCollection, f.starterID)) {
		t.Fatal("dry run wrote")
	}
	h, lines, err := readBackup(backup)
	if err != nil || h.Docs != 2 || len(lines) != 2 {
		t.Fatalf("backup = %+v, %d lines, %v", h, len(lines), err)
	}
	if info, _ := os.Stat(backup); info.Mode().Perm() != 0o600 {
		t.Errorf("backup mode = %v", info.Mode())
	}
	rep, _ := os.ReadFile(report)
	if !strings.Contains(string(rep), "Pat pork* dry") && !strings.Contains(string(rep), "…Pat pork dry. Add pork.…") {
		t.Errorf("report doesn't show the step change:\n%s", rep)
	}
	if strings.Contains(string(rep), f.other.Hex()) || strings.Contains(string(rep), f.copyID.Hex()) {
		t.Error("report names another household's recipe")
	}
	// A dry run won't overwrite a backup.
	if _, err := f.run(t, options{backup: backup}); err == nil {
		t.Error("dry run overwrote a backup")
	}

	// Apply.
	out, err = f.run(t, options{apply: true, backup: backup})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out, "applied 8 changes to 2 documents (1 Shared Recipes entries re-published)") {
		t.Errorf("apply said:\n%s", out)
	}
	if !fixed(f.load(t, recipes.RecipesCollection, f.starterID)) || !fixed(f.load(t, catalog.RecipesCollection, f.entryID)) {
		t.Fatal("starter or entry not fixed")
	}
	if entryHash(t, f) == entryBefore {
		t.Error("the entry's content hash wasn't refreshed")
	}
	// Other households' copies are untouched without -copies.
	if fixed(f.load(t, recipes.RecipesCollection, f.copyID)) || fixed(f.load(t, recipes.RecipesCollection, f.editedID)) {
		t.Fatal("a household's copy changed")
	}

	// A second run finds nothing to change.
	out, err = f.run(t, options{})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out, "dry run: 0 changes in 0 documents") {
		t.Errorf("second dry run said:\n%s", out)
	}
	out, err = f.run(t, options{apply: true, backup: backup})
	if err != nil || !strings.Contains(out, "nothing to change") {
		t.Errorf("second apply: %v\n%s", err, out)
	}

	// Restore puts both documents back as they were.
	if _, err := f.run(t, options{restore: backup, apply: true}); err != nil {
		t.Fatal(err)
	}
	if fixed(f.load(t, recipes.RecipesCollection, f.starterID)) || fixed(f.load(t, catalog.RecipesCollection, f.entryID)) {
		t.Fatal("restore left the fixes")
	}
	if entryHash(t, f) != entryBefore {
		t.Error("restore didn't put the entry back")
	}
}

func entryHash(t *testing.T, f fixture) string {
	var e struct {
		ContentHash string `bson:"contentHash"`
	}
	if err := f.db.Collection(catalog.RecipesCollection).FindOne(context.Background(), bson.D{{Key: "_id", Value: f.entryID}}).Decode(&e); err != nil {
		t.Fatal(err)
	}
	return e.ContentHash
}

func TestIntegrationCopiesOnlyWhenAskedAndNeverEdited(t *testing.T) {
	f := setup(t)
	usePlan(t, testPlan(t))
	backup := filepath.Join(t.TempDir(), "backup.jsonl")
	out, err := f.run(t, options{backup: backup, copies: true})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out, "dry run: 12 changes in 3 documents") {
		t.Errorf("dry run with copies said:\n%s", out)
	}
	if _, err := f.run(t, options{apply: true, backup: backup, copies: true}); err != nil {
		t.Fatal(err)
	}
	if !fixed(f.load(t, recipes.RecipesCollection, f.copyID)) {
		t.Error("unedited copy not fixed with -copies")
	}
	if fixed(f.load(t, recipes.RecipesCollection, f.editedID)) {
		t.Error("an edited copy changed")
	}
}

func TestIntegrationApplyRefusesABackupThatDoesNotCoverTheRun(t *testing.T) {
	f := setup(t)
	usePlan(t, testPlan(t))
	dir := t.TempDir()
	// A backup made without copies doesn't cover a run with them.
	small := filepath.Join(dir, "small.jsonl")
	if _, err := f.run(t, options{backup: small}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.run(t, options{apply: true, backup: small, copies: true}); err == nil || !strings.Contains(err.Error(), "doesn't hold") {
		t.Errorf("apply with a partial backup: %v", err)
	}
	// An old backup is refused.
	if _, err := f.run(t, options{apply: true, backup: small, maxAge: time.Nanosecond}); err == nil || !strings.Contains(err.Error(), "older than") {
		t.Errorf("apply with an old backup: %v", err)
	}
	if fixed(f.load(t, recipes.RecipesCollection, f.starterID)) {
		t.Error("a refused apply wrote")
	}
}

// A recipe changed between the dry run and the apply keeps the change: the
// write's filter no longer matches.
func TestIntegrationApplyLeavesAFieldChangedSinceTheDryRun(t *testing.T) {
	f := setup(t)
	usePlan(t, testPlan(t))
	backup := filepath.Join(t.TempDir(), "backup.jsonl")
	ctx := context.Background()
	p, _, _ := loadPlan(planJSON)
	docs, err := gather(ctx, f.db, &p, f.starter)
	if err != nil {
		t.Fatal(err)
	}
	targets := writable(docs, false)
	if err := writeBackup(ctx, f.db, backup, targets, backupHeader{Database: "dinneros_test", CreatedAt: time.Now()}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.db.Collection(recipes.RecipesCollection).UpdateByID(ctx, f.starterID,
		bson.D{{Key: "$set", Value: bson.D{{Key: "steps.1.text", Value: "Pat the pork chops dry."}}}}); err != nil {
		t.Fatal(err)
	}
	res, err := applyDocs(ctx, f.db, targets, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if res.Conflicts != 1 || res.Writes != 7 {
		t.Errorf("result = %+v, want 7 writes and 1 conflict", res)
	}
	if got := f.load(t, recipes.RecipesCollection, f.starterID).Steps[1].Text; got != "Pat the pork chops dry." {
		t.Errorf("step = %q", got)
	}
}
