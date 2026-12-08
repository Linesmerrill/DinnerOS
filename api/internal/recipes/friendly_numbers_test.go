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
			step:  "If too thick, add more water until it reaches a pancake- batter- like consistency.",
			want2: "If too thick, add more water until it reaches a pancake- batter- like consistency.",
			want4: "If too thick, add more water until it reaches a pancake- batter- like consistency.",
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
		if line := got.Ingredients[0]; line != strings.TrimSpace(tc.want+" Crushed Tomatoes") {
			t.Errorf("%s %s: list reads %q, want %q", tc.quantity, tc.unit, line, tc.want+" Crushed Tomatoes")
		}
		if step := got.Steps[0]; !strings.Contains(step, tc.want+" crushed tomatoes") {
			t.Errorf("%s %s: step reads %q, want %q", tc.quantity, tc.unit, step, tc.want+" crushed tomatoes")
		}
	}
}
