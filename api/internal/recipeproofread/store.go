package recipeproofread

import (
	"context"
	"fmt"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// Where a document sits.
const (
	KindStarter = "starter"        // a recipe in the starter household or Merrill's
	KindEntry   = "Shared Recipes" // the recipe_catalog entry of one of those recipes
	KindCopy    = "copy"           // another household's unedited copy: counted only, never written
)

// Doc is what the plan does to one document.
type Doc struct {
	Collection string
	Kind       string
	Recipe     *PlanRecipe
	Target     target
	Changes    []change
	Skips      []skip
}

// ID is the document's _id.
func (d Doc) ID() bson.ObjectID { return d.Target.ID }

func (d Doc) key() string { return d.Collection + ":" + d.Target.ID.Hex() }

// Gather reads every document in the plan's scope and works out its changes.
// It only reads. The scope is the households' recipes (the starter household
// and Merrill's) and the Shared Recipes entries of those recipes, by catalog
// key: a meal-kit entry carries no owner (catalog.entryDoc keeps no household
// on purpose), so an entry is in scope only when one of these households has
// the recipe it was published from. With countCopies it also reads other
// households' unedited copies, so a report can count them; Writable never
// returns them.
func Gather(ctx context.Context, db *mongo.Database, plan *Plan, households []bson.ObjectID, countCopies bool) ([]Doc, error) {
	byKey := map[string]*PlanRecipe{}
	keys := bson.A{}
	for i := range plan.Recipes {
		r := &plan.Recipes[i]
		byKey[r.CatalogKey] = r
		keys = append(keys, r.CatalogKey)
	}
	hh := bson.A{}
	for _, h := range households {
		hh = append(hh, h)
	}
	ids := ingredientResolver(ctx, db)
	var out []Doc
	read := func(coll, kind string, filter bson.D) error {
		cur, err := db.Collection(coll).Find(ctx, filter)
		if err != nil {
			return fmt.Errorf("%s: %w", coll, err)
		}
		defer cur.Close(ctx)
		for cur.Next(ctx) {
			var t target
			if err := cur.Decode(&t); err != nil {
				return fmt.Errorf("%s: %w", coll, err)
			}
			r := byKey[t.CatalogKey]
			opt := docOptions{quantityValue: coll == recipes.RecipesCollection, ingredientID: ids}
			cs, skips := changesFor(t, r.Ops, opt)
			out = append(out, Doc{Collection: coll, Kind: kind, Recipe: r, Target: t, Changes: cs, Skips: skips})
		}
		return cur.Err()
	}
	inKeys := bson.E{Key: "catalogKey", Value: bson.D{{Key: "$in", Value: keys}}}
	if err := read(recipes.RecipesCollection, KindStarter, bson.D{inKeys, {Key: "householdId", Value: bson.D{{Key: "$in", Value: hh}}}}); err != nil {
		return nil, err
	}
	owned := bson.A{}
	seen := map[string]bool{}
	for _, d := range out {
		if !seen[d.Target.CatalogKey] {
			seen[d.Target.CatalogKey] = true
			owned = append(owned, d.Target.CatalogKey)
		}
	}
	if len(owned) > 0 {
		if err := read(catalog.RecipesCollection, KindEntry, bson.D{{Key: "catalogKey", Value: bson.D{{Key: "$in", Value: owned}}}}); err != nil {
			return nil, err
		}
	}
	if countCopies {
		// A copy a household edited, or one of its own orders of the same
		// dish, keeps its own words (as decision 768 did for descriptions).
		if err := read(recipes.RecipesCollection, KindCopy, bson.D{inKeys,
			{Key: "householdId", Value: bson.D{{Key: "$nin", Value: hh}}},
			{Key: "editedAt", Value: bson.D{{Key: "$exists", Value: false}}},
			{Key: "orderWeeks.0", Value: bson.D{{Key: "$exists", Value: false}}},
			{Key: "timesOrdered", Value: bson.D{{Key: "$not", Value: bson.D{{Key: "$gt", Value: 0}}}}}}); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// Writable is the documents a run changes: the households' recipes and their
// Shared Recipes entries that have a change. Copies never are.
func Writable(docs []Doc) []Doc {
	var out []Doc
	for _, d := range docs {
		if len(d.Changes) > 0 && d.Kind != KindCopy {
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

// Result counts what a run wrote, per collection.
type Result struct {
	// Docs and Writes are documents changed and changes written, by collection.
	Docs, Writes map[string]int
	// Conflicts are changes left alone because the field changed after it
	// was read.
	Conflicts int
	// EntriesRefreshed are Shared Recipes entries re-published.
	EntriesRefreshed int
}

// Apply writes each change, guarded by the state it was planned on: a field
// someone changed since is left alone and counted as a conflict. A Shared
// Recipes entry that changed is then re-published as it now stands, so its
// search fields and content hash match its content.
func Apply(ctx context.Context, db *mongo.Database, docs []Doc, now time.Time) (Result, error) {
	res := Result{Docs: map[string]int{}, Writes: map[string]int{}}
	store := catalog.NewMongoStore(db)
	for _, d := range docs {
		if d.Kind == KindCopy {
			continue
		}
		coll := db.Collection(d.Collection)
		wrote := false
		for _, c := range d.Changes {
			filter := append(bson.D{{Key: "_id", Value: d.Target.ID}}, c.Filter...)
			var update bson.D
			set := append(bson.D{}, c.Set...)
			if d.Collection == recipes.RecipesCollection {
				set = append(set, bson.E{Key: "updatedAt", Value: now})
			}
			if len(set) > 0 {
				update = append(update, bson.E{Key: "$set", Value: set})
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
			res.Writes[d.Collection]++
			wrote = true
		}
		if !wrote {
			continue
		}
		res.Docs[d.Collection]++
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
