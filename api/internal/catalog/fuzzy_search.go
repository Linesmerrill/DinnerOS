package catalog

import (
	"context"
	"slices"

	"github.com/Linesmerrill/DinnerOS/api/internal/fuzzy"
)

// Shared Recipes search reads like the app's (Merrill, Dec 6): a typo or the
// words in another order still find the recipe. The text index finds whole
// words; when it finds fewer than a page on the first page, the rest come from
// the shared fuzzy matcher over the scanned catalog, best match first, after
// the index's own results.

// fuzzyFill appends fuzzy matches for f.Text to found, up to f.Limit, leaving
// out entries already found, hidden, or not matching f's other filters.
func (s *Service) fuzzyFill(ctx context.Context, householdID string, f Filter, found []Recipe) ([]Recipe, error) {
	if f.Text == "" || f.Offset > 0 || len(found) >= f.Limit || fuzzy.IsEmpty(f.Text) {
		return found, nil
	}
	entries, err := s.store.Scan(ctx, ScanLimit)
	if err != nil {
		return found, err
	}
	entries = withoutHidden(withoutTestRecipes(shown(entries)), s.hidden(ctx, householdID))
	rest := f
	rest.Text = ""
	if f.Cuisine != "" {
		// The store matched the cuisine by its stored spellings; in memory,
		// matches reads it canonically.
		rest.CuisineAny = nil
	}
	seen := make(map[string]bool, len(found))
	for _, e := range found {
		seen[e.ID] = true
		for _, k := range e.GroupKeys {
			seen["g:"+k] = true
		}
	}
	candidates := entries[:0:0]
	for _, e := range entries {
		if seen[e.ID] || slices.ContainsFunc(e.GroupKeys, func(k string) bool { return seen["g:"+k] }) {
			continue
		}
		if matches(e, rest) {
			candidates = append(candidates, e)
		}
	}
	ranked := fuzzy.Filter(candidates, f.Text,
		func(e Recipe) string { return e.Content.Name },
		func(e Recipe) []string {
			other := []string{e.Content.Headline}
			for _, line := range e.Content.Ingredients {
				other = append(other, line.Name)
			}
			other = append(other, e.Content.Cuisines...)
			return append(other, e.Content.Tags...)
		})
	for _, e := range ranked {
		if len(found) >= f.Limit {
			break
		}
		found = append(found, e)
	}
	return found, nil
}
