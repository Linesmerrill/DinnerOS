package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// Where a document sits.
const (
	kindStarter = "starter"        // the starter household's recipe (Merrill's household)
	kindEntry   = "Shared Recipes" // its recipe_catalog entry
	kindCopy    = "copy"           // another household's unedited copy: counted, changed only with -copies
)

// docPlan is what the plan does to one document.
type docPlan struct {
	Collection string
	Kind       string
	Recipe     *PlanRecipe
	Target     target
	Changes    []change
	Skips      []skip
}

func (d docPlan) key() string { return d.Collection + ":" + d.Target.ID.Hex() }

// gather reads every document the plan names and works out its changes. It
// only reads. Other households' unedited copies are read too, so a run can
// count them; only -copies writes them (writable).
func gather(ctx context.Context, db *mongo.Database, plan *Plan, starter bson.ObjectID) ([]docPlan, error) {
	byKey := map[string]*PlanRecipe{}
	keys := bson.A{}
	for i := range plan.Recipes {
		r := &plan.Recipes[i]
		byKey[r.CatalogKey] = r
		keys = append(keys, r.CatalogKey)
	}
	ids := ingredientResolver(ctx, db)
	inKeys := bson.E{Key: "catalogKey", Value: bson.D{{Key: "$in", Value: keys}}}
	sources := []struct {
		coll, kind string
		filter     bson.D
	}{
		{recipes.RecipesCollection, kindStarter, bson.D{inKeys, {Key: "householdId", Value: starter}}},
		{catalog.RecipesCollection, kindEntry, bson.D{inKeys}},
		// A copy a household edited, or one of its own orders of the same
		// dish, keeps its own words (as decision 768 did for descriptions).
		{recipes.RecipesCollection, kindCopy, bson.D{inKeys,
			{Key: "householdId", Value: bson.D{{Key: "$ne", Value: starter}}},
			{Key: "editedAt", Value: bson.D{{Key: "$exists", Value: false}}},
			{Key: "orderWeeks.0", Value: bson.D{{Key: "$exists", Value: false}}},
			{Key: "timesOrdered", Value: bson.D{{Key: "$not", Value: bson.D{{Key: "$gt", Value: 0}}}}}}},
	}
	var out []docPlan
	for _, src := range sources {
		cur, err := db.Collection(src.coll).Find(ctx, src.filter)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", src.coll, err)
		}
		for cur.Next(ctx) {
			var t target
			if err := cur.Decode(&t); err != nil {
				_ = cur.Close(ctx)
				return nil, fmt.Errorf("%s: %w", src.coll, err)
			}
			r := byKey[t.CatalogKey]
			opt := docOptions{quantityValue: src.coll == recipes.RecipesCollection, ingredientID: ids}
			cs, skips := changesFor(t, r.Ops, opt)
			out = append(out, docPlan{Collection: src.coll, Kind: src.kind, Recipe: r, Target: t, Changes: cs, Skips: skips})
		}
		if err := cur.Err(); err != nil {
			return nil, err
		}
		_ = cur.Close(ctx)
	}
	return out, nil
}

// writable is the documents a run changes: the starter's and the Shared
// Recipes entries, and the copies only when asked.
func writable(docs []docPlan, copies bool) []docPlan {
	var out []docPlan
	for _, d := range docs {
		if len(d.Changes) > 0 && (d.Kind != kindCopy || copies) {
			out = append(out, d)
		}
	}
	return out
}

// ingredientResolver finds a catalog ingredient's id by name.
func ingredientResolver(ctx context.Context, db *mongo.Database) func(string) (bson.ObjectID, bool) {
	cache := map[string]bson.ObjectID{}
	return func(name string) (bson.ObjectID, bool) {
		key := ingredients.NormalizeName(name)
		if id, ok := cache[key]; ok {
			return id, !id.IsZero()
		}
		var doc struct {
			ID bson.ObjectID `bson:"_id"`
		}
		err := db.Collection(recipes.IngredientsCollection).FindOne(ctx, bson.D{{Key: "key", Value: key}}).Decode(&doc)
		if err != nil {
			cache[key] = bson.ObjectID{}
			return bson.ObjectID{}, false
		}
		cache[key] = doc.ID
		return doc.ID, true
	}
}

// --- Backup ------------------------------------------------------------------

// backupHeader is a backup file's first line.
type backupHeader struct {
	Tool      string    `json:"tool"`
	Plan      string    `json:"plan"`
	PlanHash  string    `json:"planHash"`
	Database  string    `json:"database"`
	CreatedAt time.Time `json:"createdAt"`
	Docs      int       `json:"docs"`
}

// backupLine is one document, whole, as it was before the run.
type backupLine struct {
	Collection string          `json:"collection"`
	Doc        json.RawMessage `json:"doc"`
}

const toolName = "proofreadfix"

// writeBackup saves every document docs would change, whole, to path, which
// must not exist yet. It reads them fresh, so the file is what the database
// holds now.
func writeBackup(ctx context.Context, db *mongo.Database, path string, docs []docPlan, h backupHeader) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return fmt.Errorf("backup: %w (choose a new file name)", err)
	}
	w := bufio.NewWriter(f)
	h.Tool, h.Docs = toolName, len(docs)
	head, _ := json.Marshal(h)
	_, _ = w.Write(append(head, '\n'))
	for _, d := range docs {
		raw, err := db.Collection(d.Collection).FindOne(ctx, bson.D{{Key: "_id", Value: d.Target.ID}}).Raw()
		if err != nil {
			_ = f.Close()
			return fmt.Errorf("backup %s: %w", d.key(), err)
		}
		ext, err := bson.MarshalExtJSON(raw, true, false)
		if err != nil {
			_ = f.Close()
			return err
		}
		line, _ := json.Marshal(backupLine{Collection: d.Collection, Doc: ext})
		_, _ = w.Write(append(line, '\n'))
	}
	if err := w.Flush(); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return err
	}
	return f.Close()
}

// readBackup reads a backup's header and documents.
func readBackup(path string) (backupHeader, []backupLine, error) {
	var h backupHeader
	f, err := os.Open(path)
	if err != nil {
		return h, nil, err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 64<<20)
	if !sc.Scan() {
		return h, nil, errors.New("backup is empty")
	}
	if err := json.Unmarshal(sc.Bytes(), &h); err != nil || h.Tool != toolName {
		return h, nil, errors.New("not a proofreadfix backup")
	}
	var lines []backupLine
	for sc.Scan() {
		var l backupLine
		if err := json.Unmarshal(sc.Bytes(), &l); err != nil {
			return h, nil, fmt.Errorf("backup line %d: %w", len(lines)+2, err)
		}
		lines = append(lines, l)
	}
	if err := sc.Err(); err != nil {
		return h, nil, err
	}
	if len(lines) != h.Docs {
		return h, nil, fmt.Errorf("backup says %d documents and holds %d", h.Docs, len(lines))
	}
	return h, lines, nil
}

// checkBackup refuses a backup that isn't this plan's, for this database,
// fresh, and holding every document about to change.
func checkBackup(path string, database, planHash string, maxAge time.Duration, now time.Time, docs []docPlan) error {
	h, lines, err := readBackup(path)
	if err != nil {
		return fmt.Errorf("backup %s: %w", path, err)
	}
	switch {
	case h.Database != database:
		return fmt.Errorf("backup %s is of database %q, not %q", path, h.Database, database)
	case h.PlanHash != planHash:
		return fmt.Errorf("backup %s was made for another plan", path)
	case now.Sub(h.CreatedAt) > maxAge || h.CreatedAt.After(now.Add(time.Minute)):
		return fmt.Errorf("backup %s is from %s, older than %s: make a fresh one", path, h.CreatedAt.Format(time.RFC3339), maxAge)
	}
	have := map[string]bool{}
	for _, l := range lines {
		var id struct {
			ID bson.ObjectID `bson:"_id"`
		}
		if err := bson.UnmarshalExtJSON(l.Doc, true, &id); err != nil {
			return fmt.Errorf("backup %s: %w", path, err)
		}
		have[l.Collection+":"+id.ID.Hex()] = true
	}
	for _, d := range docs {
		if !have[d.key()] {
			return fmt.Errorf("backup %s doesn't hold %s %s (%s): make a fresh one", path, d.Kind, d.Target.Name, d.key())
		}
	}
	return nil
}

// restore puts every backed-up document back as it was.
func restore(ctx context.Context, db *mongo.Database, path string, apply bool) (int, error) {
	_, lines, err := readBackup(path)
	if err != nil {
		return 0, err
	}
	n := 0
	for _, l := range lines {
		var doc bson.D
		if err := bson.UnmarshalExtJSON(l.Doc, true, &doc); err != nil {
			return n, err
		}
		if len(doc) == 0 || doc[0].Key != "_id" {
			return n, errors.New("backup document has no _id first")
		}
		if apply {
			if _, err := db.Collection(l.Collection).ReplaceOne(ctx, bson.D{doc[0]}, doc); err != nil {
				return n, err
			}
		}
		n++
	}
	return n, nil
}

// --- Apply -------------------------------------------------------------------

// applyResult counts what a run wrote.
type applyResult struct {
	Writes, Conflicts, Docs, EntriesRefreshed int
}

// applyDocs writes each change, guarded by the state it was planned on: a
// field someone changed since is left alone and counted as a conflict. A
// Shared Recipes entry that changed is then re-published as it now stands,
// so its search fields and content hash match its content.
func applyDocs(ctx context.Context, db *mongo.Database, docs []docPlan, now time.Time) (applyResult, error) {
	var res applyResult
	store := catalog.NewMongoStore(db)
	for _, d := range docs {
		coll := db.Collection(d.Collection)
		wrote := false
		for _, c := range d.Changes {
			filter := append(bson.D{{Key: "_id", Value: d.Target.ID}}, c.Filter...)
			var update bson.D
			set := append(bson.D{}, c.Set...)
			if d.Collection == recipes.RecipesCollection {
				set = append(set, bson.E{Key: "updatedAt", Value: now})
			}
			if len(c.Set) > 0 {
				update = append(update, bson.E{Key: "$set", Value: set})
			} else if d.Collection == recipes.RecipesCollection {
				update = append(update, bson.E{Key: "$set", Value: bson.D{{Key: "updatedAt", Value: now}}})
			}
			if len(c.Push) > 0 {
				update = append(update, bson.E{Key: "$push", Value: c.Push})
			}
			r, err := coll.UpdateOne(ctx, filter, update)
			if err != nil {
				return res, fmt.Errorf("%s: %w", d.key(), err)
			}
			if r.MatchedCount == 0 {
				res.Conflicts++
				continue
			}
			res.Writes++
			wrote = true
		}
		if !wrote {
			continue
		}
		res.Docs++
		if d.Collection == catalog.RecipesCollection {
			e, err := store.Get(ctx, d.Target.ID.Hex())
			if err != nil {
				return res, fmt.Errorf("refresh %s: %w", d.key(), err)
			}
			if _, err := store.Upsert(ctx, []catalog.Recipe{e}, now); err != nil {
				return res, fmt.Errorf("refresh %s: %w", d.key(), err)
			}
			res.EntriesRefreshed++
		}
	}
	return res, nil
}
