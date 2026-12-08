package recipes

import (
	"strings"
	"testing"
)

// Leftovers from the merged proofread pass (Dec 7 2026): a note repeating an
// amount the step gives a few words back, a lime wedge count, a tip's own
// "2 Tbsp for 4 servings" as a sentence.
func TestNoteLeftoversAtBothSizes(t *testing.T) {
	r := tacoRecipe([]RecipeIngredient{tacoLine("ing-l", "Lime", "1", "2", "count"), tacoLine("ing-m", "Maple Syrup", "2", "4", "tbsp"),
		tacoLine("ing-b", "Butter", "1", "2", "tbsp")},
		"Quarter lime.  • Reserve 1 tsp maple syrup for sweet potatoes (2 tsp for 4); pour remaining into a small bowl.",
		"In a small bowl, combine tomato, a drizzle of oil, and juice from 1 lime wedge (2 wedges for 4 servings). Season.",
		"Season with salt. TIP: For extra flavor, stir in 1 TBSP butter; 2 TBSP for 4 servings. Divide between plates.")
	for servings, want := range map[int][]string{
		2: {"Reserve 1 tsp maple syrup for sweet potatoes; pour", "juice from 1 lime wedge. Season.", "stir in 1 Tbsp butter. Divide"},
		4: {"Reserve 2 tsp maple syrup for sweet potatoes; pour", "juice from 2 lime wedges. Season.", "stir in 2 Tbsp butter. Divide"},
	} {
		in := Annotate(r, servings, nil, true)
		for i, w := range want {
			if got := joined(in.Steps[i]); !strings.Contains(got, w) {
				t.Errorf("%d servings, step %d = %q, want it to contain %q", servings, i+1, got, w)
			}
		}
	}
}
