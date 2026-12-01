package pantry

import (
	"context"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// An item dated before today counts as none at home: Merrill's 1.0 pantry had
// Sour Cream "Expired" and In Stock, and Shop didn't buy it for a meal that
// used it. Past a best-by date counts the same. An item dated today or later,
// or with no date, still counts; one marked out is out either way.
func TestGroceryPantryCountsExpiredItemsAsNone(t *testing.T) {
	svc, _, catalog := newTestService(t, "Sour Cream", "Greek Yogurt", "Butter", "Milk", "Cheddar Cheese", "Shrimp", "Lime")
	ctx := context.Background()
	const today = "2026-11-30"
	sour := mustAdd(t, svc, testHousehold, AddInput{Name: "Sour Cream", Quantity: "3.5", Unit: "oz", ExpiresOn: "2026-11-27"})
	yogurt := mustAdd(t, svc, testHousehold, AddInput{
		Name: "Greek Yogurt", Quantity: "16", Unit: "oz", Storage: StorageFridge, StoredOn: "2026-10-01", ExpiresOn: "2026-11-29",
	})
	butter := mustAdd(t, svc, testHousehold, AddInput{Name: "Butter", Quantity: "8", Unit: "oz", ExpiresOn: today})
	milk := mustAdd(t, svc, testHousehold, AddInput{Name: "Milk", Quantity: "1", Unit: "cup", ExpiresOn: "2026-12-04"})
	cheese := mustAdd(t, svc, testHousehold, AddInput{Name: "Cheddar Cheese", Quantity: "4", Unit: "oz"})
	shrimp := mustAdd(t, svc, testHousehold, AddInput{
		Name: "Shrimp", Quantity: "16", Unit: "oz", Storage: StorageFreezer, ExpiresOn: "2026-11-01",
	})
	lime := mustAdd(t, svc, testHousehold, AddInput{Name: "Lime", Quantity: "2", Unit: "count", Status: StatusLow, ExpiresOn: "2026-11-20"})
	if sour.ExpiresOn != "2026-11-27" || yogurt.StoredOn == "" || shrimp.Storage != StorageFreezer {
		t.Fatalf("items weren't added as dated: %+v %+v %+v", sour, yogurt, shrimp)
	}

	stock, err := svc.GroceryPantryOn(ctx, testHousehold, today)
	if err != nil {
		t.Fatal(err)
	}
	for _, gone := range []Item{sour, yogurt, shrimp} {
		if stock.Has(gone.IngredientID) || stock.Frozen(gone.IngredientID) || !stock.Out(gone.IngredientID) {
			t.Errorf("%s past its date still counts as at home", gone.DisplayName)
		}
		if _, ok := stock.OnHand(gone.IngredientID); ok {
			t.Errorf("%s past its date has an amount at home", gone.DisplayName)
		}
	}
	for _, kept := range []Item{butter, milk, cheese} {
		if !stock.Has(kept.IngredientID) {
			t.Errorf("%s isn't past its date but doesn't count as at home", kept.DisplayName)
		}
		if _, ok := stock.ExpiredItem(kept.IngredientID); ok {
			t.Errorf("%s isn't past its date but is marked expired", kept.DisplayName)
		}
	}
	want := map[string]grocery.Expired{
		sour.IngredientID:   {Name: "Sour Cream"},
		yogurt.IngredientID: {Name: "Greek Yogurt", BestBy: true},
		shrimp.IngredientID: {Name: "Shrimp", BestBy: true},
		lime.IngredientID:   {Name: "Lime"},
	}
	for key, w := range want {
		if got, ok := stock.ExpiredItem(key); !ok || got != w {
			t.Errorf("expired %s = %+v, %v; want %+v", key, got, ok, w)
		}
		if got, ok := stock.ExpiredItem(UnresolvedKeyPrefix + ingredients.NormalizeName(w.Name)); !ok || got != w {
			t.Errorf("expired by name %s = %+v, %v; want %+v", w.Name, got, ok, w)
		}
	}

	// The week buys all it needs of each, and says why.
	q := func(n int64) *ingredients.Quantity { v := ingredients.NewQuantity(n, 1); return &v }
	list, err := grocery.Aggregate([]grocery.RecipeSelection{{
		RecipeID: "r1", RecipeName: "Chicken Enchiladas", RecipeServings: 2, TargetServings: 2,
		Lines: []grocery.Line{
			{IngredientKey: sour.IngredientID, Name: "Sour Cream", Category: "dairy-eggs", Quantity: q(1), UnitCode: "cup"},
			{IngredientKey: yogurt.IngredientID, Name: "Greek Yogurt", Category: "dairy-eggs", Quantity: q(4), UnitCode: "oz"},
			{IngredientKey: butter.IngredientID, Name: "Butter", Category: "dairy-eggs", Quantity: q(1), UnitCode: "tbsp"},
			{IngredientKey: catalog.id("Cheddar Cheese"), Name: "Cheddar Cheese", Category: "dairy-eggs", Quantity: q(2), UnitCode: "oz"},
		},
	}}, stock)
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range list.Items {
		switch item.Name {
		case "Sour Cream", "Greek Yogurt":
			if item.Status != grocery.StatusToBuy || item.Expired == nil || item.OnHand != nil || item.Unsure {
				t.Errorf("%s = %s expired %+v on hand %+v; want all of it bought, expired", item.Name, item.Status, item.Expired, item.OnHand)
			}
		default:
			if item.Status != grocery.StatusInPantry || item.Expired != nil {
				t.Errorf("%s = %s expired %+v; want in the pantry", item.Name, item.Status, item.Expired)
			}
		}
	}

	// GroceryPantry dates by UTC's today.
	svc.now = func() time.Time { return time.Date(2026, 11, 30, 3, 0, 0, 0, time.UTC) }
	if stock, err := svc.GroceryPantry(ctx, testHousehold); err != nil || stock.Has(sour.IngredientID) || !stock.Has(butter.IngredientID) {
		t.Errorf("GroceryPantry doesn't date by UTC's today: %v", err)
	}
}

// A fresh item of the same ingredient still counts when another one expired:
// the list then has it, and says nothing about the old one.
func TestGroceryPantryKeepsAFreshItemBesideAnExpiredOne(t *testing.T) {
	svc, _, _ := newTestService(t, "Sour Cream")
	ctx := context.Background()
	fresh := mustAdd(t, svc, testHousehold, AddInput{Name: "Sour Cream", Quantity: "8", Unit: "oz", ExpiresOn: "2026-12-10"})
	// A second item for the same ingredient, under another name it counts as.
	old := mustAdd(t, svc, testHousehold, AddInput{Name: "Crema", Quantity: "4", Unit: "oz", ExpiresOn: "2026-11-01"})
	if _, err := svc.Update(ctx, member(testHousehold), old.ID, UpdateInput{AlsoCountsAs: &[]string{"Sour Cream"}}); err != nil {
		t.Fatal(err)
	}
	stock, err := svc.GroceryPantryOn(ctx, testHousehold, "2026-11-30")
	if err != nil {
		t.Fatal(err)
	}
	if !stock.Has(fresh.IngredientID) {
		t.Fatal("the fresh sour cream doesn't count")
	}
	if got, ok := stock.OnHand(fresh.IngredientID); !ok || got.Quantity.String() != "8" {
		t.Errorf("on hand = %+v, %v; want only the fresh 8 oz", got, ok)
	}
	q := ingredients.NewQuantity(1, 2)
	list, err := grocery.Aggregate([]grocery.RecipeSelection{{
		RecipeID: "r1", RecipeName: "Tacos", RecipeServings: 2, TargetServings: 2,
		Lines: []grocery.Line{{IngredientKey: fresh.IngredientID, Name: "Sour Cream", Quantity: &q, UnitCode: "cup"}},
	}}, stock)
	if err != nil {
		t.Fatal(err)
	}
	if item := list.Items[0]; item.Status != grocery.StatusInPantry || item.Expired != nil {
		t.Errorf("sour cream = %s expired %+v; want in the pantry", item.Status, item.Expired)
	}
}

func TestExpired(t *testing.T) {
	for _, tc := range []struct {
		expiresOn string
		want      bool
	}{
		{"", false}, {"2026-11-29", true}, {"2026-11-30", false}, {"2026-12-01", false}, {"2025-12-31", true},
	} {
		if got := Expired(Item{ExpiresOn: tc.expiresOn}, "2026-11-30"); got != tc.want {
			t.Errorf("Expired(%q) = %v, want %v", tc.expiresOn, got, tc.want)
		}
	}
	if Expired(Item{ExpiresOn: "2026-11-01"}, "") {
		t.Error("no today expires everything")
	}
}
