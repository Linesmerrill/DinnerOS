package grocery

import (
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// An item the pantry holds only past its date is bought, and marked Expired so
// the list says why. A staple hint doesn't apply to it, and a line a member
// added by hand isn't marked: they know they're out.
func TestAggregateMarksExpiredItems(t *testing.T) {
	one := ingredients.NewQuantity(1, 1)
	stock := PantryStock{
		InStock:    map[string]bool{"butter": true},
		OutOfStock: map[string]bool{"sour-cream": true, "salt": true},
		Expired: map[string]Expired{
			"sour-cream": {Name: "Sour Cream"},
			"salt":       {Name: "Salt", BestBy: true},
			"butter":     {Name: "Old Butter"},
		},
	}
	list, err := Aggregate([]RecipeSelection{{
		RecipeID: "r1", RecipeName: "Enchiladas", RecipeServings: 2, TargetServings: 2,
		Lines: []Line{
			{IngredientKey: "sour-cream", Name: "Sour Cream", Quantity: &one, UnitCode: "cup"},
			{IngredientKey: "salt", Name: "Salt", PantryStaple: true},
			// A fresh item beside an expired one: at home, no note.
			{IngredientKey: "butter", Name: "Butter", Quantity: &one, UnitCode: "tbsp"},
			{IngredientKey: "lime", Name: "Lime", Quantity: &one, UnitCode: "count"},
		},
	}}, stock)
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]struct {
		status  Status
		expired *Expired
	}{
		"Sour Cream": {StatusToBuy, &Expired{Name: "Sour Cream"}},
		"Salt":       {StatusToBuy, &Expired{Name: "Salt", BestBy: true}},
		"Butter":     {StatusInPantry, nil},
		"Lime":       {StatusToBuy, nil},
	}
	for _, item := range list.Items {
		w := want[item.Name]
		if item.Status != w.status || (item.Expired == nil) != (w.expired == nil) || (w.expired != nil && *item.Expired != *w.expired) {
			t.Errorf("%s = %s %+v, want %s %+v", item.Name, item.Status, item.Expired, w.status, w.expired)
		}
	}
}

// A name the household linked as the same item answers with what the pantry
// knows under the other: an expired "Crema" makes the kept "Sour Cream"
// line expired too.
func TestSameItemsCarryExpired(t *testing.T) {
	stock := PantryStock{
		OutOfStock: map[string]bool{"crema": true},
		Expired:    map[string]Expired{"crema": {Name: "Crema"}},
	}
	out := SameItems{{VariantKeys: []string{"crema"}, VariantName: "Crema", KeptKey: "sour-cream", KeptName: "Sour Cream"}}.Pantry(stock)
	if e, ok := out.ExpiredItem("sour-cream"); !ok || e.Name != "Crema" {
		t.Errorf("kept key expired = %+v, %v", e, ok)
	}
	if _, ok := out.ExpiredItem("crema"); !ok {
		t.Error("the variant lost its expired item")
	}
	if !out.Out("sour-cream") {
		t.Error("the kept key isn't out")
	}
}
