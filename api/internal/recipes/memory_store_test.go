package recipes

import (
	"cmp"
	"context"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
)

// memoryStore is an in-memory Store for unit tests. Its list ordering mirrors
// MongoStore: case-insensitive names, then IDs.
type memoryStore struct {
	mu          sync.Mutex
	next        int
	ingredients []Ingredient
	recipes     []Recipe
	reviews     map[string]ReviewItem // householdID + "/" + reviewKey
	reviewTimes map[string]time.Time  // same key, when the item was recorded
	resolved    map[string]ReviewResolution

	saveRecipesCalls int
	upsertCalls      int
}

func newMemoryStore() *memoryStore {
	return &memoryStore{reviews: map[string]ReviewItem{}, reviewTimes: map[string]time.Time{}, resolved: map[string]ReviewResolution{}}
}

func (m *memoryStore) id() string {
	m.next++
	return fmt.Sprintf("%024x", m.next)
}

func (m *memoryStore) FindIngredients(_ context.Context, refs []SourceRef, keys []string) ([]Ingredient, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Ingredient
	for _, ing := range m.ingredients {
		match := slices.Contains(keys, ing.Key)
		for _, ref := range ing.SourceRefs {
			match = match || slices.Contains(refs, ref)
		}
		if match {
			out = append(out, cloneIngredient(ing))
		}
	}
	return out, nil
}

func (m *memoryStore) GetIngredients(_ context.Context, ids []string) ([]Ingredient, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Ingredient
	for _, ing := range m.ingredients {
		if slices.Contains(ids, ing.ID) {
			out = append(out, cloneIngredient(ing))
		}
	}
	return out, nil
}

func (m *memoryStore) UpsertIngredients(_ context.Context, list []Ingredient) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.upsertCalls++
	inserted := 0
	for _, ing := range list {
		i := slices.IndexFunc(m.ingredients, func(e Ingredient) bool { return e.Key == ing.Key })
		if i < 0 {
			ing = cloneIngredient(ing)
			ing.ID = m.id()
			m.ingredients = append(m.ingredients, ing)
			inserted++
			continue
		}
		for _, ref := range ing.SourceRefs {
			if !slices.Contains(m.ingredients[i].SourceRefs, ref) {
				m.ingredients[i].SourceRefs = append(m.ingredients[i].SourceRefs, ref)
			}
		}
		m.ingredients[i].UpdatedAt = ing.UpdatedAt
	}
	return inserted, nil
}

func (m *memoryStore) SearchIngredients(_ context.Context, keyPattern string, limit int) ([]Ingredient, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	re := regexp.MustCompile(keyPattern)
	var out []Ingredient
	for _, ing := range m.ingredients {
		if re.MatchString(ing.Key) {
			out = append(out, cloneIngredient(ing))
		}
	}
	slices.SortFunc(out, func(a, b Ingredient) int { return cmp.Compare(a.Key, b.Key) })
	if len(out) > limit {
		out = out[:max(limit, 0)]
	}
	return out, nil
}

func (m *memoryStore) FindRecipesBySourceIDs(_ context.Context, householdID, source string, ids []string) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Recipe
	for _, r := range m.recipes {
		if r.HouseholdID != householdID || r.Source != source {
			continue
		}
		match := slices.Contains(ids, r.SourceRecipeID)
		for _, alias := range r.SourceAliases {
			match = match || slices.Contains(ids, alias)
		}
		if match {
			out = append(out, cloneRecipe(r))
		}
	}
	return out, nil
}

func (m *memoryStore) SaveRecipes(_ context.Context, householdID string, list []Recipe) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.saveRecipesCalls++
	for _, r := range list {
		r = cloneRecipe(r)
		r.HouseholdID = householdID
		r.CatalogKey = CatalogKey(r) // derived on write, as MongoStore does
		if r.ID == "" {
			for _, e := range m.recipes {
				if e.HouseholdID == householdID && e.Source == r.Source && e.SourceRecipeID == r.SourceRecipeID {
					return fmt.Errorf("%w: householdId_source_sourceRecipeId_unique", ErrDuplicate)
				}
			}
			r.ID = m.id()
			m.recipes = append(m.recipes, r)
			continue
		}
		for i := range m.recipes {
			if m.recipes[i].ID == r.ID && m.recipes[i].HouseholdID == householdID {
				m.recipes[i] = r
			}
		}
	}
	return nil
}

func (m *memoryStore) GetRecipe(_ context.Context, householdID, id string) (Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, r := range m.recipes {
		if r.ID == id && r.HouseholdID == householdID {
			return cloneRecipe(r), nil
		}
	}
	return Recipe{}, ErrNotFound
}

func (m *memoryStore) GetRecipes(_ context.Context, householdID string, ids []string) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Recipe
	for _, r := range m.recipes {
		if r.HouseholdID == householdID && slices.Contains(ids, r.ID) {
			out = append(out, cloneRecipe(r))
		}
	}
	slices.SortFunc(out, func(a, b Recipe) int { return cmp.Compare(a.ID, b.ID) })
	return out, nil
}

func (m *memoryStore) ExistingRecipeIDs(_ context.Context, householdID string, ids []string) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []string
	for _, r := range m.recipes {
		if r.HouseholdID == householdID && slices.Contains(ids, r.ID) {
			out = append(out, r.ID)
		}
	}
	return out, nil
}

func (m *memoryStore) LibraryCatalogKeys(_ context.Context, householdID string, keys []string) (map[string]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out map[string]string
	for _, r := range m.recipes {
		if r.HouseholdID != householdID || r.CatalogKey == "" || !slices.Contains(keys, r.CatalogKey) || !r.DeletedAt.IsZero() {
			continue
		}
		if out == nil {
			out = map[string]string{}
		}
		if prev, ok := out[r.CatalogKey]; !ok || r.ID < prev {
			out[r.CatalogKey] = r.ID
		}
	}
	return out, nil
}

func (m *memoryStore) SetRecipeShared(_ context.Context, householdID, id string, shared bool, now time.Time) (Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for i := range m.recipes {
		if m.recipes[i].ID == id && m.recipes[i].HouseholdID == householdID {
			m.recipes[i].SharedToCatalog = shared
			m.recipes[i].UpdatedAt = now
			return cloneRecipe(m.recipes[i]), nil
		}
	}
	return Recipe{}, ErrNotFound
}

func (m *memoryStore) SetRecipeDeleted(_ context.Context, householdID, id string, deletedAt time.Time, removed []RemovedPlanEntry, now time.Time) (Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for i := range m.recipes {
		if m.recipes[i].ID == id && m.recipes[i].HouseholdID == householdID {
			m.recipes[i].DeletedAt = deletedAt
			m.recipes[i].RemovedPlanEntries = nil
			if !deletedAt.IsZero() {
				m.recipes[i].RemovedPlanEntries = slices.Clone(removed)
			}
			m.recipes[i].UpdatedAt = now
			return cloneRecipe(m.recipes[i]), nil
		}
	}
	return Recipe{}, ErrNotFound
}

func (m *memoryStore) FindIngredientUse(_ context.Context, householdID string, ingredientIDs []string) ([]IngredientUse, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []IngredientUse
	for _, r := range m.recipes {
		if r.HouseholdID != householdID || !r.DeletedAt.IsZero() {
			continue
		}
		use := IngredientUse{RecipeID: r.ID}
		for _, line := range r.Ingredients {
			if slices.Contains(ingredientIDs, line.IngredientID) && !slices.Contains(use.IngredientIDs, line.IngredientID) {
				use.IngredientIDs = append(use.IngredientIDs, line.IngredientID)
			}
		}
		if len(use.IngredientIDs) > 0 {
			slices.Sort(use.IngredientIDs)
			out = append(out, use)
		}
	}
	slices.SortFunc(out, func(a, b IngredientUse) int { return cmp.Compare(a.RecipeID, b.RecipeID) })
	return out, nil
}

func (m *memoryStore) ListRecipes(_ context.Context, householdID string, f ListFilter) ([]RecipeSummary, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	containsFold := func(values []string, want string) bool {
		return slices.ContainsFunc(values, func(v string) bool { return strings.EqualFold(v, want) })
	}
	var out []RecipeSummary
	for _, r := range m.recipes {
		switch {
		case r.HouseholdID != householdID, !r.DeletedAt.IsZero(),
			f.Addons != nil && r.IsAddon != *f.Addons,
			f.Tag != "" && !containsFold(r.Tags, f.Tag),
			f.Cuisine != "" && !containsFold(r.Cuisines, f.Cuisine):
			continue
		}
		s := RecipeSummary{
			ID: r.ID, Name: r.Name, Headline: r.Headline, ImageURL: r.ImageURL, PrepMinutes: r.PrepMinutes, TotalMinutes: r.TotalMinutes,
			TimesOrdered: r.TimesOrdered, LastOrderedWeek: r.LastOrderedWeek, IsAddon: r.IsAddon, Tags: slices.Clone(r.Tags),
			Nutrition: slices.Clone(r.Nutrition),
		}
		if f.SearchFields {
			s.Cuisines = slices.Clone(r.Cuisines)
			for _, line := range r.Ingredients {
				s.IngredientNames = append(s.IngredientNames, line.Name)
			}
		}
		if f.After != nil && compareListOrder(f.Sort, positionOf(s), *f.After) <= 0 {
			continue
		}
		out = append(out, s)
	}
	slices.SortFunc(out, func(a, b RecipeSummary) int { return compareListOrder(f.Sort, positionOf(a), positionOf(b)) })
	if f.Limit > 0 && len(out) > f.Limit {
		out = out[:f.Limit]
	}
	return out, nil
}

func (m *memoryStore) ListCatalog(_ context.Context, householdID string, limit int) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Recipe
	for _, r := range m.recipes {
		if r.HouseholdID == householdID && r.DeletedAt.IsZero() {
			r = cloneRecipe(r)
			r.Steps, r.Nutrition, r.Description = nil, nil, ""
			out = append(out, r)
		}
	}
	slices.SortFunc(out, func(a, b Recipe) int { return cmp.Compare(a.ID, b.ID) })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func (m *memoryStore) ListRecipesAfter(_ context.Context, householdID, afterID string, limit int) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Recipe
	for _, r := range m.recipes {
		if r.HouseholdID == householdID && r.ID > afterID && r.DeletedAt.IsZero() {
			out = append(out, cloneRecipe(r))
		}
	}
	slices.SortFunc(out, func(a, b Recipe) int { return cmp.Compare(a.ID, b.ID) })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func (m *memoryStore) ListMenuCatalog(_ context.Context, householdID string, limit int) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Recipe
	for _, r := range m.recipes {
		if r.HouseholdID == householdID && r.DeletedAt.IsZero() {
			r = cloneRecipe(r)
			r.Steps, r.Description, r.Source, r.SourceRecipeID, r.SourceAliases, r.SourceURL = nil, "", "", "", nil, ""
			for i := range r.Ingredients {
				r.Ingredients[i] = RecipeIngredient{Name: r.Ingredients[i].Name}
			}
			out = append(out, r)
		}
	}
	slices.SortFunc(out, func(a, b Recipe) int { return cmp.Compare(a.ID, b.ID) })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func compareListOrder(s Sort, a, b Position) int {
	switch s {
	case SortRecent:
		if c := cmp.Compare(b.LastOrderedWeek, a.LastOrderedWeek); c != 0 {
			return c
		}
	case SortPopular:
		if c := cmp.Compare(b.TimesOrdered, a.TimesOrdered); c != 0 {
			return c
		}
	}
	if c := cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)); c != 0 {
		return c
	}
	return cmp.Compare(a.ID, b.ID)
}

func (m *memoryStore) SaveReviewItems(_ context.Context, householdID string, items []ReviewItem, now time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, it := range items {
		key := householdID + "/" + reviewKey(it)
		if _, ok := m.reviews[key]; !ok {
			m.reviews[key] = it
			m.reviewTimes[key] = now
		}
	}
	return nil
}

func (m *memoryStore) ListReviewItems(_ context.Context, householdID, status string, limit int) ([]ReviewRecord, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	type keyed struct {
		key string
		rec ReviewRecord
	}
	var rows []keyed
	for key, it := range m.reviews {
		hh, rk, ok := strings.Cut(key, "/")
		if !ok || hh != householdID {
			continue
		}
		rec := ReviewRecord{ReviewItem: it, ID: rk, Status: ReviewStatusOpen, CreatedAt: m.reviewTimes[key]}
		if res, ok := m.resolved[key]; ok {
			rec.Status, rec.Resolved = ReviewStatusResolved, &res
		}
		if status != "" && status != rec.Status {
			continue
		}
		rows = append(rows, keyed{key: rk, rec: rec})
	}
	// Oldest first, then by review key, as MongoStore sorts.
	slices.SortFunc(rows, func(a, b keyed) int {
		if c := a.rec.CreatedAt.Compare(b.rec.CreatedAt); c != 0 {
			return c
		}
		return cmp.Compare(a.key, b.key)
	})
	if limit > 0 && len(rows) > limit {
		rows = rows[:limit]
	}
	var out []ReviewRecord
	for _, r := range rows {
		out = append(out, r.rec)
	}
	return out, nil
}

func (m *memoryStore) ResolveReviewItems(_ context.Context, householdID string, ids []string, onlyField string, res ReviewResolution) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	n := 0
	for _, id := range ids {
		key := householdID + "/" + id
		it, ok := m.reviews[key]
		if !ok || (onlyField != "" && it.Field != onlyField) {
			continue
		}
		if _, done := m.resolved[key]; done {
			continue
		}
		m.resolved[key] = res
		n++
	}
	return n, nil
}

func cloneIngredient(ing Ingredient) Ingredient {
	ing.SourceRefs = nilIfEmpty(slices.Clone(ing.SourceRefs))
	return ing
}

func cloneRecipe(r Recipe) Recipe {
	r.SourceAliases = nilIfEmpty(slices.Clone(r.SourceAliases))
	r.Servings = nilIfEmpty(slices.Clone(r.Servings))
	r.Cuisines = nilIfEmpty(slices.Clone(r.Cuisines))
	r.Tags = nilIfEmpty(slices.Clone(r.Tags))
	r.Utensils = nilIfEmpty(slices.Clone(r.Utensils))
	r.Allergens = nilIfEmpty(slices.Clone(r.Allergens))
	r.Nutrition = nilIfEmpty(slices.Clone(r.Nutrition))
	r.Steps = nilIfEmpty(slices.Clone(r.Steps))
	r.OrderWeeks = nilIfEmpty(slices.Clone(r.OrderWeeks))
	r.RemovedPlanEntries = nilIfEmpty(slices.Clone(r.RemovedPlanEntries))
	lines := make([]RecipeIngredient, 0, len(r.Ingredients))
	for _, line := range r.Ingredients {
		line.Category = "" // not stored
		line.Amounts = nilIfEmpty(slices.Clone(line.Amounts))
		lines = append(lines, line)
	}
	r.Ingredients = nilIfEmpty(lines)
	return r
}
