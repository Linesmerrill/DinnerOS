package recipes

import (
	"strings"
	"testing"
)

// Items 1 to 4 of the recipe proofread fix list (Dec 8 2026). Step text is
// the cards' own words, cut to the sentences each case is about.

// line is an ingredient with one amount per serving size: sizes[i] gets
// quantities[i].
func line(name, unit string, sizes []int, quantities ...string) RecipeIngredient {
	ing := RecipeIngredient{IngredientID: "ing-" + strings.ToLower(strings.ReplaceAll(name, " ", "-")), Name: name}
	for i, n := range sizes {
		ing.Amounts = append(ing.Amounts, Amount{Servings: n, Quantity: quantities[i], Unit: unit})
	}
	return ing
}

func stepAt(t *testing.T, r Recipe, servings, step int) string {
	t.Helper()
	steps := ProofAt(r, servings).Steps
	if step > len(steps) {
		t.Fatalf("%d servings: only %d steps", servings, len(steps))
	}
	return steps[step-1]
}

// Orange Chicken, step 4: the oil is measured as "a ⅓-inch layer", so "Once
// oil is hot" is the oil already in the pan, with no amount.
func TestOnceOilIsHotTakesNoAmount(t *testing.T) {
	sizes := []int{2, 3, 4, 6}
	r := Recipe{ID: "orange-chicken", Name: "Orange Chicken", Servings: sizes,
		Ingredients: []RecipeIngredient{
			line("Chicken Cutlets", "oz", sizes, "10", "15", "20", "30"),
			line("Tempura Batter Mix", "g", sizes, "82", "123", "", ""),
			line("Cooking Oil", "tbsp", sizes, "2", "3", "4", "6"),
		},
		Steps: []Step{
			{Index: 1, Text: "Stir chicken into batter until fully coated."},
			{Index: 2, Text: "Heat a 1⁄3-inch layer of oil in a large,  heavy-bottomed pan over medium-high heat. " +
				"Once oil is hot enough that a drop of batter sizzles when added to the pan, carefully add coated chicken in a single layer."},
		},
	}
	for _, n := range sizes {
		got := stepAt(t, r, n, 2)
		if !strings.Contains(got, "Heat a ⅓-inch layer of oil in a large, heavy-bottomed pan over medium-high heat. Once oil is hot enough") {
			t.Errorf("%d servings: %q", n, got)
		}
	}
}

// Cheddar-Stuffed Meatloaves, step 6: the same, with the pan named first.
func TestOnceOilIsHotAfterALayerOfOil(t *testing.T) {
	sizes := []int{2, 4}
	r := Recipe{ID: "meatloaves", Name: "Cheddar-Stuffed Meatloaves", Servings: sizes,
		Ingredients: []RecipeIngredient{
			line("Ground Beef", "oz", sizes, "10", "20"),
			line("Cooking Oil", "tbsp", sizes, "2", "4"),
		},
		Steps: []Step{
			{Index: 1, Text: "Form beef into two loaves."},
			{Index: 2, Text: "In a large, heavy pan, heat a ⅓-inch layer of oil over medium heat. " +
				"Once oil is hot enough that a breadcrumb sizzles when added, add meatloaves."},
		},
	}
	for _, n := range sizes {
		if got, want := stepAt(t, r, n, 2), "In a large, heavy pan, heat a ⅓-inch layer of oil over medium heat. Once oil is hot enough"; !strings.HasPrefix(got, want) {
			t.Errorf("%d servings: got %q, want it to start %q", n, got, want)
		}
	}
}

// A mention that adds the oil still gets its amount, and a clause about
// something already cooking ("until butter melts", "when the water boils")
// doesn't.
func TestAddingOilKeepsItsAmountButWaitingDoesNot(t *testing.T) {
	sizes := []int{2, 4}
	r := Recipe{ID: "oil", Name: "Oil", Servings: sizes,
		Ingredients: []RecipeIngredient{
			line("Cooking Oil", "tbsp", sizes, "2", "4"),
			line("Butter", "tbsp", sizes, "1", "2"),
			line("Onion", "count", sizes, "1", "2"),
		},
		Steps: []Step{
			{Index: 1, Text: "Heat a large pan over medium-high heat. Add oil and onion."},
			{Index: 2, Text: "When the butter melts, stir well."},
		},
	}
	if got := stepAt(t, r, 2, 1); got != "Heat a large pan over medium-high heat. Add 2 Tbsp oil and 1 onion." {
		t.Errorf("step 1: %q", got)
	}
	if got := stepAt(t, r, 2, 2); got != "When the butter melts, stir well." {
		t.Errorf("step 2: %q", got)
	}
	if !waitsOn("once") || !waitsOn("cook until the") || !waitsOn("as soon as your") || waitsOn("add") || waitsOn("ounce") {
		t.Error("waitsOn reads the wrong words")
	}
}

// Salsa Verde Enchiladas, step 4: "(⅓ cup for 4 servings; you may have some
// left over)" is the 4-serving amount, in another measure than the card's "3
// TBSP".
func TestServingsNoteInAnotherMeasure(t *testing.T) {
	sizes := []int{2, 4}
	r := Recipe{ID: "enchiladas", Name: "Salsa Verde Enchiladas", Servings: sizes,
		Ingredients: []RecipeIngredient{
			line("Black Beans", "oz", sizes, "67/5", "134/5"),
			line("Butter", "tbsp", sizes, "1", "2"),
		},
		Steps: []Step{
			{Index: 1, Text: "Drain beans over a small bowl, reserving liquid."},
			{Index: 2, Text: "Add remaining beans and cook, stirring, until slightly softened, 2-3 minutes. " +
				"Add 3 TBSP reserved bean liquid (⅓ cup for 4 servings; you may have some left over). " +
				"Simmer until warmed through, 1-2 minutes."},
		},
	}
	cases := map[int]string{
		2: "Add 3 Tbsp reserved bean liquid (you may have some left over). Simmer",
		4: "Add ⅓ cup reserved bean liquid (you may have some left over). Simmer",
	}
	for n, want := range cases {
		if got := stepAt(t, r, n, 2); !strings.Contains(got, want) {
			t.Errorf("%d servings: got %q, want it to contain %q", n, got, want)
		}
	}
}

// A note only swaps a measure for a measure: a count or a container stays.
func TestMeasureSwapNeedsTwoMeasures(t *testing.T) {
	seg := func(text string) []Segment {
		return []Segment{{Kind: SegmentText, Text: text}, {Kind: SegmentIngredient, Text: "bean"}}
	}
	s := seg("Add 3 TBSP reserved ")
	if !swapMeasureBeforeName(s, 0, "⅓", "cup") || s[0].Text != "Add ⅓ cup reserved " {
		t.Errorf("got %q", s[0].Text)
	}
	s = seg("Add 2 cans ")
	if swapMeasureBeforeName(s, 0, "4", "cans") {
		t.Errorf("a container swapped: %q", s[0].Text)
	}
	s = seg("Add 3 TBSP and then stir in the reserved ")
	if swapMeasureBeforeName(s, 0, "⅓", "cup") {
		t.Errorf("an amount too far from the name swapped: %q", s[0].Text)
	}
}

// Item 4: a bare count of these reads with the word a cook would say, on
// the ingredient list and in the steps.
func TestCountWordsForBareCounts(t *testing.T) {
	count := func(q string) Amount { return Amount{Servings: 2, Quantity: q, Unit: "count", SourceUnit: "unit"} }
	cases := []struct{ name, want string }{
		{"Broccoli", "2 heads"},
		{"Baby Lettuce", "2 heads"},
		{"Baby Iceberg Lettuce", "2 heads"},
		{"Baby Broccoli", "2 bunches"},
		{"Ciabatta Bread", "2 rolls"},
		{"Ciabatta", "2 rolls"},
		{"Chicken Demi-Glace", "2 packets"},
		{"Sesame Ginger Crunch", "2 packets"},
		{"Kimchi", "2 packets"},
		{"Pita Bread", "2 pieces"},
		{"Naan Bread", "2 pieces"},
		{"Honey Butter Corn Bread", "2 pieces"},
		{"Tofu", "2 packages"},
		{"Sesame Ginger Chicken Gyoza", "2 packages"},
		{"Apple Crisp", "2 trays"},
		// Already a plural name, and other produce: the bare count stays.
		{"Jalapeños", "2"},
		{"Butter Lettuce", "2"},
		{"Broccoli Florets", "2"},
	}
	for _, c := range cases {
		if got := NewIngredientAmountResponse(count("2"), c.name).Text; got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}

	sizes := []int{2, 4}
	r := Recipe{ID: "counts", Name: "Counts", Servings: sizes,
		Ingredients: []RecipeIngredient{
			line("Baby Broccoli", "count", sizes, "1", "2"),
			line("Ciabatta", "count", sizes, "2", "4"),
		},
		Steps: []Step{{Index: 1, Text: "Trim thick ends from baby broccoli. Halve ciabattas and toast."}},
	}
	if got, want := stepAt(t, r, 4, 1), "Trim thick ends from 2 bunches baby broccoli. Halve 4 ciabattas and toast."; got != want {
		t.Errorf("steps: got %q, want %q", got, want)
	}
	if got := ProofAt(r, 2).Ingredients; len(got) != 2 || got[0] != "1 bunch Baby Broccoli" || got[1] != "2 rolls Ciabatta" {
		t.Errorf("list: %q", got)
	}
}
