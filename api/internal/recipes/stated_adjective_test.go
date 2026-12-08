package recipes

import (
	"strings"
	"testing"
)

// Merrill, Dec 7 2026 (Penne Rustica, iPad cooking mode): "Melt 1 TBSP plain
// butter" came out "Melt 1 Tbsp plain 2 Tbsp butter". A word like "plain"
// between the card's amount and the name must not hide that amount.
func TestStatedAmountBeforeAnAdjectiveIsKept(t *testing.T) {
	r := instructionRecipe(
		[]RecipeIngredient{instructionLine("ing-butter", "Butter", "2", "tbsp")},
		"Melt 1 TBSP plain butter in a large pan over medium-high heat. Add panko and almonds.",
		"Add half the chives, 1 TBSP plain butter (2 TBSP for 4 servings), and chili flakes to pan with pasta.")
	for servings, want := range map[int][]string{
		2: {"Melt 1 Tbsp plain butter in a large pan over medium-high heat. Add panko and almonds.",
			"Add half the chives, 1 Tbsp plain butter, and chili flakes to pan with pasta."},
		4: {"Melt 2 Tbsp plain butter in a large pan over medium-high heat. Add panko and almonds.",
			"Add half the chives, 2 Tbsp plain butter, and chili flakes to pan with pasta."},
	} {
		in := Annotate(r, servings, nil, true)
		for i, w := range want {
			if got := joined(in.Steps[i]); got != w {
				t.Errorf("%d servings, step %d = %q, want %q", servings, i+1, got, w)
			}
		}
	}
	for _, word := range []string{"unsalted", "cold", "fresh", "large"} {
		r := instructionRecipe(
			[]RecipeIngredient{instructionLine("ing-butter", "Butter", "2", "tbsp")},
			"Melt 1 TBSP "+word+" butter in a pan.")
		got := joined(Annotate(r, 2, nil, true).Steps[0])
		if strings.Count(got, "Tbsp") != 1 {
			t.Errorf("%q: got %q, want one amount", word, got)
		}
	}
}
