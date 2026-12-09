package recipes

import (
	"strings"
	"testing"
)

// stepRow is a by-step checklist row for name, or a zero item.
func stepRow(in Instructions, step int, name string) CookStepItem {
	for _, g := range in.Checklist.ByStep {
		if g.Index != step {
			continue
		}
		for _, it := range g.Items {
			if it.Name == name {
				return it
			}
		}
	}
	return CookStepItem{}
}

// burritoRecipe is Black Bean & Poblano Burritos as the card writes it: step 1
// cooks all the rice, and step 5 puts ⅓ cup of the cooked rice on each
// tortilla.
func burritoRecipe() Recipe {
	return instructionRecipe([]RecipeIngredient{
		instructionLine("ing-tortillas", "Flour Tortillas", "2", "count"),
		instructionLine("ing-rice", "Jasmine Rice", "1/2", "cup"),
		instructionLine("ing-cheese", "Monterey Jack Cheese", "1/4", "cup"),
	},
		"Wash and dry produce.\nIn a small pot, combine rice, ¾ cup  water (1½ cups for 4 servings), and a big pinch of salt. Bring to a boil, then cover and reduce heat to low. Cook until rice is tender, 15-18 minutes.",
		"While rice cooks, warm tortillas.",
		"Fluff rice with a fork.",
		"To the bottom third of each tortilla, add 1⁄3 cup rice in a line. Sprinkle with Monterey Jack.",
		"Divide between plates with remaining rice.",
	)
}

// A share written per piece ("each tortilla, add ⅓ cup rice") serves out what
// an earlier step made; it isn't a share of the list's ½ cup. So step 1, which
// cooks all the rice, says "½ cup rice" and its checklist row has the ½ cup
// (Merrill's iPad, build 137: step 1 read "combine rice" with no amount).
func TestPerPieceShareLeavesTheWholeAmountOnTheStepThatUsesIt(t *testing.T) {
	for _, tc := range []struct {
		servings int
		want     string
	}{{2, "½ cup"}, {4, "1 cup"}} {
		in := Annotate(burritoRecipe(), tc.servings, nil, false)
		if !strings.Contains(in.Steps[0].Text, "combine "+tc.want+" rice,") {
			t.Errorf("%d servings: step 1 = %q, want %q rice", tc.servings, in.Steps[0].Text, tc.want)
		}
		if row := stepRow(in, 1, "Jasmine Rice"); row.AmountText != tc.want {
			t.Errorf("%d servings: step 1 rice row = %q, want %q", tc.servings, row.AmountText, tc.want)
		}
		// The per-piece share keeps its own words.
		if !strings.Contains(in.Steps[3].Text, "each tortilla, add ⅓ cup rice") {
			t.Errorf("%d servings: step 4 = %q, want the card's ⅓ cup per tortilla", tc.servings, in.Steps[3].Text)
		}
		// All of it was cooked in step 1: "remaining rice" is what's left of
		// the cooked rice, not a measure of the dry rice.
		if row := stepRow(in, 5, "Jasmine Rice"); row.AmountText != "" || row.Prep != "from step 1" {
			t.Errorf("%d servings: step 5 rice row = %q, %q; want no amount, from step 1", tc.servings, row.AmountText, row.Prep)
		}
	}
}

// A share written as the step's own amount, not per piece, still keeps the
// total off a bare mention elsewhere: the steps split it.
func TestStatedShareStillKeepsTheTotalOffABareMention(t *testing.T) {
	r := instructionRecipe([]RecipeIngredient{instructionLine("ing-butter", "Butter", "2", "tbsp")},
		"Melt butter in a pan.", "Stir in 1 Tbsp butter.")
	in := Annotate(r, 2, nil, false)
	if got := in.Steps[0].Text; got != "Melt butter in a pan." {
		t.Errorf("step 1 = %q, want no amount: step 2 takes 1 Tbsp of it", got)
	}
}
