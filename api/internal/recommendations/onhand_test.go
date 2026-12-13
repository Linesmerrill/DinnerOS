package recommendations

import (
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// What the household has on hand, weighted for Autopilot: frozen meat and
// produce first, staples and spices left out.
func TestOnHandFromThePantry(t *testing.T) {
	now := time.Date(2026, 9, 30, 12, 0, 0, 0, time.UTC)
	items := []pantry.Item{
		{DisplayName: "Ground Pork", Category: ingredients.CategoryMeatSeafood, Storage: pantry.StorageFreezer, Quantity: "10", Unit: "oz"},
		{DisplayName: "Poblano Pepper", Category: ingredients.CategoryProduce, Quantity: "4", Unit: "count"},
		{DisplayName: "Sour Cream", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-10-02"},
		{DisplayName: "Black Beans", Category: ingredients.CategoryPantry},
		{DisplayName: "Olive Oil", Category: ingredients.CategoryPantry, IsStaple: true},
		{DisplayName: "Chili Powder", Category: ingredients.CategorySpices},
	}
	got := map[string][2]any{}
	for _, h := range onHandFrom(items, now) {
		got[h.Name] = [2]any{h.Weight, h.Label}
	}
	want := map[string][2]any{
		"ground pork":    {1.0, "your frozen ground pork"},
		"poblano pepper": {0.7, "your poblano peppers"},
		"sour cream":     {0.8, "your sour cream"},
		"black beans":    {0.2, "your black beans"},
	}
	if len(got) != len(want) {
		t.Fatalf("on hand = %v, want %v", got, want)
	}
	for name, w := range want {
		g, ok := got[name]
		if !ok || g[1] != w[1] || g[0].(float64) < w[0].(float64)-0.001 || g[0].(float64) > w[0].(float64)+0.001 {
			t.Errorf("%s = %v, want %v", name, g, w)
		}
	}
}

func onHandNames(items []pantry.Item, now time.Time) map[string]float64 {
	got := map[string]float64{}
	for _, h := range onHandFrom(items, now) {
		got[h.Name] = h.Weight
	}
	return got
}

// An item past its date is not on hand, whether the date is an expiry or a
// best-by date; a date of today or soon still counts, and soon counts more.
func TestOnHandSkipsExpiredItems(t *testing.T) {
	now := time.Date(2026, 9, 30, 12, 0, 0, 0, time.UTC)
	items := []pantry.Item{
		{DisplayName: "Old Yogurt", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-08-26"},
		{DisplayName: "Yesterday Cream", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-09-29"},
		{DisplayName: "Old Frozen Peas", Category: ingredients.CategoryProduce, Storage: pantry.StorageFreezer, ExpiresOn: "2026-09-01"},
		{DisplayName: "Old Leftover Rice", Category: ingredients.CategoryPantry, StoredOn: "2026-09-01", ExpiresOn: "2026-09-10"},
		{DisplayName: "Soon Milk", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-10-02"},
		{DisplayName: "Today Cheese", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-09-30"},
		{DisplayName: "Later Butter", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-11-30"},
	}
	got := onHandNames(items, now)
	for _, name := range []string{"old yogurt", "yesterday cream", "old frozen peas", "old leftover rice"} {
		if _, ok := got[name]; ok {
			t.Errorf("%s is on hand, want it dropped", name)
		}
	}
	for name, want := range map[string]float64{"soon milk": 0.8, "today cheese": 0.8, "later butter": 0.5} {
		g, ok := got[name]
		if !ok || g < want-0.001 || g > want+0.001 {
			t.Errorf("%s weight = %v (on hand %v), want %v", name, g, ok, want)
		}
	}
}

// Today is the household's day, not UTC's: late evening in Denver is already
// the next day in UTC.
func TestOnHandUsesTheHouseholdsDay(t *testing.T) {
	denver := householdLocation("America/Denver")
	now := time.Date(2026, 10, 1, 3, 0, 0, 0, time.UTC).In(denver) // Sept 30, 9 pm
	got := onHandNames([]pantry.Item{{DisplayName: "Milk", Category: ingredients.CategoryDairyEggs, ExpiresOn: "2026-09-30"}}, now)
	if _, ok := got["milk"]; !ok {
		t.Errorf("milk dated today is not on hand: %v", got)
	}
}

// An expired item never reaches a suggested meal's reasons, and the same item
// not yet expired does (so the test would catch a leak).
func TestGenerateNeverNamesExpiredItem(t *testing.T) {
	router, env, p, _ := useEnv(t)
	env.recipes.list = append(env.recipes.list, recipes.Recipe{
		ID: rRisotto, HouseholdID: hhA, Name: "Creamy Pasta", Servings: []int{2, 4}, PrepMinutes: 10, TotalMinutes: 35,
		Cuisines: []string{"Italian"}, Ingredients: line("Sour Cream", "Penne", "Parmesan Cheese"),
	})
	// The fixture's sour cream expired yesterday.
	namesSourCream := func() bool {
		rec := do(t, router, http.MethodPost, "/weeks/"+testWeek+"/generate", `{"avoidPrevious":false}`, userAda)
		wantStatus(t, rec, http.StatusCreated, "")
		found := false
		for _, s := range decodeBody[ProposalResponse](t, rec).Slots {
			for _, r := range s.Reasons {
				if strings.Contains(strings.ToLower(r.Text), "sour cream") {
					found = true
				}
			}
		}
		return found
	}
	if namesSourCream() {
		t.Fatal("a reason names the expired sour cream")
	}
	p.update(hhA, pSourCream, func(it *pantry.Item) { it.ExpiresOn = "2026-09-20" })
	if !namesSourCream() {
		t.Fatal("no reason names sour cream that is still good; the test can't tell a leak")
	}
}
