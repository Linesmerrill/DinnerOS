package planning

import (
	"context"
	"fmt"
	"strings"
)

// ListedItem is one item a week's grocery list asks for, by the key its line
// carries on that list.
type ListedItem struct {
	Key  string
	Name string
}

// ListedItems returns what week's grocery list asks for and what the lists of
// the pastWeeks weeks before it asked for: the items a household can say
// another is the same as (decision 661, Merrill Nov 29). Both are taken
// before the pantry and skips, so an item that was at home or left out still
// counts as on the list, as the Shop tab shows it.
//
// Each key comes back once: an item on week's list is never also in past,
// and past is newest week first. A past week whose list can't be worked out
// (a recipe that won't load) is left out rather than failing the rest.
func (s *Service) ListedItems(ctx context.Context, householdID, week string, pastWeeks int) (thisWeek, past []ListedItem, err error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return nil, nil, err
	}
	p, err := s.getOrEmpty(ctx, householdID, w)
	if err != nil {
		return nil, nil, err
	}
	needs, err := s.weekNeeds(ctx, householdID, p, true)
	if err != nil {
		return nil, nil, err
	}
	seen := map[string]bool{}
	thisWeek = listedFrom(needs, seen, nil)
	if pastWeeks <= 0 {
		return thisWeek, nil, nil
	}
	pastWeeks = min(pastWeeks, MaxRangeWeeks)
	plans, err := s.store.ListPlans(ctx, householdID, w.AddWeeks(-pastWeeks), w.AddWeeks(-1))
	if err != nil {
		return nil, nil, fmt.Errorf("planning: list past plans: %w", err)
	}
	for i := len(plans) - 1; i >= 0; i-- {
		if len(plans[i].Entries) == 0 {
			continue
		}
		needs, err := s.weekNeeds(ctx, householdID, plans[i], true)
		if err != nil {
			s.log().WarnContext(ctx, "past week's list for same items", "householdId", householdID,
				"week", plans[i].Week.String(), "error", err)
			continue
		}
		past = listedFrom(needs, seen, past)
	}
	return thisWeek, past, nil
}

// listedFrom appends needs' items whose keys aren't in seen, and marks them.
func listedFrom(needs weekNeeds, seen map[string]bool, out []ListedItem) []ListedItem {
	for _, sel := range needs.selections {
		for _, l := range sel.Lines {
			name := strings.TrimSpace(l.Name)
			if l.IngredientKey == "" || name == "" || seen[l.IngredientKey] {
				continue
			}
			seen[l.IngredientKey] = true
			out = append(out, ListedItem{Key: l.IngredientKey, Name: name})
		}
	}
	return out
}
