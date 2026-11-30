package recipes

import "testing"

// A cut written after the name keeps its verb (Hark's build 123 review:
// "Whole Wheat Pitas, into quarters" from "cut each pita into quarters").
func TestCutNotesKeepTheirVerb(t *testing.T) {
	cases := []struct {
		step, name, want string
	}{
		{"Spread with softened butter, then cut each pita into quarters.", "Whole Wheat Pitas", "cut into quarters"},
		{"Cut pitas into quarters.", "Whole Wheat Pitas", "cut into quarters"},
		{"Cut potatoes into ½-inch pieces.", "Potatoes", "cut into ½-inch pieces"},
		{"Thinly slice each onion.", "Red Onion", "thinly sliced"},
		{"Thinly slice onion into rings.", "Red Onion", "thinly sliced into rings"},
		{"Tear basil into pieces.", "Basil", "torn into pieces"},
		{"Halve each lemon.", "Lemon", "halved"},
		{"Halve bell pepper lengthwise.", "Bell Pepper", "halved lengthwise"},
		{"Put the carrots into a bowl.", "Carrots", ""},
	}
	for _, tc := range cases {
		r := tacoRecipe([]RecipeIngredient{tacoLine("ing-x", tc.name, "2", "3", "count")}, tc.step)
		c := Annotate(r, 2, nil, false).Checklist
		if got := item(t, c, 1, tc.name).Prep; got != tc.want {
			t.Errorf("%q: prep = %q, want %q", tc.step, got, tc.want)
		}
	}
}
