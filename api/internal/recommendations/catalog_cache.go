package recommendations

import (
	"context"
	"reflect"
	"slices"
	"sync"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// This file keeps what Autopilot derives from a household's recipes between
// requests, for the reads that run often against an unchanged catalog: the
// prep checklist asks for second meals on every Done.
//
// Building Autopilot's input decodes every recipe in the catalog and works
// out each one's attributes (cuisine, proteins, methods, meal category). For
// a 2,274-recipe catalog that is most of the cost of a Done, and almost all
// of it is the same as the last Done's. The cache keeps, per recipe, the
// decoded recipe, its provider item, and its ingredients' normalized names,
// keyed by a fingerprint of the stored document (recipes.CatalogEntry.Sum).
// Any change to a stored recipe, by any writer, changes its fingerprint, so
// a cached recipe is never stale; the catalog itself is still read on every
// build, only not decoded or re-derived where nothing changed.

// maxCachedRecipes bounds the cache across households. Least recently used
// households go first.
const maxCachedRecipes = 6000

// catalogScanner reads a household's catalog with fingerprints.
// *recipes.Service implements it.
type catalogScanner interface {
	ScanCatalog(ctx context.Context, householdID string, fn func(recipes.CatalogEntry) error) error
}

// cachedRecipe is one recipe and what was derived from it. It is never
// changed once another request can see it.
type cachedRecipe struct {
	sum    uint64
	recipe recipes.Recipe
	// nameKeys are ingredients.NormalizeName of each ingredient line's name,
	// in the recipe's order.
	nameKeys []string
	// item is the provider item for override and bands; hasItem is false
	// for add-ons, which aren't catalog items.
	hasItem  bool
	override *RecipeOverride
	bands    autopilot.TimeBands
	item     autopilot.Item
}

type catalogCache struct {
	mu         sync.Mutex
	households map[string]map[string]*cachedRecipe
	recent     []string // least recently used first
}

func newCatalogCache() *catalogCache {
	return &catalogCache{households: map[string]map[string]*cachedRecipe{}}
}

// catalogRecipe is one recipe of a built input's catalog.
type catalogRecipe struct {
	recipe recipes.Recipe
	// item is the provider item; unset for add-ons.
	item autopilot.Item
	// nameKeys are the ingredients' normalized names, or nil when they
	// weren't worked out (the uncached read).
	nameKeys []string
}

// catalogScan is a read of the catalog that prepare finishes.
type catalogScan struct {
	householdID string
	entries     []*cachedRecipe
	next        map[string]*cachedRecipe
}

// scan reads the household's catalog, decoding only recipes whose stored
// document changed since the last read. It touches no request state, so it
// can run while the rest of the input is read.
func (c *catalogCache) scan(ctx context.Context, scanner catalogScanner, householdID string) (catalogScan, error) {
	c.mu.Lock()
	old := c.households[householdID]
	c.mu.Unlock()
	out := catalogScan{householdID: householdID, next: make(map[string]*cachedRecipe, len(old))}
	err := scanner.ScanCatalog(ctx, householdID, func(e recipes.CatalogEntry) error {
		if prev := old[e.ID]; e.Sum != 0 && prev != nil && prev.sum == e.Sum {
			out.entries = append(out.entries, prev)
			out.next[e.ID] = prev
			return nil
		}
		r, err := e.Recipe()
		if err != nil {
			return err
		}
		entry := &cachedRecipe{sum: e.Sum, recipe: r, nameKeys: make([]string, len(r.Ingredients))}
		for i, ing := range r.Ingredients {
			entry.nameKeys[i] = ingredients.NormalizeName(ing.Name)
		}
		out.entries = append(out.entries, entry)
		if e.Sum != 0 {
			out.next[e.ID] = entry
		}
		return nil
	})
	if err != nil {
		return catalogScan{}, err
	}
	return out, nil
}

// prepare finishes a scan: each recipe with its provider item for the
// household's overrides and time bands, worked out only where the recipe,
// its override, or the bands changed. The household's cache is then the
// scan's recipes.
func (c *catalogCache) prepare(
	scan catalogScan, overrides map[string]RecipeOverride, bands autopilot.TimeBands,
) []catalogRecipe {
	out := make([]catalogRecipe, len(scan.entries))
	for i, entry := range scan.entries {
		r := entry.recipe
		if !r.IsAddon {
			var o *RecipeOverride
			if found, ok := overrides[r.ID]; ok {
				o = &found
			}
			if !entry.hasItem || entry.bands != bands || !reflect.DeepEqual(entry.override, o) {
				// A recipe another request may be reading is copied, not
				// changed.
				updated := *entry
				updated.hasItem, updated.override, updated.bands = true, o, bands
				updated.item = attributes(r, o, bands).item(r)
				entry = &updated
				if entry.sum != 0 {
					scan.next[r.ID] = entry
				}
			}
		}
		out[i] = catalogRecipe{recipe: r, item: entry.item, nameKeys: entry.nameKeys}
	}
	c.store(scan.householdID, scan.next)
	return out
}

// store keeps the household's recipes as most recently used and drops the
// least recently used households beyond maxCachedRecipes.
func (c *catalogCache) store(householdID string, recipes map[string]*cachedRecipe) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.households[householdID] = recipes
	c.recent = append(slices.DeleteFunc(c.recent, func(id string) bool { return id == householdID }), householdID)
	total := 0
	for _, list := range c.households {
		total += len(list)
	}
	for total > maxCachedRecipes && len(c.recent) > 1 {
		oldest := c.recent[0]
		c.recent = c.recent[1:]
		total -= len(c.households[oldest])
		delete(c.households, oldest)
	}
}
