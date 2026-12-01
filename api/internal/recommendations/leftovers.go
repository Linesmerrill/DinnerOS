package recommendations

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"runtime"
	"slices"
	"sync"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// This file answers one question for the bulk-pack assistant
// (internal/shopping/bulkpack.go): the store's smallest pork loin is four
// pounds and Thursday uses ten ounces of it — what else could the household
// cook this week that uses the rest?
//
// It is deliberately not a new recommender. The candidates are the
// household's own recipes that call for the ingredient, and the ranking is
// Autopilot's: the same Input the planner builds, with the week's planned
// meals fixed so variety, cook-time balance and weekday rules still apply,
// and the catalog narrowed to the candidates. Whatever Autopilot learns
// about this household, a leftover suggestion learns too.

// MaxLeftoverPicks bounds how many second meals one ingredient suggests.
const MaxLeftoverPicks = 3

// LeftoverPick is a recipe worth planning later in the week because it uses
// an ingredient the week already bought too much of.
type LeftoverPick struct {
	RecipeID   string
	RecipeName string
	// ImageURL is the recipe's picture, or "".
	ImageURL string
	// Day is the open day Autopilot ranked it for ("thu").
	Day string
	// Servings is the authored serving size to cook.
	Servings int
	// CookMinutes is the recipe's total time, or 0 when unknown.
	CookMinutes int
	Score       float64
	// Reasons explain the pick in words, Autopilot's own.
	Reasons []Reason
}

// LeftoverPicks ranks the household's recipes that use an ingredient and
// aren't already in the week's plan, as meals for the week's first open day.
// The ingredient is named by its catalog ID, its name, or both, because a
// grocery line may carry either.
//
// It returns at most limit picks (MaxLeftoverPicks when limit is 0), best
// first, and no error when there simply aren't any: a bulk pack with nothing
// to pair it with is an ordinary outcome, not a failure.
func (s *Service) LeftoverPicks(
	ctx context.Context, householdID, week, ingredientID, ingredientName string, limit int,
) ([]LeftoverPick, error) {
	if householdID == "" {
		return nil, errors.New("recommendations: household id is required")
	}
	if err := validLeftoverQuery(LeftoverQuery{IngredientID: ingredientID, IngredientName: ingredientName}); err != nil {
		return nil, err
	}
	res, err := s.LeftoverPicksFor(ctx, householdID, week,
		[]LeftoverQuery{{IngredientID: ingredientID, IngredientName: ingredientName}}, limit)
	if err != nil {
		return nil, err
	}
	return res[0].Picks, res[0].Err
}

// LeftoverQuery names one ingredient to find second meals for, by its catalog
// ID, its name, or both.
type LeftoverQuery struct {
	IngredientID   string
	IngredientName string
}

// LeftoverResult is one query's answer: its picks, or why it has none.
type LeftoverResult struct {
	Picks []LeftoverPick
	Err   error
}

// LeftoverPicksFor answers LeftoverPicks for many ingredients of one week at
// once. The plan, the household's catalog, and the rest of Autopilot's input
// are loaded and built once and shared by every query, which is what makes a
// week of bulk packs cost one catalog read rather than one per pack (a Done
// on the prep checklist took half a minute when each pack built its own).
//
// The result has one entry per query, in order. A query that can't be
// answered (no ingredient named, or the ranker failed) carries its error and
// leaves the others alone; the error return is for what all of them share:
// the week, the plan, or the input.
func (s *Service) LeftoverPicksFor(
	ctx context.Context, householdID, week string, queries []LeftoverQuery, limit int,
) ([]LeftoverResult, error) {
	if householdID == "" {
		return nil, errors.New("recommendations: household id is required")
	}
	if limit <= 0 || limit > MaxLeftoverPicks {
		limit = MaxLeftoverPicks
	}
	out := make([]LeftoverResult, len(queries))
	pending := 0
	for i, q := range queries {
		if out[i].Err = validLeftoverQuery(q); out[i].Err == nil {
			pending++
		}
	}
	if pending == 0 {
		return out, nil
	}
	w, err := planning.ParseWeek(week)
	if err != nil {
		return nil, err
	}
	plan, err := s.plans.Get(ctx, householdID, w.String())
	if err != nil {
		return nil, fmt.Errorf("load plan: %w", err)
	}
	profile, err := s.Profile(ctx, householdID)
	if err != nil {
		return nil, err
	}
	wc, err := s.WeekContext(ctx, householdID, w.String())
	if err != nil {
		return nil, err
	}
	// The prep checklist asks on every Done, so the catalog's derived
	// attributes are kept between requests (catalog_cache.go).
	in, data, err := s.buildInputFrom(ctx, householdID, w, profile, wc, plan, DeviceSignals{}, s.leftoverCatalog)
	if err != nil {
		return nil, err
	}
	planned := map[string]bool{}
	for _, e := range plan.Entries {
		planned[e.RecipeID] = true
	}
	loc := data.loc
	if loc == nil {
		loc = time.UTC
	}
	days := openDays(plan, in.WeekStart, s.now().In(loc).Format(time.DateOnly))
	if len(in.Preferences.PlanDays) > 0 {
		// Only the days the household plans dinner on.
		days = slices.DeleteFunc(days, func(d autopilot.Day) bool { return !slices.Contains(in.Preferences.PlanDays, d) })
	}
	uses := newIngredientUses(data, planned)
	// Each ingredient is ranked on its own, from the shared input, so they
	// rank side by side: the input is only read, and each writes its own
	// result.
	var wg sync.WaitGroup
	limiter := make(chan struct{}, max(runtime.GOMAXPROCS(0), 1))
	for i, q := range queries {
		if out[i].Err != nil {
			continue
		}
		wg.Add(1)
		limiter <- struct{}{}
		go func() {
			defer func() { <-limiter; wg.Done() }()
			out[i].Picks, out[i].Err = s.leftoverPicks(ctx, in, data, uses, days, q, limit)
		}()
	}
	wg.Wait()
	return out, nil
}

// ingredientUses lists the recipes not in the week's plan that call for each
// ingredient, by catalog ID when the line has one and by normalized name —
// the same two keys a grocery line can carry — read once for every query of
// a batch.
type ingredientUses struct {
	byID, byName map[string]map[string]bool
}

func newIngredientUses(data inputData, planned map[string]bool) ingredientUses {
	u := ingredientUses{byID: map[string]map[string]bool{}, byName: map[string]map[string]bool{}}
	add := func(m map[string]map[string]bool, key, recipeID string) {
		if m[key] == nil {
			m[key] = map[string]bool{}
		}
		m[key][recipeID] = true
	}
	for id, r := range data.byID {
		if planned[id] {
			continue
		}
		keys := data.nameKeys[id]
		for i, ing := range r.Ingredients {
			if ing.IngredientID != "" {
				add(u.byID, ing.IngredientID, id)
			}
			var name string
			if keys != nil {
				name = keys[i]
			} else {
				name = ingredients.NormalizeName(ing.Name)
			}
			if name != "" {
				add(u.byName, name, id)
			}
		}
	}
	return u
}

// candidates are the recipes not in the plan that call for the ingredient,
// by its catalog ID or its normalized name.
func (u ingredientUses) candidates(ingredientID, nameKey string) map[string]bool {
	out := map[string]bool{}
	if ingredientID != "" {
		for id := range u.byID[ingredientID] {
			out[id] = true
		}
	}
	if nameKey != "" {
		for id := range u.byName[nameKey] {
			out[id] = true
		}
	}
	return out
}

// validLeftoverQuery checks that a query names an ingredient.
func validLeftoverQuery(q LeftoverQuery) error {
	if q.IngredientID == "" && ingredients.NormalizeName(q.IngredientName) == "" {
		return invalidf("a leftover suggestion needs an ingredient")
	}
	return nil
}

// leftoverPicks ranks one ingredient's candidates with the week's shared
// input. in is a copy; its catalog is narrowed on a clone, so the next query
// sees the whole catalog again.
func (s *Service) leftoverPicks(
	ctx context.Context, in autopilot.Input, data inputData, uses ingredientUses,
	days []autopilot.Day, q LeftoverQuery, limit int,
) ([]LeftoverPick, error) {
	// The input already carries the household's whole recipe catalog, so
	// which recipes use the ingredient is a question about data in hand.
	candidates := uses.candidates(q.IngredientID, ingredients.NormalizeName(q.IngredientName))
	if len(candidates) == 0 {
		return nil, nil
	}
	// Narrow the catalog rather than rank everything and filter: the day's
	// hard constraints and the week's variety penalties then apply to the
	// candidates themselves, which is the whole point of reusing the ranker.
	in.Catalog = slices.DeleteFunc(slices.Clone(in.Catalog), func(item autopilot.Item) bool {
		return !candidates[item.ID]
	})
	if len(in.Catalog) == 0 {
		return nil, nil
	}
	if len(days) == 0 {
		// Every day left is taken (or none left is one the household plans
		// dinner on), so there is nowhere to put a second meal. The member
		// can still plan one by hand; this just has nothing to add.
		return nil, nil
	}
	// Autopilot scores every candidate for every open day, with the day's
	// weekday rules, cook-time limits, and the week's variety. Then each
	// recipe goes on the day it fits best: taco night's tacos land on taco
	// night, not on whichever open day happened to come first. Best pairs
	// first, one recipe per day while there are days to spare.
	ranked := make(map[autopilot.Day][]autopilot.Recommendation, len(days))
	for _, day := range days {
		res, err := s.provider.RankMeals(ctx, autopilot.RankRequest{Input: in, Day: day, Limit: autopilot.MaxRankLimit})
		if err != nil {
			return nil, fmt.Errorf("rank meals: %w", err)
		}
		ranked[day] = res.Items
	}
	out := make([]LeftoverPick, 0, limit)
	for _, p := range placePicks(days, ranked, limit) {
		out = append(out, leftoverPick(data.byID[p.item.ItemID], p.item, p.day))
	}
	return out, nil
}

type placedPick struct {
	day  autopilot.Day
	item autopilot.Recommendation
}

// placePicks puts each recipe on the open day it scores best on, best pairs
// first and one recipe per day while there are days to spare, so taco
// night's tacos land on taco night rather than on the first open day. The
// picks come back in the week's day order.
func placePicks(days []autopilot.Day, ranked map[autopilot.Day][]autopilot.Recommendation, limit int) []placedPick {
	var options []placedPick
	for _, day := range days {
		for _, item := range ranked[day] {
			options = append(options, placedPick{day: day, item: item})
		}
	}
	slices.SortStableFunc(options, func(a, b placedPick) int { return cmp.Compare(b.item.Score, a.item.Score) })
	var out []placedPick
	picked, used := map[string]bool{}, map[autopilot.Day]int{}
	for perDay := 1; len(out) < limit && perDay <= limit; perDay++ {
		for _, o := range options {
			if len(out) == limit {
				break
			}
			if picked[o.item.ItemID] || used[o.day] >= perDay {
				continue
			}
			picked[o.item.ItemID] = true
			used[o.day]++
			out = append(out, o)
		}
	}
	slices.SortStableFunc(out, func(a, b placedPick) int {
		return cmp.Compare(slices.Index(days, a.day), slices.Index(days, b.day))
	})
	return out
}

func leftoverPick(r recipes.Recipe, item autopilot.Recommendation, day autopilot.Day) LeftoverPick {
	pick := LeftoverPick{
		RecipeID: item.ItemID, RecipeName: r.Name, ImageURL: r.ImageURL, Day: string(day),
		Servings: item.Servings, CookMinutes: r.CookMinutes(), Score: item.Score,
	}
	for _, reason := range item.Reasons {
		pick.Reasons = append(pick.Reasons, Reason{Code: reason.Code, Text: reason.Text})
	}
	return pick
}

// openDays are the week's days with no meal planned, from today on (a day
// already gone is no place for a second meal), in the household's own order.
// today is a date ("2026-09-27") in the household's time zone.
func openDays(plan planning.Plan, first autopilot.Day, today string) []autopilot.Day {
	taken := map[string]bool{}
	for _, e := range plan.Entries {
		taken[string(e.Day)] = true
	}
	var out []autopilot.Day
	for _, code := range planning.DaysFrom(planning.Day(first)) {
		if taken[string(code)] {
			continue
		}
		if date := plan.DateOf(code); date != "" && date < today {
			continue
		}
		out = append(out, autopilot.Day(code))
	}
	return out
}
