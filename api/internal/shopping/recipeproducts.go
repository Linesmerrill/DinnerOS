package shopping

import (
	"slices"
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
)

// This file holds products chosen for one recipe ("Just for Tacos"): a
// household buys one product for an ingredient (its usual), and may pick a
// different one for a single recipe, such as a mild salsa for tacos and a
// hot one for everything else. It has no I/O.
//
// A per-recipe product is a saved product like any other, under a key made
// of the ingredient's key and the recipe's ID (RecipeProductKey). When that
// recipe is planned, the week's grocery item for the ingredient is split in
// two before matching: the recipe's share becomes its own line, under the
// per-recipe key, sized and bought as its own product; the rest stays the
// ingredient's line with the usual product. So each product is bought for
// exactly the amount its meals need, and the cart, checks, package counts,
// and what was already sent all keep working line by line.

// recipeKeySep joins an ingredient key and a recipe ID. Neither a catalog ID
// (hex) nor a normalized name ([a-z0-9' ]) can contain it.
const recipeKeySep = "@"

// RecipeProductKey is the saved-product key for ingredientKey's product in
// one recipe only.
func RecipeProductKey(ingredientKey, recipeID string) string {
	return ingredientKey + recipeKeySep + recipeID
}

// splitRecipeKey returns the ingredient key and the recipe ID of a
// per-recipe key, or key and "" for a plain one.
func splitRecipeKey(key string) (base, recipeID string) {
	base, recipeID, _ = strings.Cut(key, recipeKeySep)
	return base, recipeID
}

// baseIngredientKey is the ingredient a key is for, per-recipe or not.
func baseIngredientKey(key string) string {
	base, _ := splitRecipeKey(key)
	return base
}

// ownShare reports whether a share is one recipe's own part of an item, which
// can have its own product. A batch made for several meals together and a
// pairing added for a meal can't.
func ownShare(s grocery.Share) bool {
	return !s.Combined && !s.Extra && s.RecipeID != ""
}

// productRecipes lists the meals that can each have their own product for
// item, once each, in plan order.
func productRecipes(item grocery.Item, meals []planning.GroceryMeal) []RecipeRef {
	var out []RecipeRef
	for _, s := range item.Shares {
		if ownShare(s) && !slices.ContainsFunc(out, func(r RecipeRef) bool { return r.ID == s.RecipeID }) {
			out = append(out, RecipeRef{ID: s.RecipeID, Name: s.RecipeName})
		}
	}
	order := func(id string) int {
		if i := slices.IndexFunc(meals, func(m planning.GroceryMeal) bool { return m.RecipeID == id }); i >= 0 {
			return i
		}
		return len(meals)
	}
	slices.SortStableFunc(out, func(a, b RecipeRef) int { return order(a.ID) - order(b.ID) })
	return out
}

// withRecipeProducts splits each grocery item a planned recipe has its own
// product for, and returns the list to match with the meals each line's
// product can be changed for, by line key. byKey holds the household's saved
// products by key, per-recipe ones included. g is not changed.
//
// Each line offers only the meals it is bought for (Hark's build 123 review):
// a meal's own line offers that meal alone, and the usual line the meals
// still on it, so the Chicken Tacos line never offers "Just for Burrito
// Bowls" while Burrito Bowls has a line of its own.
//
// A recipe's own product that is the usual one changes nothing, so it
// doesn't split the item.
func withRecipeProducts(g planning.GroceryList, byKey map[string]Preference) (planning.GroceryList, map[string][]RecipeRef) {
	recipes := map[string][]RecipeRef{}
	out := g
	out.Categories = make([]planning.GroceryCategory, 0, len(g.Categories))
	for _, category := range g.Categories {
		items := make([]grocery.Item, 0, len(category.Items))
		for _, item := range category.Items {
			choices := productRecipes(item, g.Meals)
			rest := item
			var parts []grocery.Item
			var own, still []RecipeRef
			for _, r := range choices {
				pref, ok := byKey[RecipeProductKey(item.IngredientKey, r.ID)]
				if ok {
					if usual, has := byKey[item.IngredientKey]; has && usual.ProductID == pref.ProductID {
						ok = false
					}
				}
				var part grocery.Item
				if ok {
					part, rest, ok = splitShare(rest, r.ID)
				}
				if ok {
					parts = append(parts, part)
					own = append(own, r)
				} else {
					still = append(still, r)
				}
			}
			if len(rest.Shares) > 0 || len(parts) == 0 {
				items = append(items, rest)
				recipes[rest.IngredientKey] = still
			}
			for i, part := range parts {
				items = append(items, part)
				recipes[part.IngredientKey] = own[i : i+1]
			}
		}
		if len(items) > 0 {
			out.Categories = append(out.Categories, planning.GroceryCategory{Category: category.Category, Items: items})
		}
	}
	return out, recipes
}

// splitShare takes recipe recipeID's own shares out of item: part is that
// recipe's line, under its per-recipe key, and rest is what the other meals
// still need. ok is false when the recipe has no own share of item.
//
// The part needs the recipe's whole amount. What the pantry already has is
// credited to the rest: it is the rest's amount less the part's.
func splitShare(item grocery.Item, recipeID string) (part, rest grocery.Item, ok bool) {
	var mine, others []grocery.Share
	for _, s := range item.Shares {
		if ownShare(s) && s.RecipeID == recipeID {
			mine = append(mine, s)
		} else {
			others = append(others, s)
		}
	}
	if len(mine) == 0 {
		return grocery.Item{}, item, false
	}
	part = item
	part.IngredientKey = RecipeProductKey(item.IngredientKey, recipeID)
	part.Shares = mine
	part.Sources = []grocery.Source{mine[0].Source}
	part.Extras, part.Via, part.OnHand, part.Needed = nil, nil, nil, nil
	lists := make([][]grocery.Amount, 0, len(mine))
	part.Unquantified = false
	for _, s := range mine {
		lists = append(lists, s.Amounts)
		part.Unquantified = part.Unquantified || s.Unquantified || len(s.Amounts) == 0
	}
	part.Amounts = grocery.SumAmounts(lists...)

	rest = item
	rest.Shares = others
	rest.Sources = slices.DeleteFunc(slices.Clone(item.Sources), func(src grocery.Source) bool {
		return src.RecipeID == recipeID && !slices.ContainsFunc(others, func(s grocery.Share) bool { return s.RecipeID == recipeID })
	})
	rest.Amounts = grocery.SubtractAmounts(item.Amounts, part.Amounts)
	// "You have 12 oz of the 20 oz needed" was for the whole week.
	rest.OnHand, rest.Needed = nil, nil
	return part, rest, true
}

// productNote is what a line bought for one recipe says under its product:
// "Just for Tacos". The usual line says "Usual Product" when another meal has
// its own, so the two rows tell themselves apart (Hark's build 123 review);
// not "Every Recipe", which read as if it covered the meal with its own.
// "" on any other line.
func productNote(l LineSource) string {
	r := l.ForRecipe()
	if r == nil && l.OthersHaveOwn {
		return "Usual Product"
	}
	if r == nil || r.Name == "" {
		return ""
	}
	return "Just for " + r.Name
}
