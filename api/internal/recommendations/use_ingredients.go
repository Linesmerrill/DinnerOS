package recommendations

import (
	"context"
	"errors"
	"fmt"
	"math/big"
	"slices"
	"strings"
	"time"
	"unicode"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// "Use these ingredients": the household picks up to MaxUseIngredients
// pantry items it wants Autopilot to cook with in a week. Generating the week
// gives meals that use them the baseline's strong "chosen" boost
// (decision 773, docs/autopilot.md).

// MaxUseIngredients is the most pantry items a week's list holds.
const MaxUseIngredients = 10

// ErrUseIngredientsUnavailable means no store keeps the lists.
var ErrUseIngredientsUnavailable = errors.New("recommendations: use ingredients unavailable")

// UseIngredient is a chosen pantry item as the pantry has it now.
type UseIngredient struct {
	PantryItemID string
	Name         string
	Quantity     string
	Unit         string
	// item is the pantry item, for the amount fit.
	item pantry.Item
}

// UseIngredients returns the week's chosen pantry items that are still in
// stock and not expired or past their best-by date, in the order chosen.
func (s *Service) UseIngredients(ctx context.Context, householdID, week string) ([]UseIngredient, error) {
	w, err := planning.ParseWeek(week)
	if err != nil {
		return nil, err
	}
	if s.useIngredients == nil {
		return nil, nil
	}
	chosen, err := s.useIngredients.GetUseIngredients(ctx, householdID, w.String())
	if err != nil || len(chosen) == 0 {
		return nil, err
	}
	return s.resolveUseIngredients(ctx, householdID, chosen)
}

// SetUseIngredients replaces the week's list with the given pantry items.
// Unknown, out of stock, and expired items are dropped; an empty list clears
// it. It returns the list as stored.
func (s *Service) SetUseIngredients(ctx context.Context, householdID, userID, week string, pantryItemIDs []string) ([]UseIngredient, error) {
	if err := required(householdID, userID); err != nil {
		return nil, err
	}
	w, err := planning.ParseWeek(week)
	if err != nil {
		return nil, err
	}
	var wanted []string
	for _, id := range pantryItemIDs {
		if id = strings.TrimSpace(id); id != "" && !slices.Contains(wanted, id) {
			wanted = append(wanted, id)
		}
	}
	if len(wanted) > MaxUseIngredients {
		return nil, invalidf("Choose up to %d ingredients.", MaxUseIngredients)
	}
	if s.useIngredients == nil {
		return nil, ErrUseIngredientsUnavailable
	}
	var items []UseIngredient
	if len(wanted) > 0 {
		if items, err = s.resolveUseIngredients(ctx, householdID, wanted); err != nil {
			return nil, err
		}
	}
	stored := make([]string, 0, len(items))
	for _, it := range items {
		stored = append(stored, it.PantryItemID)
	}
	if err := s.useIngredients.SaveUseIngredients(ctx, householdID, w.String(), stored, userID, s.now().UTC()); err != nil {
		return nil, err
	}
	return items, nil
}

// ClearUseIngredients removes the week's list.
func (s *Service) ClearUseIngredients(ctx context.Context, householdID, userID, week string) error {
	if err := required(householdID, userID); err != nil {
		return err
	}
	w, err := planning.ParseWeek(week)
	if err != nil {
		return err
	}
	if s.useIngredients == nil {
		return ErrUseIngredientsUnavailable
	}
	return s.useIngredients.DeleteUseIngredients(ctx, householdID, w.String())
}

// resolveUseIngredients reads the chosen pantry items as the pantry has them
// now, keeping the In Stock ones whose date hasn't passed (the pantry's own
// rule, pantry.Expired), in the order of ids.
func (s *Service) resolveUseIngredients(ctx context.Context, householdID string, ids []string) ([]UseIngredient, error) {
	if s.pantry == nil {
		return nil, nil
	}
	h, err := s.households.GetHousehold(ctx, householdID)
	if err != nil {
		return nil, fmt.Errorf("load household: %w", err)
	}
	loc, err := time.LoadLocation(h.TimeZone)
	if err != nil {
		loc = time.UTC
	}
	items, err := s.pantry.List(ctx, householdID, pantry.ListQuery{Status: string(pantry.StatusInStock)})
	if err != nil {
		return nil, fmt.Errorf("load pantry items: %w", err)
	}
	return useIngredientsFrom(items, ids, s.now().In(loc).Format(pantry.DateLayout)), nil
}

// useIngredientsFrom picks the items named by ids, in that order, that are in
// stock and not expired on today.
func useIngredientsFrom(items []pantry.Item, ids []string, today string) []UseIngredient {
	byID := make(map[string]pantry.Item, len(items))
	for _, it := range items {
		byID[it.ID] = it
	}
	var out []UseIngredient
	for _, id := range ids {
		it, ok := byID[id]
		if !ok || it.Status != pantry.StatusInStock || pantry.Expired(it, today) || strings.TrimSpace(it.DisplayName) == "" {
			continue
		}
		out = append(out, UseIngredient{PantryItemID: it.ID, Name: it.DisplayName, Quantity: it.Quantity, Unit: it.Unit, item: it})
		if len(out) == MaxUseIngredients {
			break
		}
	}
	return out
}

// chosenOnHand is the week's chosen pantry items for the provider. Like the
// other pantry signals it is optional: failures are logged and ignored.
func (s *Service) chosenOnHand(ctx context.Context, householdID, week string) []UseIngredient {
	chosen, err := s.UseIngredients(ctx, householdID, week)
	if err != nil {
		s.logger.WarnContext(ctx, "load chosen ingredients for autopilot", "householdId", householdID, "week", week, "error", err)
		return nil
	}
	return chosen
}

// withChosen marks the chosen pantry items in onHand, adding the ones it
// doesn't have (a staple or spice the household picked anyway), and lists
// for each the recipes that need more of it than the pantry has for servings.
func withChosen(onHand []autopilot.OnHand, chosen []UseIngredient, catalog []catalogRecipe, servings int) []autopilot.OnHand {
	out := slices.Clone(onHand)
	for _, c := range chosen {
		name := normalizeValue(c.item.DisplayName)
		i := slices.IndexFunc(out, func(h autopilot.OnHand) bool { return h.Name == name })
		if i < 0 {
			out = append(out, autopilot.OnHand{Name: name, Label: onHandLabel(c.item, c.item.Storage == pantry.StorageFreezer)})
			i = len(out) - 1
		}
		out[i].Chosen = true
		out[i].ChosenName = strings.ToLower(strings.TrimSpace(c.item.DisplayName))
		out[i].NeedsMore = needsMore(c.item, catalog, servings)
	}
	return out
}

// needsMore returns the recipes that need more of item, for servings, than
// the pantry has. A recipe whose amount can't be compared with the pantry's
// (no amount, or units that don't convert) isn't listed.
func needsMore(item pantry.Item, catalog []catalogRecipe, servings int) []string {
	if item.Quantity == "" || item.Unit == "" {
		return nil
	}
	have, err := ingredients.ParseQuantity(item.Quantity)
	if err != nil {
		return nil
	}
	phrase := words(item.DisplayName)
	if len(phrase) == 0 {
		return nil
	}
	var out []string
	for _, cr := range catalog {
		if cr.recipe.IsAddon {
			continue
		}
		if need, ok := recipeNeed(cr.recipe, item, phrase, servings); ok && need.Cmp(have.Rat()) > 0 {
			out = append(out, cr.recipe.ID)
		}
	}
	slices.Sort(out)
	return out
}

// recipeNeed is how much of item, in its unit, the recipe's lines that name
// it need for servings. ok is false when no line names it or any amount is
// unknown.
func recipeNeed(r recipes.Recipe, item pantry.Item, phrase []string, servings int) (*big.Rat, bool) {
	total, found := new(big.Rat), false
	for _, line := range r.Ingredients {
		if !hasPhrase(words(line.Name), phrase) {
			continue
		}
		found = true
		a, ok := amountFor(line.Amounts, servings)
		if !ok {
			return nil, false
		}
		q, ok := a.ExactQuantity()
		if !ok || a.Unit == "" {
			return nil, false
		}
		converted, ok := pantry.ConvertNeed(item, line.Name, q.Rat(), a.Unit, item.Unit)
		if !ok {
			return nil, false
		}
		total.Add(total, converted)
	}
	return total, found
}

// amountFor is the line's amount for the smallest authored size that feeds
// servings, or the largest size when none does: the size the meal is cooked
// in.
func amountFor(amounts []recipes.Amount, servings int) (recipes.Amount, bool) {
	if len(amounts) == 0 {
		return recipes.Amount{}, false
	}
	sorted := slices.Clone(amounts)
	slices.SortFunc(sorted, func(a, b recipes.Amount) int { return a.Servings - b.Servings })
	for _, a := range sorted {
		if a.Servings >= servings {
			return a, true
		}
	}
	return sorted[len(sorted)-1], true
}

// words splits a name into lowercase words.
func words(s string) []string {
	return strings.FieldsFunc(strings.ToLower(s), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
}

// hasPhrase reports whether phrase's words appear in a row in name, allowing
// a plural "s" or "es" on each, the way the baseline matches ingredients.
func hasPhrase(name, phrase []string) bool {
	for start := 0; start+len(phrase) <= len(name); start++ {
		match := true
		for i, word := range phrase {
			if got := name[start+i]; got != word && got != word+"s" && got != word+"es" {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}
