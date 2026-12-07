package menu

import (
	"slices"
	"testing"
)

// TestListSearchIsFuzzy: the All Meals search (decision 774) matches
// misspelled words in any order and ingredients, ranks name matches first,
// and pages ranked results by offset.
func TestListSearchIsFuzzy(t *testing.T) {
	snap := newSnapshot(input(
		newRecipe("r1", "Spring Risotto", withIngredients("Arborio Rice", "Asparagus")),
		newRecipe("r2", "Asparagus Tart", withIngredients("Puff Pastry", "Asparagus")),
		newRecipe("r3", "Lemon-Herb Chicken", withIngredients("Chicken Breast", "Lemon")),
		newRecipe("r4", "Chicken Noodles", withIngredients("Chicken Thighs", "Egg Noodles")),
		newRecipe("r5", "Beef Tacos", withIngredients("Ground Beef"), withCuisines("Mexican")),
		newRecipe("r6", "Tomato Soup", withIngredients("Tomatoes", "Chicken Stock")),
	))
	names := func(q ListQuery) []string {
		q.Sort = SortName
		out := []string{}
		for _, c := range listCards(t, snap, q) {
			out = append(out, c.Recipe.Name)
		}
		return out
	}
	for q, want := range map[string][]string{
		"chiken lemon": {"Lemon-Herb Chicken"},
		"toamto":       {"Tomato Soup"},
		"asparagus":    {"Asparagus Tart", "Spring Risotto"},
		"arborio":      {"Spring Risotto"},
		"mexican":      {"Beef Tacos"},
		"chicken":      {"Chicken Noodles", "Lemon-Herb Chicken", "Tomato Soup"},
		"tart beef":    {},
	} {
		if got := names(ListQuery{Search: q, Limit: MaxListLimit}); !slices.Equal(got, want) {
			t.Errorf("q=%q = %v, want %v", q, got, want)
		}
		// One card a page walks the same ranked order.
		if got := names(ListQuery{Search: q, Limit: 1}); !slices.Equal(got, want) {
			t.Errorf("q=%q one a page = %v, want %v", q, got, want)
		}
	}
	// An empty search keeps every main meal in sort order.
	if got := names(ListQuery{Search: "  ", Limit: MaxListLimit}); len(got) != 6 || got[0] != "Asparagus Tart" {
		t.Errorf("empty search = %v", got)
	}
	// A cursor issued before ranking carries on after its recipe.
	old := encodeCursor(SortName, listKey{Name: "chicken noodles", ID: "r4"})
	v, after, err := ListQuery{Search: "chicken", Sort: SortName, Cursor: old, Limit: 5}.validate()
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, c := range snap.list(v, after).Cards {
		got = append(got, c.Recipe.Name)
	}
	if want := []string{"Lemon-Herb Chicken", "Tomato Soup"}; !slices.Equal(got, want) {
		t.Errorf("after old cursor = %v, want %v", got, want)
	}
}
