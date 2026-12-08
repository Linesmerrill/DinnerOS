package recipes

import "testing"

func TestStepProblems(t *testing.T) {
	for text, want := range map[string]int{
		"Melt 1 Tbsp plain 2 Tbsp butter in a large pan.":                1,
		"Add half the chives, 1 Tbsp plain butter (2 Tbsp), and flakes.": 1,
		"Stir in 1 Tbsp butter (2 TBSP for 4 servings) until glossy.":    1,
		"Add tablespoon Garlic Herb Butter to the pan.":                  1,
		"Melt 1 Tbsp plain butter in a large pan over medium-high heat.": 0,
		"Add a tablespoon of oil, then 2 cloves garlic.":                 0,
		"Cook 3-4 minutes. Add 1 cup water and ½ tsp salt.":              0,
	} {
		if got := StepProblems(text); (len(got) > 0) != (want > 0) {
			t.Errorf("StepProblems(%q) = %q, want problems: %v", text, got, want > 0)
		}
	}
}
