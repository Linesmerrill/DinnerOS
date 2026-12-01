package shopping

import (
	"context"
	"fmt"
	"math/big"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
	"github.com/Linesmerrill/DinnerOS/api/internal/recommendations"
)

// This file finds the lines where the store's smallest package is far bigger
// than the week needs, and offers the two ways out
// (docs/shopping-providers.md#bulk-packs).
//
// The package math already computes both halves of the question. Coverage
// (coverage.go) decides whether a package is bought for the week or by exact
// measure, and leftoverOf (leftovers.go) measures what a line's packages hold
// against what the week's meals use. A bulk pack is what happens when those
// two disagree loudly: a per_week line whose packages hold far more than the
// week needs, and which the pantry isn't tracking — because a four-pound pork
// loin bought for ten ounces is not "in stock on a shelf", and the leftovers
// rule is right to refuse it.
//
// What is left is a real 54 ounces of pork with nowhere to go. So:
//
//  1. Plan another meal. Autopilot ranks the household's own recipes that use
//     the same ingredient for the week's open day (LeftoverPicks). Accepting
//     one is an ordinary plan change; nothing here writes the plan.
//  2. Freeze it. Portion, seal, and record it as a frozen pantry item with
//     the amount actually sealed (pantry.Service.Freeze). Later weeks then
//     read it from the freezer instead of buying another loin.
//
// Both are offers. A member who does neither loses nothing they had before.

// MinBulkSurplusPercent is the share of a line's packages the week must leave
// unused before it counts as a bulk pack. Half is the threshold because below
// it the surplus is a portion, not a second meal: a 16 oz pack for 10 oz is
// ordinary shopping, and a 64 oz pack for 10 oz is not.
const MinBulkSurplusPercent = 50

// BulkPack is one confirmed-or-pending handoff line whose packages hold far
// more than the week needs.
type BulkPack struct {
	LineSource
	LineID      string
	ProductID   string
	ProductName string
	PackageSize *PackageSize
	// Packages is what the line bought (confirmed when it is, else what the
	// links asked for).
	Packages int
	// Unit is the package size's unit; every amount below is in it.
	Unit string
	// Bought, Needed, and Surplus are exact amounts ("27/2").
	Bought  string
	Needed  string
	Surplus string
	// MealNeed is what the week's meals take in all, in the pack's unit:
	// Needed plus what the pantry already had (HandoffLine.Needed). One
	// dinner's portion comes from it, never from Needed alone: a pack bought
	// to top up 9 oz on hand to a 10 oz dinner is not a pack of 1 oz dinners
	// (Merrill, Nov 22: "12 bags to freeze" of under an ounce of pork each).
	MealNeed string
	// SurplusPercent is Surplus ÷ Bought as a whole percent.
	SurplusPercent int
	// Freezable is true when the category is one that freezes well, so
	// "portion and seal it" is worth offering.
	Freezable bool
	// Frozen is true when this line's remainder is already in the freezer.
	Frozen bool
	// Suggestions are recipes to plan later in the same week, best first.
	// Empty when the household has none, or the week has no open day.
	Suggestions []recommendations.LeftoverPick
}

// BulkPacks are a handoff's bulk packs, with the week they belong to.
type BulkPacks struct {
	HouseholdID string
	Week        string
	Provider    providers.Key
	HandoffID   string
	Packs       []BulkPack
}

// freezableCategories freeze and come back as food. Produce and dairy are
// deliberately absent: a frozen bag of spinach is a different product from
// the fresh bunch a recipe asked for, and telling someone to seal sour cream
// would be bad advice given confidently.
var freezableCategories = map[string]bool{
	ingredients.CategoryMeatSeafood: true,
	ingredients.CategoryBakery:      true,
	ingredients.CategoryDeli:        true,
	ingredients.CategoryFrozen:      true,
}

// BulkPacks returns the handoff's lines whose packages leave at least
// MinBulkSurplusPercent of what they bought unused, each with the recipes
// Autopilot would plan for the rest.
//
// Suggestions are best effort: a ranking failure is logged and the pack comes
// back without them, because "you bought four pounds" is useful on its own.
func (s *Service) BulkPacks(ctx context.Context, householdID, handoffID string) (BulkPacks, error) {
	h, err := s.GetHandoff(ctx, householdID, handoffID)
	if err != nil {
		return BulkPacks{}, err
	}
	out := BulkPacks{
		HouseholdID: householdID, Week: h.Week, Provider: h.Provider, HandoffID: h.ID, Packs: []BulkPack{},
	}
	frozen, err := s.frozenLines(ctx, householdID)
	if err != nil {
		return BulkPacks{}, err
	}
	// No freeze offer for what the household doesn't keep.
	dontKeep := s.dontKeepNames(ctx, householdID)
	var sources []LineSource
	for _, l := range h.Lines {
		pack, ok := bulkPackOf(l)
		if !ok || dontKeep(l.Name) {
			continue
		}
		pack.Frozen = frozen[h.ID][l.ID]
		out.Packs = append(out.Packs, pack)
		sources = append(sources, pack.LineSource)
	}
	for i, picks := range s.leftoverPicks(ctx, householdID, h.Week, sources) {
		out.Packs[i].Suggestions = picks
	}
	return out, nil
}

// bulkPackOf measures one line. ok is false when the line isn't a bulk pack:
// it was skipped, its packages carry over by measure, the amounts don't
// convert, the pantry is tracking the leftover, or the surplus is ordinary.
func bulkPackOf(l HandoffLine) (BulkPack, bool) {
	if l.Status == LineSkipped || l.Coverage != providers.CoveragePerWeek {
		return BulkPack{}, false
	}
	packages := l.Packages
	if l.Status == LineConfirmed {
		packages = l.ConfirmedPackages
	}
	if packages <= 0 {
		return BulkPack{}, false
	}
	// A tracked leftover is already recorded as pantry stock, and next week's
	// list already knows about it; there is nothing to rescue.
	if pantryTrackingFor(l, packages) == PantryTracked {
		return BulkPack{}, false
	}
	left := leftoverOf(l, packages)
	if !left.Measured || left.Bought.Sign() <= 0 {
		return BulkPack{}, false
	}
	surplus := new(big.Rat).Sub(left.Bought, left.Needed)
	if surplus.Sign() <= 0 {
		return BulkPack{}, false
	}
	// surplus ÷ bought ≥ MinBulkSurplusPercent ÷ 100. Meat is the exception:
	// any extra meat is either a bag for a future dinner or a handful to
	// throw in or toss, and the member wants to be told which, even when it
	// is a 19 oz pack for a 10 oz dinner.
	scaled := new(big.Rat).Mul(surplus, big.NewRat(100, 1))
	if l.Category != ingredients.CategoryMeatSeafood &&
		scaled.Cmp(new(big.Rat).Mul(left.Bought, big.NewRat(MinBulkSurplusPercent, 1))) < 0 {
		return BulkPack{}, false
	}
	pct := new(big.Rat).Quo(scaled, left.Bought)
	mealNeed := left.Needed
	if whole := mealNeedOf(l); whole != nil && whole.Cmp(mealNeed) > 0 {
		mealNeed = whole
	}
	pack := BulkPack{
		LineSource: l.LineSource, LineID: l.ID, ProductID: l.ProductID, ProductName: l.ProductName,
		PackageSize: l.PackageSize, Packages: packages,
		Bought: left.Bought.RatString(), Needed: left.Needed.RatString(), Surplus: surplus.RatString(),
		MealNeed:       mealNeed.RatString(),
		SurplusPercent: int(new(big.Int).Quo(pct.Num(), pct.Denom()).Int64()),
		Freezable:      freezableCategories[l.Category],
	}
	if l.PackageSize != nil {
		pack.Unit = l.PackageSize.Unit
	}
	return pack, true
}

// mealNeedOf is the meals' whole need in the pack's unit, when the pantry
// covered part of it (the line's Needed); nil otherwise or when it can't be
// converted.
func mealNeedOf(l HandoffLine) *big.Rat {
	if l.Needed == nil {
		return nil
	}
	count := providers.CountPackagesFor(needsOf([]Amount{*l.Needed}), amountFromSize(l.PackageSize), l.Coverage,
		providers.Item{Name: l.Name, Category: l.Category})
	if count.Needed == nil || len(count.Unconverted) > 0 {
		return nil
	}
	return count.Needed.Quantity.Rat()
}

// frozenLines are the household's sealed remainders, by handoff ID and then
// line ID, from one read of the freezer. Without a freezer reader nothing is
// frozen, which is true enough.
func (s *Service) frozenLines(ctx context.Context, householdID string) (map[string]map[string]bool, error) {
	out := map[string]map[string]bool{}
	if s.frozen == nil {
		return out, nil
	}
	stock, err := s.frozen.FrozenStock(ctx, householdID)
	if err != nil {
		return nil, fmt.Errorf("list frozen pantry items: %w", err)
	}
	for _, f := range stock {
		if id, lineID, ok := splitFrozenFrom(f.Item.FrozenFrom); ok {
			if out[id] == nil {
				out[id] = map[string]bool{}
			}
			out[id][lineID] = true
		}
	}
	return out, nil
}

func splitFrozenFrom(ref string) (handoffID, lineID string, ok bool) {
	for i := len(ref) - 1; i >= 0; i-- {
		if ref[i] == ':' {
			return ref[:i], ref[i+1:], i > 0 && i < len(ref)-1
		}
	}
	return "", "", false
}

// leftoverPicks asks the planner for second meals for each of a week's
// packs, in order, with one request for all of them: the planner then reads
// the household's catalog once rather than once per pack. It never fails the
// read: a pack is worth showing with no suggestions at all.
func (s *Service) leftoverPicks(
	ctx context.Context, householdID, week string, sources []LineSource,
) [][]recommendations.LeftoverPick {
	out := make([][]recommendations.LeftoverPick, len(sources))
	if s.leftovers == nil || len(sources) == 0 {
		return out
	}
	queries := make([]recommendations.LeftoverQuery, len(sources))
	for i, src := range sources {
		queries[i] = recommendations.LeftoverQuery{IngredientID: src.IngredientID(), IngredientName: src.Name}
	}
	res, err := s.leftovers.LeftoverPicksFor(ctx, householdID, week, queries, 0)
	if err != nil {
		s.logger.WarnContext(ctx, "bulk pack suggestions failed",
			"householdId", householdID, "week", week, "packs", len(sources), "error", err)
		return out
	}
	for i, r := range res {
		if i >= len(out) {
			break
		}
		if r.Err != nil {
			s.logger.WarnContext(ctx, "bulk pack suggestions failed",
				"householdId", householdID, "week", week, "ingredientKey", sources[i].IngredientKey, "error", r.Err)
			continue
		}
		out[i] = r.Picks
	}
	return out
}

// FrozenStockReader lists a household's frozen pantry items.
// *pantry.Service implements it.
type FrozenStockReader interface {
	FrozenStock(ctx context.Context, householdID string) ([]pantry.FrozenItem, error)
}

// LeftoverPlanner ranks recipes that use an ingredient again later in the
// same week, for many ingredients at once. *recommendations.Service
// implements it.
type LeftoverPlanner interface {
	LeftoverPicksFor(
		ctx context.Context, householdID, week string, queries []recommendations.LeftoverQuery, limit int,
	) ([]recommendations.LeftoverResult, error)
}
