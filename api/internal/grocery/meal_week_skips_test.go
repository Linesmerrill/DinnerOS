package grocery

import "testing"

// Two meals use carrots: skipping them on one meal this week must leave the
// other meal's carrots on the list (Merrill's build 125 report).
func carrotWeek() []RecipeSelection {
	return []RecipeSelection{
		{
			RecipeID: "szechuan", RecipeName: "Szechuan Pork Noodle Stir-Fry", RecipeServings: 2, TargetServings: 2,
			Lines: []Line{line("name:carrot", "Carrots", "produce", q(2, 1), "count")},
		},
		{
			RecipeID: "soup", RecipeName: "Chicken Noodle Soup", RecipeServings: 2, TargetServings: 2,
			Lines: []Line{line("name:carrot", "Carrots", "produce", q(3, 1), "count")},
		},
	}
}

func TestWeekSkipForOneMealLeavesTheOtherMealsCarrotsToBuy(t *testing.T) {
	rules := SkipRules{MealsThisWeek: map[string]map[string]bool{"szechuan": {"name:carrot": false}}}
	list, err := AggregateWith(carrotWeek(), nil, rules)
	if err != nil {
		t.Fatal(err)
	}
	carrots := find(t, list, "name:carrot")
	if carrots.Status != StatusToBuy || amountString(carrots) != "3 count" {
		t.Errorf("carrots to buy = %s %q, want toBuy 3 count (the soup's)", carrots.Status, amountString(carrots))
	}
	if len(carrots.Sources) != 1 || carrots.Sources[0].RecipeID != "soup" {
		t.Errorf("carrots sources = %+v, want only the soup", carrots.Sources)
	}
	left := skippedItem(t, list, "name:carrot", SkipThisWeek)
	if len(left.Sources) != 1 || left.Sources[0].RecipeID != "szechuan" || amountString(left) != "2 count" {
		t.Errorf("skipped carrots = %+v, want the stir-fry's 2 only", left)
	}
	if left.SkipHave {
		t.Error("a plain skip must not read as already have")
	}
}

func TestHaveItForOneMealIsMarkedHave(t *testing.T) {
	rules := SkipRules{MealsThisWeek: map[string]map[string]bool{"szechuan": {"name:carrot": true}}}
	list, err := AggregateWith(carrotWeek(), nil, rules)
	if err != nil {
		t.Fatal(err)
	}
	find(t, list, "name:carrot")
	if left := skippedItem(t, list, "name:carrot", SkipThisWeek); !left.SkipHave {
		t.Errorf("carrots had for one meal = %+v, want SkipHave", left)
	}
}

// The same recipe planned twice in a week: both nights are that meal, so both
// are held back, and the other recipe still buys its carrots.
func TestWeekSkipForOneMealCoversThatRecipePlannedTwice(t *testing.T) {
	week := carrotWeek()
	week = append(week, week[0])
	rules := SkipRules{MealsThisWeek: map[string]map[string]bool{"szechuan": {"name:carrot": false}}}
	list, err := AggregateWith(week, nil, rules)
	if err != nil {
		t.Fatal(err)
	}
	if got := amountString(find(t, list, "name:carrot")); got != "3 count" {
		t.Errorf("carrots to buy = %q, want the soup's 3", got)
	}
	if got := amountString(skippedItem(t, list, "name:carrot", SkipThisWeek)); got != "4 count" {
		t.Errorf("skipped carrots = %q, want both stir-fry nights' 4", got)
	}
}

// A household-wide week skip (every build before per-meal skips sends one)
// still covers every meal, and says "Already have" only when marked so.
func TestHouseholdWeekSkipStillCoversEveryMeal(t *testing.T) {
	rules := SkipRules{Ingredients: SkipSet{"name:carrot": SkipThisWeek}, Have: map[string]bool{"name:carrot": true}}
	list, err := AggregateWith(carrotWeek(), nil, rules)
	if err != nil {
		t.Fatal(err)
	}
	for _, it := range list.Items {
		if it.IngredientKey == "name:carrot" {
			t.Fatalf("carrots on the list despite a household week skip: %+v", it)
		}
	}
	left := skippedItem(t, list, "name:carrot", SkipThisWeek)
	if amountString(left) != "5 count" || !left.SkipHave {
		t.Errorf("skipped carrots = %+v, want all 5, marked have", left)
	}
}
