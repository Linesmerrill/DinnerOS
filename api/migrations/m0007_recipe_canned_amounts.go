package migrations

import (
	"context"
	"fmt"
	"log/slog"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipeproofread"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// RecipeCannedAmountsID is the Dec 8 2026 canned amounts fix's id in
// schema_migrations.
const RecipeCannedAmountsID = "recipe-canned-amounts"

// cannedBackupTag ends the backup collections' names:
// <collection>_backup_<yyyymmdd>_cannedamounts.
const cannedBackupTag = "cannedamounts"

// RecipeCannedAmounts gives starter lines that count a can with no unit
// ("1 Black Beans") the can's ounces the other starters use, times the
// count, at every serving size, and makes a step that states the count say
// the same (recipeproofread.CannedPlan). The scope is the recipe-proofread
// migration's: the starter household's recipes and Merrill's (one household
// on production) and the Shared Recipes entries of those recipes. Other
// households' recipes are never written.
//
// Each change names the value it changes from and is written only while the
// line still holds it, so a rerun changes nothing and a line changed since
// is left alone. Before any write it copies every document it will change
// into <collection>_backup_<yyyymmdd>_cannedamounts, checked by count, and
// notes the names and counts on its schema_migrations row.
func RecipeCannedAmounts(starterHouseholdID string, now func() time.Time) Migration {
	m := Migration{ID: RecipeCannedAmountsID}
	households, err := ProofreadHouseholds(starterHouseholdID)
	if err != nil {
		m.NotReady = err.Error()
		return m
	}
	m.Run = func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		return runRecipeCannedAmounts(ctx, db, rec, log, households, now)
	}
	return m
}

func runRecipeCannedAmounts(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger,
	households []bson.ObjectID, now func() time.Time) (string, error) {
	plan, notes, err := recipeproofread.CannedPlan(ctx, db, households)
	if err != nil {
		return "", fmt.Errorf("plan: %w", err)
	}
	if err := rec.Set(ctx, "plan", fmt.Sprintf("%s (%d recipes)", plan.Name, len(plan.Recipes))); err != nil {
		return "", err
	}
	var targets []recipeproofread.Doc
	if len(plan.Recipes) > 0 {
		docs, err := recipeproofread.Gather(ctx, db, &plan, households, false)
		if err != nil {
			return "", err
		}
		targets = recipeproofread.Writable(docs)
	}
	colls := []string{recipes.RecipesCollection, catalog.RecipesCollection}
	ids := map[string][]bson.ObjectID{}
	for _, d := range targets {
		ids[d.Collection] = append(ids[d.Collection], d.ID())
	}
	var backups []string
	for _, name := range colls {
		if len(ids[name]) == 0 && rec.Doc["backup_"+name] == nil {
			continue
		}
		b, err := backUpDocs(ctx, db, rec, name, ids[name], now(), cannedBackupTag)
		if err != nil {
			return "", fmt.Errorf("backing up %s: %w", name, err)
		}
		backups = append(backups, fmt.Sprintf("%s (%d docs)", b.name, b.count))
	}
	if len(backups) > 0 {
		log.Info(fmt.Sprintf("migration %s: backed up %s", RecipeCannedAmountsID, strings.Join(backups, " and ")))
	}
	res, err := recipeproofread.Apply(ctx, db, targets, now().UTC())
	if err != nil {
		return "", err
	}
	changed := bson.D{}
	for _, name := range colls {
		changed = append(changed, bson.E{Key: name, Value: bson.D{
			{Key: "docs", Value: res.Docs[name]}, {Key: "changes", Value: res.Writes[name]}}})
	}
	if err := rec.Set(ctx, "changed", changed); err != nil {
		return "", err
	}
	if err := rec.Set(ctx, "leftAlone", res.Conflicts); err != nil {
		return "", err
	}
	person := bson.A{}
	for _, n := range notes {
		person = append(person, fmt.Sprintf("%s in %s (%s): %s", n.Item, n.Title, n.CatalogKey, n.Why))
	}
	if err := rec.Set(ctx, "needsPerson", person); err != nil {
		return "", err
	}
	if len(backups) == 0 {
		backups = []string{"none (nothing to change)"}
	}
	return fmt.Sprintf("backups %s; changed %d recipes (%d changes) and %d recipe_catalog Shared Recipes entries (%d changes, %d re-published); "+
		"%d changes left alone because the recipe changed since; %d canned items in recipes left for a person; other households' recipes not touched",
		strings.Join(backups, " and "),
		res.Docs[recipes.RecipesCollection], res.Writes[recipes.RecipesCollection],
		res.Docs[catalog.RecipesCollection], res.Writes[catalog.RecipesCollection], res.EntriesRefreshed,
		res.Conflicts, len(notes)), nil
}
