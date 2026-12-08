package recipes

import (
	"strings"
	"testing"
)

// Hark's build 136 review: Orange & Cashew Chicken Stir-Fry, Step 1 said
// "(we sent more)". The card's notes about what the box held are dropped when
// a step is shown; the stored text is left alone.
func TestDropKitNotes(t *testing.T) {
	for _, tc := range []struct{ in, want string }{
		{"Toss chicken with 1 tsp cornstarch (we sent more) in a medium bowl.",
			"Toss chicken with 1 tsp cornstarch in a medium bowl."},
		{"Add salt and pepper. (Be sure to measure the Italian Seasoning—we sent more!) Heat a drizzle of oil.",
			"Add salt and pepper. Heat a drizzle of oil."},
		{"Stir in 1 tsp spice. (Be sure to measure the Tuscan Heat Spice; we sent more.) Whisk in cream.",
			"Stir in 1 tsp spice. Whisk in cream."},
		{"Toss to coat. (TIP: Be sure to measure the sweet soy glaze—we sent more.) Cook until coated.",
			"Toss to coat. Cook until coated."},
		{"Add 1 tsp brown sugar (be sure to measure—we sent more!). Stir.",
			"Add 1 tsp brown sugar. Stir."},
		{"Add coconut milk to pan (be sure to measure; we sent more). Stir in chili sauce.",
			"Add coconut milk to pan. Stir in chili sauce."},
		{"Season with 1 tsp Fry Seasoning (2 tsp for 4 servings— we sent more). Heat oil.",
			"Season with 1 tsp Fry Seasoning (2 tsp for 4 servings). Heat oil."},
		{"Add ¾ of the noodles to pot (we sent more; save the rest for another use). Cook.",
			"Add ¾ of the noodles to pot (save the rest for another use). Cook."},
		{"Stir in the rice (you’ll have extra). Serve.", "Stir in the rice. Serve."},
		{"Taste. (Be sure to measure nutmeg—we sent more!)", "Taste."},
		{"(Be sure to measure the cumin; we sent more.) Taste and season.", "Taste and season."},
		{"Line one.\n(we sent more) Line two.", "Line one.\nLine two."},
		// Other notes stay.
		{"Add 1 tsp chili flakes (we like it spicy) and stir.", "Add 1 tsp chili flakes (we like it spicy) and stir."},
		{"Add 1 tsp salt (2 tsp for 4 servings).", "Add 1 tsp salt (2 tsp for 4 servings)."},
	} {
		if got := dropKitNotes(tc.in); got != tc.want {
			t.Errorf("dropKitNotes(%q)\n got %q\nwant %q", tc.in, got, tc.want)
		}
	}
}

func TestServedAndAnnotatedStepsDropKitNotes(t *testing.T) {
	text := `Toss chicken with 1 tsp cornstarch <strong>(we sent more)</strong> in a medium bowl.`
	if got := ServedStepText(text); strings.Contains(got, "sent") {
		t.Errorf("served text = %q, want no meal kit note", got)
	}
	r := instructionRecipe(
		[]RecipeIngredient{instructionLine("ing-cornstarch", "Cornstarch", "1", "tsp")},
		"Toss chicken with the cornstarch (we sent more) in a medium bowl.")
	step := Annotate(r, 2, nil, true).Steps[0]
	if strings.Contains(step.Text, "sent") || strings.Contains(joined(step), "sent") || strings.Contains(step.Original, "sent") {
		t.Errorf("step = %+v, want no meal kit note anywhere", step)
	}
	if p := ProofAt(r, 2); len(p.Flags) != 0 {
		t.Errorf("flags = %v, want none once the note is dropped", p.Flags)
	}
}

func TestStepProblemsCatchesKitWording(t *testing.T) {
	for _, text := range []string{
		"Add the spice (we sent more).",
		"We've sent extra rice, so save some.",
		"Measure the glaze; we sent more.",
		"You’ll have leftover sauce.",
	} {
		found := false
		for _, p := range StepProblems(text) {
			found = found || strings.HasPrefix(p, "meal kit wording: ")
		}
		if !found {
			t.Errorf("StepProblems(%q) = %v, want meal kit wording", text, StepProblems(text))
		}
	}
	if got := StepProblems("Add 1 tsp chili flakes (we like it spicy)."); len(got) != 0 {
		t.Errorf("plain step flagged: %v", got)
	}
}
