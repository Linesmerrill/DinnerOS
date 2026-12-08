package recipes

import "testing"

// The recipe page's ingredient list says the container of a counted packed
// item ("1 jar" under Red Pepper Jam, not a bare "1"), and leaves produce and
// other counted things as a bare count (Hark's Dec 7 2026 proofread).
func TestAListedCountSaysItsContainer(t *testing.T) {
	count := func(q string) Amount {
		return Amount{Servings: 2, Quantity: q, Unit: "count", SourceUnit: "unit", RawText: q + " unit"}
	}
	cases := []struct {
		name, quantity, want string
	}{
		{"Red Pepper Jam", "1", "1 jar"},
		{"Apricot Jam", "2", "2 jars"},
		{"Black Beans", "1", "1 can"},
		{"Cannellini Beans", "2", "2 cans"},
		{"Tex-Mex Paste", "1", "1 packet"},
		{"Miso Sauce Concentrate", "2", "2 packets"},
		// Where the steps measure a packet, the list says the same measure.
		{"Chicken Stock Concentrate", "2", "2 tsp (or 2 bouillon cubes)"},
		{"Tomato Paste", "1", "2 Tbsp"},
		{"Coconut Milk", "1", "⅔ cup"},
		{"OLD BAY® Seasoning", "1", "1 packet"},
		{"Frank's Hot Sauce", "1", "1 packet"},
		{"Microwavable Rice", "1", "1 packet"},
		{"Microwaveable Jasmine Rice", "2", "2 packets"},
		{"Croutons", "2", "2 bags"},
		{"Sun-Maid Raisins", "2", "2 boxes"},
		{"Milk", "1", "1 carton"},
		{"Lentils", "1", "1 packet"},
		// Things you count by the piece keep the bare count.
		{"Corn", "1", "1"},
		{"Portobello Mushrooms", "2", "2"},
		{"Red Onion", "2", "2"},
		{"Scallions", "2", "2"},
		{"Lime", "1", "1"},
		// Only the last words of the name say what it is.
		{"Butter Lettuce", "1", "1"},
		{"Honey Butter Biscuits", "1", "1"},
		// Corn bread is counted in pieces, never as a packet of butter.
		{"Honey Butter Corn Bread", "1", "1 piece"},
		{"Pumpkin Spice Bundt Cake with Caramel Sauce", "1", "1"},
		{"Green Beans", "1", "1"},
		// A name that already says its container gets no second one.
		{"26.5 oz Jar Spaghetti Sauce", "1", "1"},
	}
	for _, c := range cases {
		if got := NewIngredientAmountResponse(count(c.quantity), c.name).Text; got != c.want {
			t.Errorf("%s ×%s: got %q, want %q", c.name, c.quantity, got, c.want)
		}
	}
}

// A measured amount reads as before, and a line with no amount still shows
// none: the container only replaces a bare count's text.
func TestAListedMeasureOrMissingAmountIsUnchanged(t *testing.T) {
	measured := Amount{Servings: 2, Quantity: "2", Unit: "tbsp", SourceUnit: "tablespoon"}
	if got, want := NewIngredientAmountResponse(measured, "Tomato Paste").Text, NewAmountResponse(measured).Text; got != want || got != "2 Tbsp" {
		t.Errorf("measured: got %q, want %q", got, want)
	}
	none := Amount{Servings: 4, Unit: "tbsp", SourceUnit: "tablespoon", RawText: "tablespoon Smoky Red Pepper Crema"}
	r := NewIngredientAmountResponse(none, "Smoky Red Pepper Crema")
	if r.Text != "" || r.Quantity != nil {
		t.Errorf("no amount: got text %q, quantity %v, want none", r.Text, r.Quantity)
	}
	// Unit and quantity stay as stored, so older apps that build their own
	// line from them see what they always have.
	jar := NewIngredientAmountResponse(Amount{Servings: 2, Quantity: "1", Unit: "count"}, "Fig Jam")
	if jar.Unit != "count" || jar.Quantity == nil || *jar.Quantity != "1" {
		t.Errorf("stored fields changed: unit %q quantity %v", jar.Unit, jar.Quantity)
	}
}

// The proofread export shows an ingredient line the way the recipe page does.
func TestProofreadListsTheContainer(t *testing.T) {
	r := Recipe{
		Name: "Pork Chops", Servings: []int{2},
		Ingredients: []RecipeIngredient{
			{Name: "Red Pepper Jam", Amounts: []Amount{{Servings: 2, Quantity: "1", Unit: "count", SourceUnit: "unit"}}},
			{Name: "Red Onion", Amounts: []Amount{{Servings: 2, Quantity: "1", Unit: "count", SourceUnit: "unit"}}},
		},
	}
	got := ProofAt(r, 2).Ingredients
	if len(got) != 2 || got[0] != "1 jar Red Pepper Jam" || got[1] != "1 Red Onion" {
		t.Errorf("got %q", got)
	}
}
