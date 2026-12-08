package recipes

import (
	"strings"
	"testing"
)

// Hark's proofread (Dec 7 2026): an amount went in where the step's number
// isn't one ("for step 3 oz Mince cilantro", "Step 10" at 4 servings,
// "bottom 1 oz inch"), or where the step already says how much in words
// ("Spoon enough 7.06 oz salsa", "Thinly slice one 2 lemons", "one packet ½
// cup sour cream"), or inside a hyphenated word ("pancake-82 g batter").
func TestNumbersThatAreNotAmountsStayAsWritten(t *testing.T) {
	for _, tc := range []struct {
		name  string
		lines []RecipeIngredient
		step  string
		want2 string
		want4 string
	}{
		{
			name:  "step number before a sentence",
			lines: []RecipeIngredient{instructionLine("ing-garlic", "Garlic", "1", "clove"), instructionLine("ing-cilantro", "Cilantro", "1/4", "oz")},
			step:  "Peel and mince garlic; set aside 1⁄4 tsp for step 3. Mince cilantro.",
			want2: "Peel and mince 1 clove garlic; set aside ¼ tsp for step 3. Mince ¼ oz cilantro.",
			want4: "Peel and mince 2 cloves garlic; set aside ¼ tsp for step 3. Mince ½ oz cilantro.",
		},
		{
			name:  "step number is never scaled",
			lines: []RecipeIngredient{instructionLine("ing-corn", "Corn", "1", "count")},
			step:  "Keep covered until ready to mash in Step 5.\nDrain corn, then pat dry.",
			want2: "Keep covered until ready to mash in Step 5.\nDrain 1 corn, then pat dry.",
			want4: "Keep covered until ready to mash in Step 5.\nDrain 2 corns, then pat dry.",
		},
		{
			name:  "inch size",
			lines: []RecipeIngredient{instructionLine("ing-asparagus", "Asparagus", "6", "oz")},
			step:  "While potatoes cook, trim and discard bottom 1 inch from asparagus.",
			want2: "While potatoes cook, trim and discard bottom 1 inch from 6 oz asparagus.",
			want4: "While potatoes cook, trim and discard bottom 1 inch from 12 oz asparagus.",
		},
		{
			name:  "enough",
			lines: []RecipeIngredient{instructionLine("ing-salsa", "Green Salsa", "7.059999942779541", "oz")},
			step:  "Spoon enough salsa over to generously coat (you may have some left over). Bake until salsa is bubbly.",
			want2: "Spoon enough salsa over to generously coat (you may have some left over). Bake until salsa is bubbly.",
			want4: "Spoon enough salsa over to generously coat (you may have some left over). Bake until salsa is bubbly.",
		},
		{
			name:  "one",
			lines: []RecipeIngredient{instructionLine("ing-lemon", "Lemon", "2", "count")},
			step:  "Thinly slice one lemon.",
			want2: "Thinly slice one lemon.",
			want4: "Thinly slice one lemon.",
		},
		{
			name:  "one packet",
			lines: []RecipeIngredient{instructionLine("ing-sour", "Sour Cream", "8", "tbsp")},
			step:  "In a bowl, combine mustard, one packet sour cream, and vinegar.",
			want2: "In a bowl, combine mustard, one packet sour cream, and vinegar.",
			want4: "In a bowl, combine mustard, one packet sour cream, and vinegar.",
		},
		{
			name:  "hyphenated word",
			lines: []RecipeIngredient{instructionLine("ing-batter", "Tempura Batter Mix", "82", "g")},
			step:  "If too thick, add more water until it reaches a pancake-batter-like consistency.",
			want2: "If too thick, add more water until it reaches a pancake-batter-like consistency.",
			want4: "If too thick, add more water until it reaches a pancake-batter-like consistency.",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := instructionRecipe(tc.lines, tc.step)
			for _, c := range []struct {
				servings int
				want     string
			}{{2, tc.want2}, {4, tc.want4}} {
				if got := joined(Annotate(r, c.servings, nil, true).Steps[0]); got != c.want {
					t.Errorf("%d servings: got %q, want %q", c.servings, got, c.want)
				}
			}
		})
	}
}

// Converted metric packs read as friendly numbers, never "13.76 oz" or
// "0.14 thumb" (Hark's proofread, Dec 7 2026).
func TestConvertedAmountsReadAsFriendlyNumbers(t *testing.T) {
	for _, tc := range []struct {
		quantity, unit, want string
	}{
		{"13.76", "oz", "14 oz"},
		{"13.4", "oz", "13 ½ oz"},
		{"26.8", "oz", "27 oz"},
		{"27.52", "oz", "27 ½ oz"},
		{"7.059999942779541", "oz", "7 oz"},
		{"5.07", "oz", "5 oz"},
		{"3.53", "oz", "3 ½ oz"},
		{"6.7", "oz", "6 ¾ oz"},
		{"12.35", "oz", "12 ½ oz"},
		{"10.8", "g", "11 g"},
		{"21.6", "g", "22 g"},
		{"0.07", "thumb", "1 small piece"},
		{"0.14", "thumb", "1 small piece"},
		{"1", "thumb", "1 thumb"},
		// Kitchen amounts are untouched.
		{"6", "oz", "6 oz"},
		{"2.5", "oz", "2 ½ oz"},
		{"1/3", "cup", "⅓ cup"},
		{"82", "g", "82 g"},
		{"1.5", "count", "1 ½"},
	} {
		r := instructionRecipe([]RecipeIngredient{instructionLine("ing-x", "Crushed Tomatoes", tc.quantity, tc.unit)}, "Stir in crushed tomatoes.")
		got := ProofAt(r, 2)
		listWant := tc.want + " Crushed Tomatoes"
		if tc.unit == "count" {
			// The list says the container of a counted can too (Hark's Dec 7 proofread).
			listWant = tc.want + " cans Crushed Tomatoes"
		}
		if line := got.Ingredients[0]; line != listWant {
			t.Errorf("%s %s: list reads %q, want %q", tc.quantity, tc.unit, line, listWant)
		}
		stepWant := tc.want + " crushed tomatoes"
		if tc.unit == "count" {
			// A counted can reads as cans in a step (Hark's pattern 13).
			stepWant = tc.want + " cans crushed tomatoes"
		}
		if step := got.Steps[0]; !strings.Contains(step, stepWant) {
			t.Errorf("%s %s: step reads %q, want %q", tc.quantity, tc.unit, step, stepWant)
		}
	}
}

// Hark's proofread (Dec 7 2026): an amount for one piece never grows with the
// servings, and a total isn't written as if it were each piece's share.
func TestAmountsForEachPieceDontScale(t *testing.T) {
	for _, tc := range []struct {
		name  string
		lines []RecipeIngredient
		step  string
		want2 string
		want4 string
	}{
		{
			name:  "top each patty",
			lines: []RecipeIngredient{instructionLine("ing-gouda", "Gouda Cheese", "2", "slice")},
			step:  "In the last 1-2 minutes of cooking, top  each patty with gouda; cover pan until cheese melts.",
			want2: "In the last 1-2 minutes of cooking, top each patty with 1 slice gouda; cover pan until cheese melts.",
			want4: "In the last 1-2 minutes of cooking, top each patty with 1 slice gouda; cover pan until cheese melts.",
		},
		{
			name:  "stated amount each",
			lines: []RecipeIngredient{instructionLine("ing-marinara", "Marinara Cup", "14", "oz")},
			step:  "Evenly spread tops of meatloaves with 1 TBSP marinara sauce each (you’ll use the rest later).",
			want2: "Evenly spread tops of meatloaves with 1 Tbsp marinara sauce each (you’ll use the rest later).",
			want4: "Evenly spread tops of meatloaves with 1 Tbsp marinara sauce each (you’ll use the rest later).",
		},
		{
			name:  "of each tortilla, add",
			lines: []RecipeIngredient{instructionLine("ing-rice", "Jasmine Rice", "3/4", "cup")},
			step:  "To the bottom third of each tortilla, add 1⁄3 cup rice in a line.",
			want2: "To the bottom third of each tortilla, add ⅓ cup rice in a line.",
			want4: "To the bottom third of each tortilla, add ⅓ cup rice in a line.",
		},
		{
			name:  "total isn't each tortilla's share",
			lines: []RecipeIngredient{instructionLine("ing-cheese", "Mexican Cheese Blend", "1/2", "cup")},
			step:  "Evenly sprinkle each tortilla with Mexican cheese blend, then top with filling.",
			want2: "Evenly sprinkle each tortilla with Mexican cheese blend, then top with filling.",
			want4: "Evenly sprinkle each tortilla with Mexican cheese blend, then top with filling.",
		},
		{
			name:  "on each",
			lines: []RecipeIngredient{instructionLine("ing-mayo", "Spicy Mayo", "4", "tbsp")},
			step:  "Spread spicy mayo on bottom third of each tortilla.",
			want2: "Spread spicy mayo on bottom third of each tortilla.",
			want4: "Spread spicy mayo on bottom third of each tortilla.",
		},
		{
			name:  "times are never scaled",
			lines: []RecipeIngredient{instructionLine("ing-onion", "Onion", "1", "count")},
			step:  "Cook onion, stirring occasionally, until softened and lightly browned, 5-7 minutes. Roast at 425 degrees.",
			want2: "Cook 1 onion, stirring occasionally, until softened and lightly browned, 5-7 minutes. Roast at 425 degrees.",
			want4: "Cook 2 onions, stirring occasionally, until softened and lightly browned, 5-7 minutes. Roast at 425 degrees.",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := instructionRecipe(tc.lines, tc.step)
			for _, c := range []struct {
				servings int
				want     string
			}{{2, tc.want2}, {4, tc.want4}} {
				if got := joined(Annotate(r, c.servings, nil, true).Steps[0]); got != c.want {
					t.Errorf("%d servings: got %q, want %q", c.servings, got, c.want)
				}
			}
		})
	}
}

// Doubling a recipe doubles what it reads: 5 tsp is "1 ⅔ Tbsp" and 10 tsp
// "3 ⅓ Tbsp", not "1 ½" and "3 ½"; 6 ml of ponzu is "1 ¼ tsp" and 12 ml
// "2 ½ tsp", not "2 ⅜ tsp" (Hark's proofread, Dec 7 2026).
func TestDoubledSpoonsReadDoubled(t *testing.T) {
	for _, tc := range []struct {
		quantity, unit, want2, want4 string
	}{
		{"5", "tsp", "1 ⅔ Tbsp", "3 ⅓ Tbsp"},
		{"6", "ml", "1 ¼ tsp", "2 ½ tsp"},
		{"12", "ml", "2 ½ tsp", "1 ⅔ Tbsp"},
		{"3/2", "tbsp", "1 ½ Tbsp", "3 Tbsp"},
		{"7/2", "tbsp", "3 ½ Tbsp", "7 Tbsp"},
	} {
		r := instructionRecipe([]RecipeIngredient{instructionLine("ing-v", "Balsamic Vinegar", tc.quantity, tc.unit)}, "Stir in vinegar.")
		for _, c := range []struct {
			servings int
			want     string
		}{{2, tc.want2}, {4, tc.want4}} {
			got := ProofAt(r, c.servings)
			if got.Ingredients[0] != c.want+" Balsamic Vinegar" {
				t.Errorf("%s %s at %d: list reads %q, want %q", tc.quantity, tc.unit, c.servings, got.Ingredients[0], c.want+" Balsamic Vinegar")
			}
			if !strings.Contains(got.Steps[0], c.want+" vinegar") {
				t.Errorf("%s %s at %d: step reads %q, want %q", tc.quantity, tc.unit, c.servings, got.Steps[0], c.want+" vinegar")
			}
		}
	}
}
