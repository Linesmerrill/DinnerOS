package recipes

import "testing"

// Hark's Dec 7 2026 review: "beef , panko", "medium- high", "(20- 24".
func TestCleanStepTextClosesUpCardGaps(t *testing.T) {
	cases := map[string]string{
		"In a large bowl, combine beef *, panko, ponzu, and garlic.":             "In a large bowl, combine beef, panko, ponzu, and garlic.",
		"Heat pot used for pasta over medium- high heat.":                        "Heat pot used for pasta over medium-high heat.",
		"Heat a drizzle of oil over medium- low heat.":                           "Heat a drizzle of oil over medium-low heat.",
		"Form mixture into 10-12 meatballs (20- 24 for 4).":                      "Form mixture into 10-12 meatballs (20-24 for 4).",
		"Toss carrots on one side  of a baking sheet .":                          "Toss carrots on one side of a baking sheet.",
		"<p>Add beef , panko, and salt .</p><p>Cook over medium- high heat.</p>": "Add beef, panko, and salt.\nCook over medium-high heat.",
		// Left alone: a decimal, a dash that joins words, an ellipsis.
		"Add 1.5 cups water.":        "Add 1.5 cups water.",
		"Cut into bite-size pieces.": "Cut into bite-size pieces.",
	}
	for in, want := range cases {
		if got := CleanStepText(in); got != want {
			t.Errorf("CleanStepText(%q) = %q, want %q", in, got, want)
		}
	}
}

// The steps the app shows read the same way.
func TestRenderedStepHasNoSpaceBeforeAComma(t *testing.T) {
	lines := []RecipeIngredient{
		instructionLine("", "Ground Beef", "10", "oz"),
		instructionLine("", "Panko Breadcrumbs", "1/4", "cup"),
	}
	st := Annotate(instructionRecipe(lines, "While rice cooks, in a large bowl, combine beef *, panko, salt, and pepper."), 2, nil, true).Steps[0]
	if st.Text != "While rice cooks, in a large bowl, combine 10 oz beef, ¼ cup panko, salt, and pepper." {
		t.Errorf("text = %q", st.Text)
	}
}

// Hark's proofread, pattern 8: a card's line break inside one word.
func TestLineBrokenWordsCloseUp(t *testing.T) {
	for in, want := range map[string]string{
		"Place butter in a medium microwave- safe bowl.":        "Place butter in a medium microwave-safe bowl.",
		"Slice into ¼-inch-thick half- moons.":                  "Slice into ¼-inch-thick half-moons.",
		"Brush with remaining stir- fry sauce.":                 "Brush with remaining stir-fry sauce.",
		"Cut into 2- to 3-inch pieces.":                         "Cut into 2- to 3-inch pieces.",
		"until it reaches a pancake- batter- like consistency.": "until it reaches a pancake-batter-like consistency.",
	} {
		if got := tidyStepText(in); got != want {
			t.Errorf("tidyStepText(%q) = %q, want %q", in, got, want)
		}
	}
}
