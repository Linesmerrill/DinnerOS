package recipes

import (
	"strings"
	"testing"
)

// Hark's Dec 7 2026 review (pattern 13): a packet, can, or jar counted by the
// piece reads with its container, never "2 ketchups" or "1 Black Beans".
func TestCountedPackagesReadWithTheirContainer(t *testing.T) {
	lines := []RecipeIngredient{
		instructionLine("", "Ketchup", "1", "count"),
		instructionLine("", "Tex-Mex Paste", "1", "count"),
		instructionLine("", "Red Pepper Jam", "1", "count"),
		instructionLine("", "Black Beans", "1", "count"),
		instructionLine("", "Lime", "1", "count"),
	}
	r := instructionRecipe(lines,
		"In a small bowl, combine mayonnaise and ketchup.",
		"Stir in Tex-Mex paste.",
		"Quarter lime.")
	for n, want := range map[int][]string{
		2: {"In a small bowl, combine mayonnaise and 1 packet ketchup.", "Stir in 1 packet Tex-Mex paste.", "Quarter 1 lime."},
		4: {"In a small bowl, combine mayonnaise and 2 packets ketchup.", "Stir in 2 packets Tex-Mex paste.", "Quarter 2 limes."},
	} {
		in := Annotate(r, n, nil, true)
		for i, w := range want {
			if got := joined(in.Steps[i]); got != w {
				t.Errorf("%d servings, step %d = %q, want %q", n, i+1, got, w)
			}
		}
	}
	for name, want := range map[string]string{
		"Sweet Soy Glaze": "packet", "Chicken Stock Concentrate": "packet", "Coconut Milk": "can", "Red Pepper Jam": "jar", "Black Beans": "can",
		"Red Onion": "", "Potato Buns": "", "Butternut Squash": "", "Lemon": "",
	} {
		if got := packageOf(name); got != want {
			t.Errorf("packageOf(%q) = %q, want %q", name, got, want)
		}
	}
}

// "Stir in 1 26.5 oz jar spaghetti sauce" read "1 packet 26.5 oz jar".
func TestACountThatSaysItsContainerKeepsIt(t *testing.T) {
	r := homeRecipe([]RecipeIngredient{homeLine("spaghetti sauce", "1", "count")},
		"Add Sauce: Stir in 1 26.5 oz jar spaghetti sauce with the beef and heat through.")
	got := joined(homeSteps(t, r).Steps[0])
	if strings.Contains(got, "packet") || strings.Contains(got, "27") || !strings.Contains(got, "oz jar spaghetti sauce") {
		t.Errorf("got %q, want the step's own words", got)
	}
}

// The same with the container in the line's own name ("26.5 oz jar spaghetti
// sauce", typed in by hand).
func TestANameThatSaysItsContainerGetsNoPacket(t *testing.T) {
	r := homeRecipe([]RecipeIngredient{homeLine("26.5 oz jar spaghetti sauce", "1", "")},
		"Add Sauce: Stir in 1 26.5 oz jar spaghetti sauce with the beef and heat through.")
	if got := joined(homeSteps(t, r).Steps[0]); strings.Contains(got, "packet") {
		t.Errorf("got %q, want no packet", got)
	}
}
