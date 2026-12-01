package pantry

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"math/big"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// LeftoverRecipes lists a household's recipes for the one-time check.
// *recipes.Service implements it.
type LeftoverRecipes interface {
	Catalog(ctx context.Context, householdID string) ([]recipes.Recipe, error)
}

// SetLeftovers turns on leftover choices (leftovers.go). Without it every
// ingredient is kept, as before. recipes may be nil: no one-time check.
func (s *Service) SetLeftovers(store LeftoverStore, recipes LeftoverRecipes) *Service {
	s.leftovers, s.leftoverRecipes = store, recipes
	return s
}

// KeepWhatsLeftDays is how recently an Ask item must have been stocked to be
// asked about when the groceries are put away.
const KeepWhatsLeftDays = 14

// MaxLeftoverNames bounds the names one lookup decides.
const MaxLeftoverNames = 200

// LeftoverRulesFor loads the household's leftover rules. withFacts adds the
// one-time check, which reads the household's recipes; nothing that changes
// the pantry needs it (the suggestions never answer Don't keep).
func (s *Service) LeftoverRulesFor(ctx context.Context, householdID string, withFacts bool) (LeftoverRules, error) {
	if householdID == "" {
		return LeftoverRules{}, errHouseholdRequired
	}
	if s.leftovers == nil {
		return NewLeftoverRules(nil), nil
	}
	rows, err := s.leftovers.ListLeftoverPreferences(ctx, householdID)
	if err != nil {
		return LeftoverRules{}, fmt.Errorf("list leftover preferences: %w", err)
	}
	rules := NewLeftoverRules(rows)
	if withFacts && s.leftoverRecipes != nil {
		list, err := s.leftoverRecipes.Catalog(ctx, householdID)
		if err != nil {
			return LeftoverRules{}, fmt.Errorf("list recipes for leftovers: %w", err)
		}
		counts, units := recipeFacts(list)
		rules.facts = func(key string) ([]string, int) { return units[key], counts[key] }
	}
	return rules, nil
}

// recipeFacts counts the recipes that use each ingredient (by normalized
// name) and the units they measure it in.
func recipeFacts(list []recipes.Recipe) (counts map[string]int, units map[string][]string) {
	counts, units = map[string]int{}, map[string][]string{}
	for _, r := range list {
		seen := map[string]bool{}
		for _, ing := range r.Ingredients {
			key := ingredients.NormalizeName(ing.Name)
			if key == "" {
				continue
			}
			if !seen[key] {
				seen[key] = true
				counts[key]++
			}
			for _, a := range ing.Amounts {
				if u := strings.ToLower(a.Unit); u != "" && !slices.Contains(units[key], u) {
					units[key] = append(units[key], u)
				}
			}
		}
	}
	return counts, units
}

// DontKeepNames returns a function reporting whether the household tosses
// what's left of an ingredient, for the shopping module: a confirmed order
// line it doesn't keep stays out of the pantry, and there's no freeze card or
// bulk-pack offer for it.
func (s *Service) DontKeepNames(ctx context.Context, householdID string) (func(name string) bool, error) {
	rules, err := s.LeftoverRulesFor(ctx, householdID, false)
	if err != nil {
		return nil, err
	}
	return rules.DontKeep, nil
}

// LeftoverItem is one ingredient's choice.
type LeftoverItem struct {
	Key    string
	Name   string
	Choice LeftoverChoice
	Source LeftoverSource
	// Once is the one-time answer for the stock at home now, if any.
	Once LeftoverOnce
}

// LeftoverOverview is what GET .../pantry/leftovers returns.
type LeftoverOverview struct {
	Default LeftoverChoice
	// Choices are the household's own, by name.
	Choices []LeftoverPreference
	// Items decide every ingredient asked about: the names given, or else
	// every pantry item and every ingredient of the household's recipes.
	Items []LeftoverItem
	// KeepWhatsLeft are pantry items stocked lately whose choice is Ask and
	// that nobody answered yet: what putting the groceries away asks about.
	KeepWhatsLeft []LeftoverItem
}

// Leftovers returns the household's leftover choices and decides names (or,
// with none, everything it knows).
func (s *Service) Leftovers(ctx context.Context, householdID string, names []string) (LeftoverOverview, error) {
	if len(names) > MaxLeftoverNames {
		return LeftoverOverview{}, invalid("Ask about %d items or fewer at a time.", MaxLeftoverNames)
	}
	rules, err := s.LeftoverRulesFor(ctx, householdID, true)
	if err != nil {
		return LeftoverOverview{}, err
	}
	items, err := s.store.ListItems(ctx, householdID, ListFilter{})
	if err != nil {
		return LeftoverOverview{}, fmt.Errorf("list pantry items: %w", err)
	}
	out := LeftoverOverview{Default: rules.Default}
	for _, p := range rules.ByKey {
		if p.Choice.Valid() {
			out.Choices = append(out.Choices, p)
		}
	}
	slices.SortFunc(out.Choices, func(a, b LeftoverPreference) int {
		return cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
	})

	seen := map[string]bool{}
	add := func(f LeftoverFacts) {
		if f.Key == "" {
			f.Key = ingredients.NormalizeName(f.Name)
		}
		if f.Key == "" || seen[f.Key] {
			return
		}
		seen[f.Key] = true
		d := rules.Decide(f)
		out.Items = append(out.Items, LeftoverItem{Key: f.Key, Name: strings.TrimSpace(f.Name), Choice: d.Choice, Source: d.Source, Once: rules.ByKey[f.Key].Once})
	}
	byKey := map[string]Item{}
	for _, it := range items {
		byKey[it.Key] = it
	}
	if len(names) > 0 {
		for _, n := range names {
			key := ingredients.NormalizeName(n)
			if it, ok := byKey[key]; ok {
				add(LeftoverFacts{Name: n, Key: key, Category: it.Category, Staple: it.IsStaple})
			} else {
				add(LeftoverFacts{Name: n, Key: key})
			}
		}
	} else {
		for _, it := range items {
			add(LeftoverFacts{Name: it.DisplayName, Key: it.Key, Category: it.Category, Staple: it.IsStaple})
		}
		if s.leftoverRecipes != nil {
			list, err := s.leftoverRecipes.Catalog(ctx, householdID)
			if err != nil {
				return LeftoverOverview{}, fmt.Errorf("list recipes for leftovers: %w", err)
			}
			for _, r := range list {
				for _, ing := range r.Ingredients {
					add(LeftoverFacts{Name: ing.Name})
				}
			}
		}
		for _, p := range out.Choices {
			add(LeftoverFacts{Name: p.Name, Key: p.Key})
		}
	}

	since := s.now().Add(-KeepWhatsLeftDays * 24 * time.Hour)
	for _, it := range items {
		if it.Status == StatusOut || rules.ByKey[it.Key].Once != "" {
			continue
		}
		stocked := it.CreatedAt
		if it.Tracking != nil && it.Tracking.CycleStartedAt.After(stocked) {
			stocked = it.Tracking.CycleStartedAt
		}
		if stocked.Before(since) {
			continue
		}
		d := rules.Decide(LeftoverFacts{Name: it.DisplayName, Key: it.Key, Category: it.Category, Staple: it.IsStaple})
		if d.Choice == LeftoversAsk {
			out.KeepWhatsLeft = append(out.KeepWhatsLeft, LeftoverItem{Key: it.Key, Name: it.DisplayName, Choice: d.Choice, Source: d.Source})
		}
	}
	return out, nil
}

// validLeftoverName checks a name for a choice and returns it trimmed with
// its key.
func validLeftoverName(name string) (string, string, error) {
	name = strings.TrimSpace(name)
	key := ingredients.NormalizeName(name)
	switch {
	case key == "":
		return "", "", invalid("Say which item.")
	case utf8.RuneCountInString(name) > MaxNameLength:
		return "", "", invalid("That name is too long.")
	}
	return name, key, nil
}

func (s *Service) leftoverRow(ctx context.Context, householdID, key string) (LeftoverPreference, error) {
	rows, err := s.leftovers.ListLeftoverPreferences(ctx, householdID)
	if err != nil {
		return LeftoverPreference{}, fmt.Errorf("list leftover preferences: %w", err)
	}
	for _, p := range rows {
		if p.Key == key {
			return p, nil
		}
	}
	return LeftoverPreference{HouseholdID: householdID, Key: key}, nil
}

func (s *Service) leftoverWriter(actor households.Membership) error {
	if err := authorizeEdit(actor); err != nil {
		return err
	}
	if s.leftovers == nil {
		return errLeftoversNotConfigured
	}
	return nil
}

// SetLeftoverDefault sets the household default for every ingredient
// without its own choice.
func (s *Service) SetLeftoverDefault(ctx context.Context, actor households.Membership, choice LeftoverChoice) (LeftoverChoice, error) {
	if err := s.leftoverWriter(actor); err != nil {
		return "", err
	}
	if !choice.Valid() {
		return "", invalid("Choose Keep in Pantry, Ask me, or Don’t keep.")
	}
	_, err := s.leftovers.PutLeftoverPreference(ctx, LeftoverPreference{
		HouseholdID: actor.HouseholdID, Choice: choice, UpdatedBy: actor.UserID, UpdatedAt: s.timestamp(),
	})
	return choice, err
}

// SetLeftoverChoice records the household's choice for one ingredient. A
// one-time answer it had stays.
func (s *Service) SetLeftoverChoice(ctx context.Context, actor households.Membership, name string, choice LeftoverChoice) (LeftoverPreference, error) {
	if err := s.leftoverWriter(actor); err != nil {
		return LeftoverPreference{}, err
	}
	if !choice.Valid() {
		return LeftoverPreference{}, invalid("Choose Keep in Pantry, Ask me, or Don’t keep.")
	}
	name, key, err := validLeftoverName(name)
	if err != nil {
		return LeftoverPreference{}, err
	}
	row, err := s.leftoverRow(ctx, actor.HouseholdID, key)
	if err != nil {
		return LeftoverPreference{}, err
	}
	row.Name, row.Choice, row.UpdatedBy, row.UpdatedAt = name, choice, actor.UserID, s.timestamp()
	return s.leftovers.PutLeftoverPreference(ctx, row)
}

// RemoveLeftoverChoice forgets the household's choice for one ingredient, so
// the default decides it again. Removing one that isn't there succeeds, so a
// queued retry is safe.
func (s *Service) RemoveLeftoverChoice(ctx context.Context, actor households.Membership, name string) error {
	if err := s.leftoverWriter(actor); err != nil {
		return err
	}
	_, key, err := validLeftoverName(name)
	if err != nil {
		return err
	}
	row, err := s.leftoverRow(ctx, actor.HouseholdID, key)
	if err != nil {
		return err
	}
	if row.Once != "" {
		row.Choice, row.UpdatedBy, row.UpdatedAt = "", actor.UserID, s.timestamp()
		_, err = s.leftovers.PutLeftoverPreference(ctx, row)
		return err
	}
	if err := s.leftovers.DeleteLeftoverPreference(ctx, actor.HouseholdID, key); err != nil && !errors.Is(err, ErrNotFound) {
		return err
	}
	return nil
}

// AnswerKeepWhatsLeft records "Keep what's left?" from putting the groceries
// away: keep, or use it for this week's meals and toss the rest. remember
// also makes it the household's choice for the ingredient.
func (s *Service) AnswerKeepWhatsLeft(ctx context.Context, actor households.Membership, name string, keep, remember bool) (LeftoverPreference, error) {
	if err := s.leftoverWriter(actor); err != nil {
		return LeftoverPreference{}, err
	}
	name, key, err := validLeftoverName(name)
	if err != nil {
		return LeftoverPreference{}, err
	}
	row, err := s.leftoverRow(ctx, actor.HouseholdID, key)
	if err != nil {
		return LeftoverPreference{}, err
	}
	row.Name, row.UpdatedBy, row.UpdatedAt = name, actor.UserID, s.timestamp()
	row.Once = OnceToss
	if keep {
		row.Once = OnceKeep
	}
	if remember {
		row.Choice = LeftoversDontKeep
		if keep {
			row.Choice = LeftoversKeep
		}
	}
	return s.leftovers.PutLeftoverPreference(ctx, row)
}

// MealLeftover is a pantry item a meal will leave some of, and what happens
// to the rest unless the household says otherwise.
type MealLeftover struct {
	ItemID string
	Key    string
	Name   string
	// Choice is the household's for it, with a one-time answer applied:
	// keep, ask (no answer yet), or dont_keep.
	Choice LeftoverChoice
	Source LeftoverSource
}

// MealLeftovers lists the pantry items cooking recipeID for servings will
// leave some of whose rest isn't simply kept: Ask (the app asks) and Don't
// keep (tossed unless the household saves it this time). Kept items aren't
// listed, so marking a meal made only asks when there's something to decide.
func (s *Service) MealLeftovers(ctx context.Context, householdID, recipeID, entryID string, servings int) ([]MealLeftover, error) {
	if householdID == "" {
		return nil, errHouseholdRequired
	}
	if s.recipes == nil || recipeID == "" {
		return nil, nil
	}
	if servings < 1 {
		return nil, invalid("Say how many servings.")
	}
	recipe, err := s.recipes.Get(ctx, householdID, recipeID)
	if errors.Is(err, recipes.ErrNotFound) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("load recipe: %w", err)
	}
	m := CookedMeal{HouseholdID: householdID, RecipeID: recipeID, EntryID: entryID, Servings: servings, OccurredAt: s.now()}
	needs, _, err := s.cookNeeds(ctx, m, recipe)
	if err != nil {
		return nil, err
	}
	lines, err := s.matchNeeds(ctx, m, needs)
	if err != nil || len(lines) == 0 {
		return nil, err
	}
	rules, err := s.LeftoverRulesFor(ctx, householdID, true)
	if err != nil {
		return nil, err
	}
	settings, err := s.Settings(ctx, householdID)
	if err != nil {
		return nil, err
	}
	used := map[string]*big.Rat{}
	measured := map[string]bool{}
	var order []string
	for _, l := range lines {
		if _, ok := measured[l.ItemID]; !ok {
			order = append(order, l.ItemID)
			measured[l.ItemID] = true
			used[l.ItemID] = new(big.Rat)
		}
		if l.Deducted == "" {
			measured[l.ItemID] = false
			continue
		}
		used[l.ItemID].Add(used[l.ItemID], ratOf(l.Deducted))
	}
	var out []MealLeftover
	for _, id := range order {
		item, err := s.store.GetItem(ctx, householdID, id)
		if errors.Is(err, ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if item.Status == StatusOut {
			continue
		}
		if measured[id] {
			if est := s.Estimate(item, settings); est != nil && est.Remaining != nil && est.Remaining.Cmp(used[id]) <= 0 {
				continue // the meal uses it up
			}
		}
		d := rules.Decide(LeftoverFacts{Name: item.DisplayName, Key: item.Key, Category: item.Category, Staple: item.IsStaple})
		switch rules.ByKey[item.Key].Once {
		case OnceKeep:
			d.Choice = LeftoversKeep
		case OnceToss:
			d.Choice = LeftoversDontKeep
		}
		if d.Choice == LeftoversKeep {
			continue
		}
		out = append(out, MealLeftover{ItemID: item.ID, Key: item.Key, Name: item.DisplayName, Choice: d.Choice, Source: d.Source})
	}
	return out, nil
}

// applyCookLeftovers tosses what's left of the items a cooked meal used when
// the household doesn't keep them: the meal's own answer (Save the rest /
// Toss it) first, then a one-time answer from putting the groceries away,
// then the household's choice. Ask with no answer keeps it.
func (s *Service) applyCookLeftovers(ctx context.Context, m CookedMeal, lines []CookLine) error {
	if s.leftovers == nil && len(m.Leftovers) == 0 {
		return nil
	}
	rules, err := s.LeftoverRulesFor(ctx, m.HouseholdID, false)
	if err != nil {
		return err
	}
	var errs []error
	done := map[string]bool{}
	for _, line := range lines {
		if done[line.ItemID] {
			continue
		}
		done[line.ItemID] = true
		item, err := s.store.GetItem(ctx, m.HouseholdID, line.ItemID)
		if errors.Is(err, ErrNotFound) {
			continue
		}
		if err != nil {
			errs = append(errs, err)
			continue
		}
		toss := rules.countsAsNone(item)
		once := rules.ByKey[item.Key].Once
		switch once {
		case OnceKeep:
			toss = false
		case OnceToss:
			toss = true
		}
		switch m.Leftovers[item.Key] {
		case OnceKeep:
			toss = false
		case OnceToss:
			toss = true
		}
		if !toss {
			continue
		}
		if err := s.store.DeleteItem(ctx, m.HouseholdID, item.ID); err != nil && !errors.Is(err, ErrNotFound) {
			errs = append(errs, fmt.Errorf("toss %s: %w", item.ID, err))
			continue
		}
		if once != "" && s.leftovers != nil {
			if err := s.clearOnce(ctx, rules.ByKey[item.Key]); err != nil {
				errs = append(errs, err)
			}
		}
	}
	return errors.Join(errs...)
}

// clearOnce forgets a one-time answer once the stock it was about is gone.
func (s *Service) clearOnce(ctx context.Context, row LeftoverPreference) error {
	if row.Choice == "" {
		if err := s.leftovers.DeleteLeftoverPreference(ctx, row.HouseholdID, row.Key); err != nil && !errors.Is(err, ErrNotFound) {
			return err
		}
		return nil
	}
	row.Once, row.UpdatedAt = "", s.timestamp()
	_, err := s.leftovers.PutLeftoverPreference(ctx, row)
	return err
}
