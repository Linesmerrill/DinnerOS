package recipes

import (
	"strings"
	"testing"
)

// Hark's Dec 7 2026 review (patterns 6 and 14): a card's notes for its
// bigger box are applied at that size and gone at the card's own, with the
// real card text.
func TestServingNotesReadForTheSizeCooked(t *testing.T) {
	lines := []RecipeIngredient{
		instructionLine("", "Ground Beef", "10", "oz"),
		instructionLine("", "Butter", "2", "tbsp"),
		instructionLine("", "Parmesan Cheese", "1/4", "cup"),
		instructionLine("", "Garlic Powder", "1", "tsp"),
		instructionLine("", "Soy Sauce", "1", "tbsp"),
		instructionLine("", "Sugar", "1", "tsp"),
		instructionLine("", "Lime", "1", "count"),
		instructionLine("", "Fry Seasoning", "1", "tsp"),
		instructionLine("", "Thyme", "1", "count"),
	}
	cases := []struct {
		step     string
		at2, at4 string
	}{
		{"Form into two patties (four patties for 4 servings).",
			"Form into two patties.", "Form into four patties."},
		{"Heat a drizzle of oil in a medium pot (large pot for 4 servings) over medium-high heat.",
			"Heat a drizzle of oil in a medium pot over medium-high heat.", "Heat a drizzle of oil in a large pot over medium-high heat."},
		{"Adjust rack to top position (top and middle positions for 4 servings) and preheat oven to 425 degrees.",
			"Adjust rack to top position and preheat oven to 425 degrees.", "Adjust rack to top and middle positions and preheat oven to 425 degrees."},
		{"Toss with a drizzle of oil, salt, and pepper. (For 4 servings, spread out across entire sheet.) Roast on top rack.",
			"Toss with a drizzle of oil, salt, and pepper. Roast on top rack.", "Toss with a drizzle of oil, salt, and pepper. Spread out across entire sheet. Roast on top rack."},
		{"Roast on middle rack. For 4, bake on top and middle racks; flip tortillas halfway through.",
			"Roast on middle rack.", "Roast on middle rack. Bake on top and middle racks; flip tortillas halfway through."},
		{"Zest and quarter lime (for 4 servings, zest 2 limes and quarter both). Finely chop cilantro.",
			"Zest and quarter 1 lime. Finely chop cilantro.", "Zest 2 limes and quarter both. Finely chop cilantro."},
		{"In a small bowl, combine 1 tsp water, 1 tsp soy sauce, and pepper (2 tsp water and 2 tsp soy sauce for 4 servings).",
			"In a small bowl, combine 1 tsp water, 1 tsp soy sauce, and pepper.", "In a small bowl, combine 2 tsp water, 2 tsp soy sauce, and pepper."},
		{"Season with salt, pepper, and 1 tsp Fry Seasoning (2 tsp for 4 servings— we sent more).",
			"Season with salt, pepper, and 1 tsp Fry Seasoning.", "Season with salt, pepper, and 2 tsp Fry Seasoning."},
		{"Stir in 1 TBSP Parmesan (2 TBSP for 4;  you’ll use the rest in the next step), ¼ tsp garlic powder (remaining garlic powder for 4), and a pinch of salt.",
			"Stir in 1 Tbsp Parmesan (you’ll use the rest in the next step), ¼ tsp garlic powder, and a pinch of salt.",
			"Stir in 2 Tbsp Parmesan (you’ll use the rest in the next step), remaining garlic powder, and a pinch of salt."},
		{"Form mixture into 10-12 (20-24 for 4)1½-inch meatballs.",
			"Form mixture into 10-12 1½-inch meatballs.", "Form mixture into 20-24 1½-inch meatballs."},
		{"Form mixture into 8-10 1-inch meatballs (16-20 meatballs for 4 servings).",
			"Form mixture into 8-10 1-inch meatballs.", "Form mixture into 16-20 1-inch meatballs."},
		{"Strip 1 tsp thyme leaves (2 tsp for 4 servings) from stems.",
			"Strip 1 tsp thyme leaves from stems.", "Strip 2 tsp thyme leaves from stems."},
		{"Stir in ¾ cup water (11⁄2 cups for 4) and a pinch of salt.",
			"Stir in ¾ cup water and a pinch of salt.", "Stir in 1 ½ cups water and a pinch of salt."},
		{"Mash in 1 Tbsp butter. (TIP: If too thick, stir in 1 Tbsp hot water before serving; 2 Tbsp for 4 servings.)",
			"Mash in 1 Tbsp butter. (TIP: If too thick, stir in 1 Tbsp hot water before serving.)",
			"Mash in 2 Tbsp butter. (TIP: If too thick, stir in 2 Tbsp hot water before serving.)"},
		{"Turn off heat. • 4 SERVINGS: Use 2 TBSP butter, ¾ cup water, and 1 tsp sugar.",
			"Turn off heat.", "Turn off heat. Use 2 Tbsp butter, ¾ cup water, and 1 tsp sugar."},
		{"Add sugar and as much sriracha as you like (we used half the packet; whole packet for 4).",
			"Add 1 tsp sugar and as much sriracha as you like (we used half the packet).",
			"Add 2 tsp sugar and as much sriracha as you like (we used whole packet)."},
	}
	for _, c := range cases {
		for n, want := range map[int]string{2: c.at2, 4: c.at4} {
			got := joined(Annotate(instructionRecipe(lines, c.step), n, nil, true).Steps[0])
			if got != want {
				t.Errorf("%d servings: %q\n got %q\nwant %q", n, c.step, got, want)
			}
			if strings.Contains(got, " for 4") || strings.Contains(got, "SERVINGS") {
				t.Errorf("%d servings: note left in %q", n, got)
			}
		}
	}
}

// A "(Use … for 4 servings.)" note puts its amount on the line it measures.
func TestUseNoteJoinsTheWeUsedNote(t *testing.T) {
	salt := RecipeIngredient{IngredientID: "ing-salt", Name: "Salt", Amounts: []Amount{
		{Servings: 2, Quantity: "2", Unit: "tsp"}, {Servings: 4, Quantity: "4", Unit: "tsp"},
	}}
	r := instructionRecipe([]RecipeIngredient{instructionLine("", "Ground Beef", "10", "oz"), salt},
		"Add beef, salt (we used ¾ tsp), and pepper. (Use 1½ tsp salt for 4 servings.) Gently combine.")
	for n, want := range map[int]string{
		2: "Add 10 oz beef, ¾ tsp salt, and pepper. Gently combine.",
		4: "Add 20 oz beef, 1 ½ tsp salt, and pepper. Gently combine.",
	} {
		if got := joined(Annotate(r, n, nil, true).Steps[0]); got != want {
			t.Errorf("%d servings: got %q, want %q", n, got, want)
		}
	}
}

// "(use all the … for 4 servings)": at 4, "half the" reads "all the", the
// water takes the note's amount, and the note goes.
func TestUseAllNoteGoesOnceApplied(t *testing.T) {
	r := instructionRecipe([]RecipeIngredient{
		{IngredientID: "c", Name: "Cannellini Beans", Amounts: []Amount{{Servings: 2, Quantity: "1", Unit: "count"}, {Servings: 4, Quantity: "1", Unit: "count"}}},
		{IngredientID: "k", Name: "Kidney Beans", Amounts: []Amount{{Servings: 2, Quantity: "1", Unit: "count"}, {Servings: 4, Quantity: "1", Unit: "count"}}},
	}, "Stir in half the cannellini beans, half the kidney beans, 2 cups water, and a big pinch of salt and pepper (use all the cannellini and kidney beans and 4 cups water for 4 servings).\nIncrease heat.")
	for n, want := range map[int]string{
		2: "Stir in half the cannellini beans, half the kidney beans, 2 cups water, and a big pinch of salt and pepper.\nIncrease heat.",
		4: "Stir in all the cannellini beans, all the kidney beans, 4 cups water, and a big pinch of salt and pepper.\nIncrease heat.",
	} {
		if got := joined(Annotate(r, n, nil, true).Steps[0]); got != want {
			t.Errorf("%d servings: got %q, want %q", n, got, want)
		}
	}
}

// A "we used" note a mention doesn't read keeps the card's words for the
// size cooked: "(we used ⅛ tsp; ¼ tsp for 4)".
func TestWeUsedNoteKeepsTheSizeCooked(t *testing.T) {
	r := instructionRecipe([]RecipeIngredient{instructionLine("", "Chili Flakes", "1", "tsp")},
		"Stir in chili flakes to taste (we used ⅛ tsp; ¼ tsp for 4). Taste.")
	for n, want := range map[int]string{2: "(we used ⅛ tsp)", 4: "(we used ¼ tsp)"} {
		got := joined(Annotate(r, n, nil, true).Steps[0])
		if !strings.Contains(got, want) || strings.Contains(got, "for 4") {
			t.Errorf("%d servings: got %q, want it to contain %q", n, got, want)
		}
	}
}
