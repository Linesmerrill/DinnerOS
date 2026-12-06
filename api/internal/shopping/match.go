package shopping

import (
	"math"
	"slices"
	"strconv"
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
)

// This file holds the pure matching of a week's grocery list to saved
// products: which lines go in the cart, their package counts, and the cart
// links. It has no I/O.

// unnamedKeyPrefix keys grocery lines without a catalog ingredient ID
// (planning's and the pantry's "name:" prefix).
const unnamedKeyPrefix = "name:"

// catalogID returns the catalog ingredient ID a line key names, or "". A
// per-recipe key names its ingredient's.
func catalogID(key string) string {
	key = baseIngredientKey(key)
	if strings.HasPrefix(key, unnamedKeyPrefix) {
		return ""
	}
	return key
}

// normalizeIngredientKey validates a grocery line key: a catalog ingredient
// ID, or "name:" and a normalized ingredient name.
func normalizeIngredientKey(key string) (string, error) {
	key = strings.TrimSpace(key)
	if base, recipeID, ok := strings.Cut(key, recipeKeySep); ok {
		// A product chosen for one recipe: the ingredient's key, then the
		// recipe's ID.
		base, err := normalizeIngredientKey(base)
		if err != nil || strings.Contains(base, recipeKeySep) {
			return "", invalid("ingredientKey must be a grocery line key, optionally followed by @ and a recipe ID")
		}
		id, err := mongodb.ParseID(strings.ToLower(recipeID))
		if err != nil {
			return "", invalid("ingredientKey must be a grocery line key, optionally followed by @ and a recipe ID")
		}
		return RecipeProductKey(base, id.Hex()), nil
	}
	const msg = "ingredientKey must be a catalog ingredient ID or name: followed by a normalized ingredient name, as on the grocery list"
	if key == "" || len(key) > maxIngredientKeyLength {
		return "", invalid(msg)
	}
	if name, ok := strings.CutPrefix(key, unnamedKeyPrefix); ok {
		if name == "" || ingredients.NormalizeName(name) != name {
			return "", invalid(msg)
		}
		return key, nil
	}
	key = strings.ToLower(key)
	if _, err := mongodb.ParseID(key); err != nil {
		return "", invalid(msg)
	}
	return key, nil
}

// amountFromSize parses a stored package size.
func amountFromSize(s *PackageSize) *ingredients.Amount {
	if s == nil {
		return nil
	}
	q, err1 := ingredients.ParseQuantity(s.Quantity)
	u, err2 := ingredients.LookupUnit(s.Unit)
	if err1 != nil || err2 != nil || q.IsZero() {
		return nil
	}
	return &ingredients.Amount{Quantity: q, Unit: u}
}

// needsOf parses a line's stored amounts, skipping unusable ones.
func needsOf(amounts []Amount) []ingredients.Amount {
	out := make([]ingredients.Amount, 0, len(amounts))
	for _, a := range amounts {
		q, err1 := ingredients.ParseQuantity(a.Quantity)
		u, err2 := ingredients.LookupUnit(a.Unit)
		if err1 == nil && err2 == nil && !q.IsZero() {
			out = append(out, ingredients.Amount{Quantity: q, Unit: u})
		}
	}
	return out
}

// PackageCount recomputes a line's package count from its stored amounts,
// package size, and coverage rule.
func (l HandoffLine) PackageCount() providers.PackageCount {
	if l.Added {
		return providers.PackageCount{Packages: addedPackages(l.Amounts)}
	}
	return providers.CountPackagesFor(needsOf(l.Amounts), amountFromSize(l.PackageSize), l.Coverage, providers.Item{Name: l.Name, Category: l.Category})
}

// addedPackages is an added item's count: whole packages, at least one.
func addedPackages(amounts []Amount) int {
	n := 0
	for _, a := range needsOf(amounts) {
		if a.Unit.Code == "count" {
			n += int(math.Ceil(a.Quantity.Float64()))
		}
	}
	return min(max(n, 1), providers.MaxPackages)
}

func validateMatchInput(in MatchInput) (MatchInput, error) {
	out := MatchInput{Checks: in.Checks}
	if len(in.Lines) > MaxSelectionKeys || len(in.CheckedOffKeys) > MaxSelectionKeys || len(in.ExcludeKeys) > MaxSelectionKeys {
		return MatchInput{}, invalid("each key list holds at most %d keys", MaxSelectionKeys)
	}
	if in.Lines != nil {
		out.Lines = make([]LineSelection, 0, len(in.Lines))
		seen := map[string]bool{}
		for _, sel := range in.Lines {
			key, err := normalizeIngredientKey(sel.IngredientKey)
			if err != nil {
				return MatchInput{}, err
			}
			if seen[key] {
				return MatchInput{}, invalid("lines lists %s more than once", key)
			}
			if sel.Packages < 0 || sel.Packages > providers.MaxPackages {
				return MatchInput{}, invalid("packages must be between 1 and %d", providers.MaxPackages)
			}
			seen[key] = true
			out.Lines = append(out.Lines, LineSelection{IngredientKey: key, Packages: sel.Packages})
		}
	}
	for _, list := range []struct {
		in  []string
		out *[]string
	}{{in.CheckedOffKeys, &out.CheckedOffKeys}, {in.ExcludeKeys, &out.ExcludeKeys}} {
		for _, k := range list.in {
			key, err := normalizeIngredientKey(k)
			if err != nil {
				return MatchInput{}, err
			}
			*list.out = append(*list.out, key)
		}
	}
	return out, nil
}

func keySet(keys []string) map[string]bool {
	out := make(map[string]bool, len(keys))
	for _, k := range keys {
		out[k] = true
	}
	return out
}

// buildProposal matches the week's grocery list g to saved products. in
// must be validated. Lines keep the list's aisle order and are numbered l1,
// l2, …; the links come from p.
//
// A line whose product check blocks it (lineCheck) never becomes a line, so
// it can never be in a link, whatever the request selected: a gone product,
// one left out, or one the phone couldn't check without Send Anyway. in.checks
// must be validated.
func buildProposal(p providers.GroceryProvider, settings Settings, g planning.GroceryList, prefs []Preference, in MatchInput) (Proposal, error) {
	out := Proposal{
		HouseholdID: settings.HouseholdID, Week: g.Week.String(), Provider: p.Key(), AffiliateTracked: p.AffiliateTracked(),
		Lines: []HandoffLine{}, Excluded: []Excluded{}, Links: []CartLink{}, Meals: g.Meals,
	}
	if store, ok := settings.Store(p.Key()); ok {
		out.StoreID = store.StoreID
	}
	byKey := make(map[string]Preference, len(prefs))
	for _, pref := range prefs {
		byKey[pref.IngredientKey] = pref
	}
	sameItemProducts(byKey, g)
	g, productRecipes := withRecipeProducts(g, byKey)
	var selected map[string]LineSelection
	if in.Lines != nil {
		selected = make(map[string]LineSelection, len(in.Lines))
		for _, sel := range in.Lines {
			selected[sel.IngredientKey] = sel
		}
	}
	listPage := p.HandoffKind() == providers.HandoffListPage
	checkedOff, excluded := keySet(in.CheckedOffKeys), keySet(in.ExcludeKeys)
	onList := map[string]bool{}
	// Ingredients with a meal's own line, so the usual line says it's the usual product.
	hasOwn := map[string]bool{}
	for _, category := range g.Categories {
		for _, item := range category.Items {
			if base := baseIngredientKey(item.IngredientKey); base != item.IngredientKey {
				hasOwn[base] = true
			}
		}
	}

	for _, category := range g.Categories {
		for _, item := range category.Items {
			onList[item.IngredientKey] = true
			// A recipe's own part of an ingredient (recipeproducts.go) is
			// checked off, left out, or ordered with the ingredient.
			base := baseIngredientKey(item.IngredientKey)
			src := lineSource(category.Category, item)
			src.ProductRecipes = productRecipes[item.IngredientKey]
			src.OthersHaveOwn = base == item.IngredientKey && hasOwn[base]
			sel, isSelected := selected[item.IngredientKey]
			pref, hasPref := byKey[item.IngredientKey]
			reason := ExclusionReason("")
			switch {
			case checkedOff[item.IngredientKey] || checkedOff[base]:
				reason = ExcludedCheckedOff
			case excluded[item.IngredientKey] || excluded[base]:
				reason = ExcludedByMember
			case item.Specialty != nil && item.Specialty.HouseMade:
				reason = ExcludedHouseMade
			case selected != nil && !isSelected:
				reason = ExcludedNotSelected
			case selected == nil && (in.ordered[item.IngredientKey] || in.ordered[base]):
				reason = ExcludedOrdered
			case selected == nil && item.Status == grocery.StatusInPantry:
				reason = ExcludedInPantry
			case selected == nil && item.Status == grocery.StatusFromFreezer:
				reason = ExcludedInFreezer
			case selected == nil && item.Status == grocery.StatusPantryHint:
				reason = ExcludedPantryHint
			case !hasPref && !listPage:
				// A list page matches by name: no saved product needed.
				reason = ExcludedNoProduct
			}
			var check *LineCheck
			if hasPref {
				check = lineCheck(pref, in.checks)
			}
			switch {
			case check == nil:
			case reason == ExcludedByMember && (check.Status == ProductGone || check.Status == ProductUnknown):
				check.Decision = DecisionLeaveOut
				reason = check.checkExclusion()
			case reason == "" && check.blocks():
				reason = check.checkExclusion()
			case reason == ExcludedNotSelected && item.Status == grocery.StatusToBuy &&
				(check.Status == ProductGone || check.Status == ProductUnknown):
				// The app selects the lines it shows as ready, and a line
				// waiting on a decision isn't one. Left unselected it would
				// quietly drop out of the order, so the check decides it
				// instead: a decision is still needed, or it was left out, or
				// the member chose Send Anyway and it goes in at its count.
				reason = ""
				if check.blocks() {
					reason = check.checkExclusion()
				}
			}
			if reason != "" {
				e := Excluded{LineSource: src, Reason: reason}
				if reason.ForProductCheck() {
					e.ProductID, e.ProductName, e.Check = pref.ProductID, pref.DisplayName, check
				}
				out.Excluded = append(out.Excluded, e)
				continue
			}
			line := HandoffLine{
				ID: "l" + strconv.Itoa(len(out.Lines)+1), LineSource: src,
				ProductID: pref.ProductID, ProductName: pref.DisplayName, PackageSize: pref.PackageSize, Status: LinePending,
				ChangeRequested: pref.WantsChange(), ChangeNote: pref.ChangeNote(),
				// Resolved here, and stored on the line, so a handoff read
				// back later recomputes the count it was created with even
				// if the household changes the rule afterwards.
				Coverage: coverageFor(pref.Coverage, src.Category),
				Check:    check,
			}
			count := line.PackageCount()
			line.ComputedPackages, line.Packages = count.Packages, count.Packages
			line.Reason, line.CoversWeek = count.Reason, count.CoversWeek
			if listPage {
				// The page asks for the amounts themselves and the store
				// picks the package, so there is no count to check.
				line.ComputedPackages, line.Packages, line.Reason, line.CoversWeek = 1, 1, "", false
			}
			if sel.Packages > 0 {
				line.Packages = sel.Packages
			}
			out.Lines = append(out.Lines, line)
		}
	}
	// What the household left out is reported, never sent: the Shop tab
	// shows it struck through under the meal it was left out of, so it can
	// be put back from there.
	for _, item := range g.SkippedItems {
		src := lineSource(item.Category, item)
		src.SkipScope, src.SkipHave = item.SkipScope, item.SkipHave
		out.Excluded = append(out.Excluded, Excluded{LineSource: src, Reason: ExcludedSkipped})
	}
	for _, sel := range in.Lines {
		if !onList[sel.IngredientKey] {
			out.Excluded = append(out.Excluded, Excluded{LineSource: LineSource{IngredientKey: sel.IngredientKey}, Reason: ExcludedNotOnList})
		}
	}

	items := make([]providers.CartItem, 0, len(out.Lines))
	for _, l := range out.Lines {
		items = append(items, providers.CartItem{ProductID: l.ProductID, Quantity: l.Packages, LineIDs: []string{l.ID}})
	}
	var err error
	if out.Links, err = cartLinks(p, items, out.StoreID); err != nil {
		return Proposal{}, err
	}
	return out, nil
}

// cartLinks builds the provider's links for items; no items is no links.
func cartLinks(p providers.GroceryProvider, items []providers.CartItem, storeID string) ([]CartLink, error) {
	out := []CartLink{}
	if len(items) == 0 {
		return out, nil
	}
	links, err := p.BuildCartLinks(items, providers.StoreRef{StoreID: storeID})
	if err != nil {
		return nil, err
	}
	for _, link := range links {
		cl := CartLink{URL: link.URL, ItemCount: len(link.Items), Items: link.Items}
		for _, it := range link.Items {
			cl.LineIDs = append(cl.LineIDs, it.LineIDs...)
		}
		out = append(out, cl)
	}
	return out, nil
}

// sameItemProducts lets an item the household linked other names to use a
// product saved under one of those names, when it has none of its own: the
// jar picked for "Chipotle Powder" is the one for "Chipotle Chili Powder"
// (decision 661). A product saved for the item itself always wins.
func sameItemProducts(byKey map[string]Preference, g planning.GroceryList) {
	use := func(item grocery.Item) {
		if _, ok := byKey[item.IngredientKey]; ok {
			return
		}
		for _, also := range item.AlsoCalled {
			if pref, ok := byKey[also.Key]; ok {
				byKey[item.IngredientKey] = pref
				return
			}
		}
	}
	for _, category := range g.Categories {
		for _, item := range category.Items {
			use(item)
		}
	}
	for _, item := range g.SkippedItems {
		use(item)
	}
}

func lineSource(category string, item grocery.Item) LineSource {
	src := LineSource{
		IngredientKey: item.IngredientKey, Name: item.Name, Category: category, Unquantified: item.Unquantified,
		GroceryStatus: item.Status, Amounts: make([]Amount, 0, len(item.Amounts)),
	}
	for _, a := range item.Amounts {
		src.Amounts = append(src.Amounts, Amount{Quantity: a.Quantity.String(), Unit: a.Unit.Code})
	}
	for _, s := range item.Sources {
		src.Recipes = append(src.Recipes, RecipeRef{ID: s.RecipeID, Name: s.RecipeName})
	}
	src.Shares = item.Shares
	src.AlsoCalled = item.AlsoCalled
	src.Unsure = item.Unsure
	if item.Expired != nil {
		src.ExpiredNote = planning.ExpiredText(*item.Expired)
	}
	src.Added = len(item.Sources) == 0 && slices.ContainsFunc(item.Extras, func(e grocery.Extra) bool { return e.Origin == grocery.OriginAdded })
	if item.OnHand != nil && item.Needed != nil {
		src.OnHand = &Amount{Quantity: item.OnHand.Quantity.String(), Unit: item.OnHand.Unit.Code}
		src.Needed = &Amount{Quantity: item.Needed.Quantity.String(), Unit: item.Needed.Unit.Code}
	}
	return src
}
