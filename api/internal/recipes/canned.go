package recipes

import (
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// Starter cards count some canned food by the can with no unit: "1 Black
// Beans" is one can (Hark's Dec 8 2026 scan). Other starters write the same
// can in ounces, "13.4 oz Black Beans", which the app shows as "13 ½ oz".
// canOunces is that size per item, taken from the starters' own oz lines
// (production, Dec 8 2026): every oz line of these items is one can at 2
// servings and two at 4. Corn's oz lines are in other households' starter
// copies and the Shared Recipes entries; the rest are in the starter library
// itself.
var canOunces = map[string]ingredients.Quantity{
	"black beans":      ingredients.NewQuantity(67, 5), // 13.4 oz
	"cannellini beans": ingredients.NewQuantity(67, 5),
	"chickpeas":        ingredients.NewQuantity(67, 5),
	"corn":             ingredients.NewQuantity(67, 5),
	"crushed tomatoes": ingredients.NewQuantity(344, 25), // 13.76 oz
}

// cannedNoSize are canned items the starters count by the can that no
// starter writes in ounces, so there is no size to take: a person decides.
var cannedNoSize = map[string]bool{"kidney beans": true, "lentils": true}

// CanOunces is one can of the named item in ounces, as the starters write
// it, and whether the starters give one.
func CanOunces(name string) (ingredients.Quantity, bool) {
	q, ok := canOunces[strings.ToLower(strings.TrimSpace(name))]
	return q, ok
}

// CannedItems are the names with a can size, lower case.
func CannedItems() []string {
	out := make([]string, 0, len(canOunces))
	for k := range canOunces {
		out = append(out, k)
	}
	return out
}

// CannedWithoutSize reports a canned item no starter writes in ounces.
func CannedWithoutSize(name string) bool {
	return cannedNoSize[strings.ToLower(strings.TrimSpace(name))]
}

// CannedOrPackaged reports whether a line of this name, counted with no
// unit, counts cans or packs rather than pieces: the items above, and any
// name the recipe page shows in a can ("Diced Tomatoes", "Pinto Beans").
func CannedOrPackaged(name string) bool {
	if _, ok := CanOunces(name); ok || CannedWithoutSize(name) {
		return true
	}
	return listedPackageOf(name) == "can"
}

// BareCannedCount is the line's amount at servings when it's a canned item
// counted with no unit: "1 Black Beans" means one can and reads as a count of
// beans. The proofread checkers report it at BareCannedSeverity.
func BareCannedCount(line RecipeIngredient, servings int) (Amount, bool) {
	if !CannedOrPackaged(line.Name) {
		return Amount{}, false
	}
	for _, a := range line.Amounts {
		if a.Servings != servings || a.Unit != "count" {
			continue
		}
		if _, ok := a.ExactQuantity(); ok {
			return a, true
		}
	}
	return Amount{}, false
}

// BareCannedSeverity is how much a bare canned count matters.
const BareCannedSeverity = "medium"

// ShownAmount is an amount as the recipe page shows it, rounded the way a
// cook measures: 13.4 oz shows as "13 ½ oz" and 26.8 oz as "27 oz".
func ShownAmount(q ingredients.Quantity, unit string) string {
	return friendlyRound(Measure{Quantity: q, Unit: unit}).Text()
}
