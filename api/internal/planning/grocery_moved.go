package planning

import (
	"context"
	"slices"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
)

// A meal moved from last week to this one (MoveEntryToWeek) brings its
// ingredients onto this week's list. When last week's groceries were already
// ordered or sent to a store, the household most likely bought them then
// (Merrill, Dec 6: Szechuan Pork Noodle Stir-Fry moved a week, and Shop
// listed everything again). The list doesn't guess: it marks the meal
// (GroceryMeal.MovedFromBoughtWeek) and the app asks, with one tap to mark the
// meal's lines Have It for this week. Older apps ignore the field, so their
// lists are unchanged; the app hides the question once every line is had.

// BoughtWeekSource says whether a household's groceries for a week were
// bought: the week marked ordered, or its list sent to a store's cart.
// Package shopping implements it.
type BoughtWeekSource interface {
	WeekBought(ctx context.Context, householdID, week string) (bool, error)
}

// WithBoughtWeeks makes GroceryList mark meals moved from a week whose
// groceries were bought, and returns s.
func (s *Service) WithBoughtWeeks(source BoughtWeekSource) *Service {
	s.boughtWeeks = source
	return s
}

// markMovedFromBoughtWeeks sets MovedFromBoughtWeek on g's meals that were
// moved from an earlier week whose groceries were bought and still have a
// line to buy here. Once every line of the meal is had, skipped, or in the
// pantry, there's nothing left to ask. A failure to read a week leaves its
// meals unmarked: the question is a convenience, never worth failing the list.
func (s *Service) markMovedFromBoughtWeeks(ctx context.Context, householdID string, w Week, g *GroceryList) {
	if s.boughtWeeks == nil {
		return
	}
	bought := map[string]bool{}
	for i := range g.Meals {
		m := &g.Meals[i]
		from, err := ParseWeek(m.MovedFromWeek)
		if m.MovedFromWeek == "" || err != nil || from.WeeksUntil(w) <= 0 || !g.hasLineToBuy(m.RecipeID) {
			continue
		}
		key := from.String()
		was, ok := bought[key]
		if !ok {
			was, err = s.boughtWeeks.WeekBought(ctx, householdID, key)
			if err != nil {
				was = false
				s.log().WarnContext(ctx, "read whether a week was bought",
					"householdId", householdID, "week", key, "error", err)
			}
			bought[key] = was
		}
		if was {
			m.MovedFromBoughtWeek = key
		}
	}
}

// hasLineToBuy reports whether any line on the list still asks to buy part of
// recipeID's ingredients (not a pairing added for it). A staple the list
// only guesses is at home ("probably have it") doesn't count.
func (g *GroceryList) hasLineToBuy(recipeID string) bool {
	for _, c := range g.Categories {
		for _, item := range c.Items {
			if item.Status != grocery.StatusToBuy {
				continue
			}
			if slices.ContainsFunc(item.Shares, func(sh grocery.Share) bool {
				return sh.RecipeID == recipeID && !sh.Extra
			}) {
				return true
			}
		}
	}
	return false
}
