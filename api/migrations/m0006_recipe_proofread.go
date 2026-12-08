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

// RecipeProofreadID is the Dec 8 2026 recipe proofread fixes' id in
// schema_migrations.
const RecipeProofreadID = "recipe-proofread"

// proofreadBackupTag ends the backup collections' names:
// <collection>_backup_<yyyymmdd>_proofread.
const proofreadBackupTag = "proofread"

// ProofreadHouseholds is the households whose recipes the proofread fixes
// change: the starter household and Merrill's (the same one on production).
func ProofreadHouseholds(starterHouseholdID string) ([]bson.ObjectID, error) {
	merrill, err := bson.ObjectIDFromHex(recipeproofread.MerrillHouseholdID)
	if err != nil {
		return nil, err
	}
	starter, err := bson.ObjectIDFromHex(strings.TrimSpace(starterHouseholdID))
	if err != nil {
		return nil, fmt.Errorf("STARTER_RECIPES_HOUSEHOLD_ID is not set")
	}
	if starter == merrill {
		return []bson.ObjectID{starter}, nil
	}
	return []bson.ObjectID{starter, merrill}, nil
}

// RecipeProofread makes the data fixes from the Dec 8 2026 recipe proofread
// (internal/recipeproofread, plan.json): amounts missing at some serving
// sizes, a can or thumb for a bare count, servings notes left in a step, and
// steps that name a protein the list doesn't have. It changes only the
// recipes of the starter household and Merrill's, and the Shared Recipes
// entries of those recipes. Other households' recipes, unedited copies of
// starters included, are never read for writing.
//
// Each change names the value it changes from and is written only while the
// document still holds it, so a rerun changes nothing and a field changed
// since is left alone. Before any write it copies every document it will
// change into <collection>_backup_<yyyymmdd>_proofread, checked by count,
// and notes the names and counts on its schema_migrations row.
func RecipeProofread(starterHouseholdID string, now func() time.Time) Migration {
	m := Migration{ID: RecipeProofreadID}
	households, err := ProofreadHouseholds(starterHouseholdID)
	if err != nil {
		m.NotReady = err.Error()
		return m
	}
	m.Run = func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		plan, hash, err := recipeproofread.Load()
		if err != nil {
			return "", fmt.Errorf("plan: %w", err)
		}
		return runRecipeProofread(ctx, db, rec, log, &plan, hash, households, now)
	}
	return m
}

func runRecipeProofread(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger,
	plan *recipeproofread.Plan, hash string, households []bson.ObjectID, now func() time.Time) (string, error) {
	if err := rec.Set(ctx, "plan", plan.Name+" "+hash); err != nil {
		return "", err
	}
	docs, err := recipeproofread.Gather(ctx, db, plan, households, false)
	if err != nil {
		return "", err
	}
	targets := recipeproofread.Writable(docs)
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
		b, err := backUpDocs(ctx, db, rec, name, ids[name], now(), proofreadBackupTag)
		if err != nil {
			return "", fmt.Errorf("backing up %s: %w", name, err)
		}
		backups = append(backups, fmt.Sprintf("%s (%d docs)", b.name, b.count))
	}
	if len(backups) > 0 {
		log.Info(fmt.Sprintf("migration %s: backed up %s", RecipeProofreadID, strings.Join(backups, " and ")))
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
	if len(backups) == 0 {
		backups = []string{"none (nothing to change)"}
	}
	return fmt.Sprintf("backups %s; changed %d recipes (%d changes) and %d recipe_catalog Shared Recipes entries (%d changes, %d re-published); "+
		"%d changes left alone because the recipe changed since; other households' recipes not touched",
		strings.Join(backups, " and "),
		res.Docs[recipes.RecipesCollection], res.Writes[recipes.RecipesCollection],
		res.Docs[catalog.RecipesCollection], res.Writes[catalog.RecipesCollection], res.EntriesRefreshed,
		res.Conflicts), nil
}

// backUpDocs copies the documents ids of collection name, whole, into
// <name>_backup_<yyyymmdd>_<tag> before they change, checks the copy's count,
// and notes its name and count on rec. A run after a failure keeps that copy
// (some of its documents may have changed since) and adds only documents it
// doesn't hold yet, which this migration hasn't touched.
func backUpDocs(ctx context.Context, db *mongo.Database, rec *Record, name string, ids []bson.ObjectID, at time.Time, tag string) (backup, error) {
	key := "backup_" + name
	src := db.Collection(name)
	b := backup{name: fmt.Sprintf("%s_backup_%s_%s", name, at.UTC().Format("20060102"), tag)}
	done, reuse := rec.Doc[key].(string)
	if reuse && done != "" {
		b.name = done
	} else if err := db.Collection(b.name).Drop(ctx); err != nil {
		return b, err
	}
	dst := db.Collection(b.name)
	missing := ids
	if reuse && done != "" && len(ids) > 0 {
		have, err := dst.Distinct(ctx, "_id", bson.D{{Key: "_id", Value: bson.D{{Key: "$in", Value: inIDs(ids)}}}}).Raw()
		if err != nil {
			return b, err
		}
		held := map[bson.ObjectID]bool{}
		vals, _ := have.Values()
		for _, v := range vals {
			if id, ok := v.ObjectIDOK(); ok {
				held[id] = true
			}
		}
		missing = nil
		for _, id := range ids {
			if !held[id] {
				missing = append(missing, id)
			}
		}
	}
	if len(missing) > 0 {
		cur, err := src.Find(ctx, bson.D{{Key: "_id", Value: bson.D{{Key: "$in", Value: inIDs(missing)}}}})
		if err != nil {
			return b, err
		}
		var docs []any
		for cur.Next(ctx) {
			docs = append(docs, bson.Raw(append([]byte(nil), cur.Current...)))
		}
		if err := cur.Err(); err != nil {
			_ = cur.Close(ctx)
			return b, err
		}
		_ = cur.Close(ctx)
		if len(docs) != len(missing) {
			return b, fmt.Errorf("found %d of the %d documents to back up", len(docs), len(missing))
		}
		if _, err := dst.InsertMany(ctx, docs); err != nil {
			return b, err
		}
	}
	held, err := dst.CountDocuments(ctx, bson.D{{Key: "_id", Value: bson.D{{Key: "$in", Value: inIDs(ids)}}}})
	if err != nil {
		return b, err
	}
	if held != int64(len(ids)) {
		return b, fmt.Errorf("%s holds %d of the %d documents about to change", b.name, held, len(ids))
	}
	if b.count, err = dst.CountDocuments(ctx, bson.D{}); err != nil {
		return b, err
	}
	if err := rec.Set(ctx, key, b.name); err != nil {
		return b, err
	}
	return b, rec.Set(ctx, "backupCount_"+name, b.count)
}

// inIDs is ids as an array for $in, empty rather than null.
func inIDs(ids []bson.ObjectID) bson.A {
	a := bson.A{}
	for _, id := range ids {
		a = append(a, id)
	}
	return a
}
