package recipes

import (
	"strings"
	"testing"
)

// The Street Cart bowls' scallions: sliced in step 2 "separating whites from
// greens", the whites cooked in step 4, half the greens stirred into the rice
// and the rest on top in step 6. A part of a scallion has no count of its own:
// "1 Scallion Greens" said one of something that isn't a whole scallion
// (Hark's build 123 review, round 9, item 4). It reads "Scallion Greens",
// with "half" as the step says and where they were sliced.
func TestASplitPartHasNoCount(t *testing.T) {
	r := instructionRecipe(
		[]RecipeIngredient{
			instructionLine("ing-scallions", "Scallions", "2", "count"),
			instructionLine("ing-chicken", "Diced Chicken Thighs", "10", "oz"),
			instructionLine("ing-rice", "Jasmine Rice", "1/2", "cup"),
		},
		"Cook rice.",
		"Trim and thinly slice scallions, separating whites from greens.",
		"Add chicken and scallion whites; cook, stirring occasionally, until browned.",
		"Once rice is done, fluff with a fork; stir in half the scallion greens. Season with salt.\n"+
			"Divide rice between bowls. Garnish with remaining scallion greens.")
	for _, servings := range []int{2, 4} {
		c := Annotate(r, servings, nil, false).Checklist
		for _, g := range c.ByStep {
			for _, it := range g.Items {
				if strings.HasPrefix(strings.ToLower(it.Name), "scallion ") && it.AmountText != "" {
					t.Errorf("%d servings, step %d: %q has amount %q, want none", servings, g.Index, it.Name, it.AmountText)
				}
			}
		}
		greens := item(t, c, 4, "Scallion greens")
		if greens.Prep != "half, from step 2" {
			t.Errorf("%d servings: step 4 greens = %+v, want prep \"half, from step 2\"", servings, greens)
		}
		whites := item(t, c, 3, "Scallion whites")
		if whites.AmountText != "" {
			t.Errorf("%d servings: whites = %+v", servings, whites)
		}
	}
}
