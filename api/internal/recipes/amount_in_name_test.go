package recipes

import "testing"

// Hark's proofread (Dec 7 2026), patterns 1 and 2: an amount never lands
// inside a name. It goes before the whole phrase, or not at all.
func TestAnAmountGoesBeforeTheWholeName(t *testing.T) {
	for _, tc := range []struct {
		name, quantity, unit, step, want string
	}{
		{"Chips", "1 1/2", "oz", "Serve with tortilla chips.", "Serve with 1 ½ oz tortilla chips."},
		{"Peas", "4", "oz", "Trim snap peas.", "Trim 4 oz snap peas."},
		{"Cheddar", "1/2", "cup", "Bake, then sprinkle with white cheddar.", "Bake, then sprinkle with ½ cup white cheddar."},
		{"Curry Paste", "2", "tbsp", "Stir in tomato paste, then add red curry paste.", "Stir in tomato paste, then add 2 Tbsp red curry paste."},
		{"Tomatoes", "4", "oz", "Halve grape tomatoes.", "Halve 4 oz grape tomatoes."},
		{"Chips", "3", "oz", "Fold in chocolate chips.", "Fold in 3 oz chocolate chips."},
		{"Breads", "2", "count", "Bake corn breads until warm.", "Bake 2 corn breads until warm."},
		{"Roast", "3", "lb", "Pat the chuck roast dry.", "Pat 3 lb chuck roast dry."},
		{"Soup", "1", "can", "Stir in condensed soup.", "Stir in 1 can condensed soup."},
		{"Kit", "1", "count", "Empty contents of salad kit into a bowl.", "Empty contents of 1 salad kit into a bowl."},
		{"Lemon Juice", "1/2", "tbsp", "Serve with extra freshly squeezed lemon juice.", "Serve with extra freshly squeezed lemon juice."},
	} {
		r := instructionRecipe([]RecipeIngredient{instructionLine("ing-1", tc.name, tc.quantity, tc.unit)}, tc.step)
		if got := joined(Annotate(r, 2, nil, true).Steps[0]); got != tc.want {
			t.Errorf("%q: got %q, want %q", tc.step, got, tc.want)
		}
	}
}

func TestNoAmountWhereTheWordsAlreadySayHowMuch(t *testing.T) {
	for _, tc := range []struct {
		name, quantity, unit, step string
	}{
		{"Oil", "2", "tsp", "Add a drizzle of olive oil."},
		{"Buns", "2", "count", "Form into patties slightly wider than a burger bun."},
		{"Spread", "2", "oz", "Top bread with garlic and onion spread."},
		{"Honey", "2", "tsp", "Open the sealed honey packets."},
		{"Rice", "1", "count", "Gently massage rice in package to separate."},
	} {
		r := instructionRecipe([]RecipeIngredient{instructionLine("ing-1", tc.name, tc.quantity, tc.unit)}, tc.step)
		if got := joined(Annotate(r, 2, nil, true).Steps[0]); got != tc.step {
			t.Errorf("got %q, want the step's own words %q", got, tc.step)
		}
	}
}

// Pattern 4: "Serve with remaining lime wedges" keeps its words; the count
// goes on the checklist row.
func TestRemainingWedgesKeepTheirWords(t *testing.T) {
	r := tacoRecipe(
		[]RecipeIngredient{tacoLine("ing-lime", "Lime", "1", "2", "count")},
		"Cut lime into wedges.",
		"Serve with remaining lime wedges on the side.")
	for _, servings := range []int{2, 4} {
		if got, want := joined(Annotate(r, servings, nil, true).Steps[1]), "Serve with remaining lime wedges on the side."; got != want {
			t.Errorf("%d servings: got %q, want %q", servings, got, want)
		}
	}
}

// Pattern 12: no amount where the words aren't an ingredient being added.
func TestNoAmountOnAVerbANumberedLineOrASideNote(t *testing.T) {
	for _, tc := range []struct {
		name, quantity, unit, step, want string
	}{
		{"Oil", "2", "tsp", "Cover a baking sheet with foil, then oil it.", "Cover a baking sheet with foil, then oil it."},
		{"Spring Rolls", "2", "oz", "OVEN 1. Preheat oven to 375 degrees. 2. Arrange spring rolls on a baking sheet.",
			"OVEN 1. Preheat oven to 375 degrees. 2. Arrange 2 oz spring rolls on a baking sheet."},
		{"Pork Tenderloin", "10", "oz", "Pat pork dry with paper towels (you'll add pork then).",
			"Pat 10 oz pork dry with paper towels (you'll add pork then)."},
	} {
		r := instructionRecipe([]RecipeIngredient{instructionLine("ing-1", tc.name, tc.quantity, tc.unit)}, tc.step)
		if got := joined(Annotate(r, 2, nil, true).Steps[0]); got != tc.want {
			t.Errorf("got %q, want %q", got, tc.want)
		}
	}
}
