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
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// ChipotleChiliPowderID is the chipotle rename's id in schema_migrations.
const ChipotleChiliPowderID = "chipotle-chili-powder"

// chipotleBackupTag ends the backup collections' names:
// <collection>_backup_<yyyymmdd>_chipotle.
const chipotleBackupTag = "chipotle"

const (
	chipotleOld = "Chipotle Powder"
	chipotleNew = "Chipotle Chili Powder"
)

// ChipotleChiliPowder renames the recipe ingredient lines called "Chipotle
// Powder" to "Chipotle Chili Powder", the one name used everywhere. The scope
// is the recipe-proofread migration's: the starter household's recipes and
// Merrill's, and the Shared Recipes entries of those recipes. Other
// households' recipes are never written.
//
// Each rename is written only while the line still says "Chipotle Powder", so
// a rerun changes nothing. Before any write it copies every document it will
// change into <collection>_backup_<yyyymmdd>_chipotle, checked by count.
func ChipotleChiliPowder(starterHouseholdID string, now func() time.Time) Migration {
	m := Migration{ID: ChipotleChiliPowderID}
	households, err := ProofreadHouseholds(starterHouseholdID)
	if err != nil {
		m.NotReady = err.Error()
		return m
	}
	m.Run = func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		return runChipotleChiliPowder(ctx, db, rec, log, households, now)
	}
	return m
}

// ChipotleDoc is one document with lines to rename.
type ChipotleDoc struct {
	Collection string
	ID         bson.ObjectID
	// Lines is how many ingredient lines it renames.
	Lines int
	// updates are the guarded writes: a filter on the old name, and the $set.
	updates []chipotleUpdate
}

type chipotleUpdate struct{ filter, set bson.D }

// ChipotlePlan reads, and only reads, the documents with a "Chipotle Powder"
// line in the households' recipes and in the Shared Recipes entries of those
// recipes.
func ChipotlePlan(ctx context.Context, db *mongo.Database, households []bson.ObjectID) ([]ChipotleDoc, error) {
	hh := inIDs(households)
	var out []ChipotleDoc
	collect := func(coll string, filter bson.D) (bson.A, error) {
		cur, err := db.Collection(coll).Find(ctx, filter)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", coll, err)
		}
		defer cur.Close(ctx)
		keys := bson.A{}
		for cur.Next(ctx) {
			var doc bson.M
			if err := cur.Decode(&doc); err != nil {
				return nil, fmt.Errorf("%s: %w", coll, err)
			}
			if k, _ := doc["catalogKey"].(string); k != "" {
				keys = append(keys, k)
			}
			id, _ := doc["_id"].(bson.ObjectID)
			if d, ok := chipotleFix(doc); ok {
				d.Collection, d.ID = coll, id
				out = append(out, d)
			}
		}
		return keys, cur.Err()
	}
	owned, err := collect(recipes.RecipesCollection, bson.D{{Key: "householdId", Value: bson.D{{Key: "$in", Value: hh}}}})
	if err != nil {
		return nil, err
	}
	if len(owned) > 0 {
		if _, err := collect(catalog.RecipesCollection, bson.D{{Key: "catalogKey", Value: bson.D{{Key: "$in", Value: owned}}}}); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// chipotleFix is the guarded renames for one document, or false when it has
// no "Chipotle Powder" line. The name match ignores case and spacing; the
// guard in the write is the exact text read.
func chipotleFix(doc bson.M) (ChipotleDoc, bool) {
	var d ChipotleDoc
	ings, _ := doc["ingredients"].(bson.A)
	for i, raw := range ings {
		ing, ok := asM(raw)
		if !ok {
			continue
		}
		name, _ := ing["name"].(string)
		if !strings.EqualFold(strings.Join(strings.Fields(name), " "), chipotleOld) {
			continue
		}
		prefix := fmt.Sprintf("ingredients.%d", i)
		set := bson.D{{Key: prefix + ".name", Value: chipotleNew}}
		amounts, _ := ing["amounts"].(bson.A)
		for j, a := range amounts {
			amount, ok := asM(a)
			if !ok {
				continue
			}
			if text, _ := amount["rawText"].(string); strings.Contains(strings.ToLower(text), strings.ToLower(chipotleOld)) {
				at := strings.Index(strings.ToLower(text), strings.ToLower(chipotleOld))
				set = append(set, bson.E{Key: fmt.Sprintf("%s.amounts.%d.rawText", prefix, j),
					Value: text[:at] + chipotleNew + text[at+len(chipotleOld):]})
			}
		}
		d.updates = append(d.updates, chipotleUpdate{filter: bson.D{{Key: prefix + ".name", Value: name}}, set: set})
		d.Lines++
	}
	return d, d.Lines > 0
}

func runChipotleChiliPowder(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger,
	households []bson.ObjectID, now func() time.Time) (string, error) {
	docs, err := ChipotlePlan(ctx, db, households)
	if err != nil {
		return "", fmt.Errorf("plan: %w", err)
	}
	colls := []string{recipes.RecipesCollection, catalog.RecipesCollection}
	ids := map[string][]bson.ObjectID{}
	for _, d := range docs {
		ids[d.Collection] = append(ids[d.Collection], d.ID)
	}
	var backups []string
	for _, name := range colls {
		if len(ids[name]) == 0 && rec.Doc["backup_"+name] == nil {
			continue
		}
		b, err := backUpDocs(ctx, db, rec, name, ids[name], now(), chipotleBackupTag)
		if err != nil {
			return "", fmt.Errorf("backing up %s: %w", name, err)
		}
		backups = append(backups, fmt.Sprintf("%s (%d docs)", b.name, b.count))
	}
	if len(backups) > 0 {
		log.Info(fmt.Sprintf("migration %s: backed up %s", ChipotleChiliPowderID, strings.Join(backups, " and ")))
	}
	written, changedDocs, conflicts := map[string]int{}, map[string]int{}, 0
	for _, d := range docs {
		wrote := false
		for _, u := range d.updates {
			filter := append(bson.D{{Key: "_id", Value: d.ID}}, u.filter...)
			set := u.set
			if d.Collection == recipes.RecipesCollection {
				set = append(append(bson.D{}, set...), bson.E{Key: "updatedAt", Value: now().UTC()})
			}
			r, err := db.Collection(d.Collection).UpdateOne(ctx, filter, bson.D{{Key: "$set", Value: set}})
			if err != nil {
				return "", fmt.Errorf("%s %s: %w", d.Collection, d.ID.Hex(), err)
			}
			if r.MatchedCount == 0 {
				conflicts++
				continue
			}
			written[d.Collection]++
			wrote = true
		}
		if wrote {
			changedDocs[d.Collection]++
			if d.Collection == catalog.RecipesCollection {
				store := catalog.NewMongoStore(db)
				e, err := store.Get(ctx, d.ID.Hex())
				if err != nil {
					return "", fmt.Errorf("refresh %s: %w", d.ID.Hex(), err)
				}
				if _, err := store.Upsert(ctx, []catalog.Recipe{e}, now().UTC()); err != nil {
					return "", fmt.Errorf("refresh %s: %w", d.ID.Hex(), err)
				}
			}
		}
	}
	changed := bson.D{}
	for _, name := range colls {
		changed = append(changed, bson.E{Key: name, Value: bson.D{
			{Key: "docs", Value: changedDocs[name]}, {Key: "lines", Value: written[name]}}})
	}
	if err := rec.Set(ctx, "changed", changed); err != nil {
		return "", err
	}
	if len(backups) == 0 {
		backups = []string{"none (nothing to change)"}
	}
	return fmt.Sprintf("backups %s; renamed %d lines in %d recipes and %d lines in %d Shared Recipes entries; "+
		"%d left alone because the line changed since; other households' recipes not touched",
		strings.Join(backups, " and "),
		written[recipes.RecipesCollection], changedDocs[recipes.RecipesCollection],
		written[catalog.RecipesCollection], changedDocs[catalog.RecipesCollection], conflicts), nil
}

// ChipotleCounts are the dry run's totals by collection.
func ChipotleCounts(docs []ChipotleDoc) (lines, count map[string]int) {
	lines, count = map[string]int{}, map[string]int{}
	for _, d := range docs {
		lines[d.Collection] += d.Lines
		count[d.Collection]++
	}
	return lines, count
}
