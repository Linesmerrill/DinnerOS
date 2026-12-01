package recipes

import (
	"strings"
	"testing"
)

// An ingredient one step alone uses, which no step measures, carries the
// whole recipe's amount in that step (Hark's build 123 review, round 10:
// "Cooking Oil" with no amount where the recipe says 1 tsp, and "Crispy Fried
// Onions" in step 3 with none). The step text stays as the card wrote it.
func TestAStepsOnlyUseCarriesTheWholeAmount(t *testing.T) {
	r := tacoRecipe([]RecipeIngredient{
		tacoLine("ing-cil", "Cilantro", "1/4", "1/2", "oz"),
		tacoLine("ing-lime", "Lime", "1", "2", "count"),
		tacoLine("ing-beef", "Ground Beef", "10", "20", "oz"),
		tacoLine("ing-tort", "Flour Tortillas", "6", "12", "count"),
		tacoLine("ing-onion", "Crispy Fried Onions", "1", "2", "count"),
		tacoLine("ing-oil", "Cooking Oil", "1", "1", "tsp"),
		tacoLine("ing-salt", "Salt", "", "", ""),
	},
		"Roughly chop ¼ oz cilantro. Halve 1 lime.",
		"Heat a drizzle of oil in a large pan over medium-high heat. Cook 10 oz ground beef until browned, 5 minutes. Season with salt.",
		"Warm 6 tortillas. Fill with beef, then top with cilantro, crispy fried onions, and a squeeze of lime.")
	in := Annotate(r, 2, nil, true)
	c := in.Checklist
	if it := item(t, c, 2, "Cooking Oil"); it.AmountText != "1 tsp" {
		t.Errorf("step 2 oil = %+v, want the recipe's 1 tsp", it)
	}
	if it := item(t, c, 3, "Crispy Fried Onions"); it.AmountText != "1" {
		t.Errorf("step 3 fried onions = %+v, want the recipe's 1", it)
	}
	if got := joined(in.Steps[1]); !strings.Contains(got, "a drizzle of oil") || strings.Contains(got, "tsp") {
		t.Errorf("step 2 text = %q, want the card's words", got)
	}
	if got := joined(in.Steps[2]); !strings.Contains(got, "top with cilantro, crispy fried onions") {
		t.Errorf("step 3 text = %q, want the card's words", got)
	}
	// Measured in an earlier step: where it comes from, not the amount again.
	if it := item(t, c, 3, "Cilantro"); it.AmountText != "" || it.Prep != "from step 1" {
		t.Errorf("step 3 cilantro = %+v", it)
	}
	if it := item(t, c, 3, "Ground Beef"); it.AmountText != "" || it.Prep != "from step 2" {
		t.Errorf("step 3 beef = %+v", it)
	}
	// Nothing to measure: salt stays without an amount.
	if it := item(t, c, 2, "Salt"); it.AmountText != "" {
		t.Errorf("step 2 salt = %+v", it)
	}
}

// Oil a drizzle at a time in two steps: the steps don't say how the 2 tsp
// split, so neither step claims it all.
func TestAnIngredientTwoStepsShareKeepsNoAmountInEither(t *testing.T) {
	r := tacoRecipe([]RecipeIngredient{
		tacoLine("ing-zuc", "Zucchini", "1", "2", "count"),
		tacoLine("ing-chicken", "Chicken Breast Strips", "10", "20", "oz"),
		tacoLine("ing-oil", "Cooking Oil", "2", "3", "tsp"),
	},
		"Heat a drizzle of oil in a large pan. Add 1 zucchini and cook until golden, 5 minutes.",
		"Heat a drizzle of oil in the same pan. Add 10 oz chicken and cook through, 4 to 6 minutes.")
	c := Annotate(r, 2, nil, true).Checklist
	for _, step := range []int{1, 2} {
		if it := item(t, c, step, "Cooking Oil"); it.AmountText != "" {
			t.Errorf("step %d oil = %+v, want no amount", step, it)
		}
	}
	if it := item(t, c, 0, "Cooking Oil"); it.AmountText != "2 tsp" {
		t.Errorf("Have Ready oil = %+v", it)
	}
}
