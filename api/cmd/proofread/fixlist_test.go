package main

import (
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

func TestPluralOfACountName(t *testing.T) {
	for in, want := range map[string]string{
		"Lime": "Limes", "Tomato": "Tomatoes", "Red Onion": "Red Onions", "Shallot": "Shallots",
		"Scallions": "Scallions", "Long Green Pepper": "Long Green Peppers", "Cherry": "Cherries",
	} {
		if got := plural(in); got != want {
			t.Errorf("plural(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestStemMatchesSingularAndPlural(t *testing.T) {
	for _, pair := range [][2]string{{"potatoes", "potato"}, {"pitas", "pita"}, {"cherries", "cherry"}, {"onions", "onion"}} {
		if stem(pair[0]) != stem(pair[1]) {
			t.Errorf("stem(%q) = %q, stem(%q) = %q", pair[0], stem(pair[0]), pair[1], stem(pair[1]))
		}
	}
}

func TestPackagedFoodNeedsAPackageWord(t *testing.T) {
	if hasNoun("Red Pepper Jam", packetNouns) == "" {
		t.Error("Red Pepper Jam should need a packet")
	}
	if hasNoun("Red Onion", packetNouns) != "" || hasNoun("Red Onion", bagNouns) != "" {
		t.Error("Red Onion is a count, not a package")
	}
}

func TestOptionalSentencesAreSkipped(t *testing.T) {
	if !optionalSentence("if you chose to swap in pork, cook it the same way.") {
		t.Error("a swap note should be skipped")
	}
	if optionalSentence("add pork and sear until browned.") {
		t.Error("a plain step should be checked")
	}
}

func TestBareCannedCountIsAMediumFinding(t *testing.T) {
	beans := recipes.RecipeIngredient{Name: "Black Beans", Amounts: []recipes.Amount{
		{Servings: 2, Quantity: "1", Unit: "count"}, {Servings: 4, Quantity: "2", Unit: "count"}}}
	it, ok := bareCannedItem(beans, []int{2, 4}, "1 can Black Beans")
	if !ok || it.Severity != "medium" || it.Pattern != "canned item counted with no unit" || it.Kind != "data" ||
		len(it.Servings) != 2 || it.Migration == nil || it.Migration.NeedsReview || !strings.Contains(it.Fix, "13.4 oz") {
		t.Errorf("item = %+v", it)
	}
	kidney := recipes.RecipeIngredient{Name: "Kidney Beans", Amounts: []recipes.Amount{{Servings: 2, Quantity: "1", Unit: "count"}}}
	if it, ok := bareCannedItem(kidney, []int{2}, "1 can Kidney Beans"); !ok || it.Severity != "medium" || !it.Migration.NeedsReview {
		t.Errorf("kidney beans = %+v", it)
	}
	inOz := recipes.RecipeIngredient{Name: "Chickpeas", Amounts: []recipes.Amount{{Servings: 2, Quantity: "67/5", Unit: "oz"}}}
	onion := recipes.RecipeIngredient{Name: "Red Onion", Amounts: []recipes.Amount{{Servings: 2, Quantity: "1", Unit: "count"}}}
	for _, ing := range []recipes.RecipeIngredient{inOz, onion} {
		if _, ok := bareCannedItem(ing, []int{2}, ""); ok {
			t.Errorf("%s is not a bare canned count", ing.Name)
		}
	}
}

func TestRecipeItemsReportsABareCannedCount(t *testing.T) {
	r := recipes.Recipe{Name: "Black Bean Tacos", Source: "hellofresh", CatalogKey: "hellofresh:x", Servings: []int{2, 4},
		Ingredients: []recipes.RecipeIngredient{{Name: "Black Beans", Amounts: []recipes.Amount{
			{Servings: 2, Quantity: "1", Unit: "count"}, {Servings: 4, Quantity: "2", Unit: "count"}}}},
		Steps: []recipes.Step{{Text: "Drain beans."}}}
	c := &checker{vocab: map[string]int{}}
	n := 0
	for _, it := range c.recipeItems(r) {
		if it.Pattern == "canned item counted with no unit" {
			n++
			if it.Severity != "medium" {
				t.Errorf("severity = %q", it.Severity)
			}
		}
	}
	if n != 1 {
		t.Errorf("findings = %d, want 1", n)
	}
}
