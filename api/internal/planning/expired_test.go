package planning

import (
	"context"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
)

// datedPantry is a DatedPantrySource that records the date it was asked for.
type datedPantry struct {
	fakePantry
	days []string
}

func (d *datedPantry) GroceryPantryOn(_ context.Context, householdID, today string) (grocery.PantryStock, error) {
	d.days = append(d.days, today)
	return d.fakePantry.GroceryPantry(context.Background(), householdID)
}

// Sour cream that expired counts as none at home, so the list buys it and
// says why (Merrill's 1.0 report). The pantry decides what expired by the
// household's own today, not UTC's.
func TestGroceryListSaysWhyAnExpiredItemIsBought(t *testing.T) {
	ctx := context.Background()
	pantry := &datedPantry{fakePantry: fakePantry{stock: grocery.PantryStock{
		InStock:    map[string]bool{ingOliveOil: true},
		OutOfStock: map[string]bool{ingSourCream: true, ingGarlic: true},
		Expired: map[string]grocery.Expired{
			ingSourCream: {Name: "Sour Cream"},
			ingGarlic:    {Name: "Garlic", BestBy: true},
		},
	}}}
	svc, _ := newTestService(t, newMemoryStore())
	// 03:00 UTC on the 16th is still the 15th in Denver.
	svc.now = func() time.Time { return time.Date(2026, 9, 16, 3, 0, 0, 0, time.UTC) }
	svc.WithPantry(pantry)
	svc.WithFreezer(nil, fakeHouseholds{hh: households.Household{TimeZone: "America/Denver"}}, nil)
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeTacos, Servings: 2})
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeSoup, Servings: 2})

	g, err := svc.GroceryList(ctx, hhAda, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	if len(pantry.days) != 1 || pantry.days[0] != "2026-09-15" {
		t.Errorf("pantry dated %v, want the household's 2026-09-15", pantry.days)
	}
	notes := map[string]string{}
	statuses := map[string]grocery.Status{}
	for _, c := range newGroceryListResponse(g).Categories {
		for _, item := range c.Items {
			notes[item.Name], statuses[item.Name] = item.OnHandText, item.Status
		}
	}
	if statuses["Sour Cream"] != grocery.StatusToBuy || notes["Sour Cream"] != "Your sour cream expired." {
		t.Errorf("sour cream = %s %q, want toBuy with “Your sour cream expired.”", statuses["Sour Cream"], notes["Sour Cream"])
	}
	if statuses["Garlic"] != grocery.StatusToBuy || notes["Garlic"] != "Your garlic is past its best-by date." {
		t.Errorf("garlic = %s %q, want toBuy past its best-by date", statuses["Garlic"], notes["Garlic"])
	}
	if statuses["Olive Oil"] != grocery.StatusInPantry || notes["Olive Oil"] != "" {
		t.Errorf("olive oil = %s %q, want in the pantry with no note", statuses["Olive Oil"], notes["Olive Oil"])
	}

	// Without a household to read, the pantry dates by UTC.
	plain, _ := newTestService(t, newMemoryStore())
	plain.now = svc.now
	plain.WithPantry(pantry)
	mustAdd(t, plain, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeTacos, Servings: 2})
	if _, err := plain.GroceryList(ctx, hhAda, testWeek); err != nil || pantry.days[len(pantry.days)-1] != "2026-09-16" {
		t.Errorf("pantry dated %v, %v; want UTC's 2026-09-16", pantry.days, err)
	}
}

func TestExpiredText(t *testing.T) {
	for _, tc := range []struct {
		in   grocery.Expired
		want string
	}{
		{grocery.Expired{Name: "Sour Cream"}, "Your sour cream expired."},
		{grocery.Expired{Name: "Greek Yogurt", BestBy: true}, "Your Greek yogurt is past its best-by date."},
		{grocery.Expired{Name: "Heavy Cream"}, "Your heavy cream expired."},
		{grocery.Expired{}, "Your pantry item expired."},
	} {
		if got := ExpiredText(tc.in); got != tc.want {
			t.Errorf("ExpiredText(%+v) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
