package recommendations

import (
	"context"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// Pantry item IDs for "Use these ingredients" (made up).
const (
	pAsparagus = "66e5a1f2c3b4a5d6e7f84001"
	pSourCream = "66e5a1f2c3b4a5d6e7f84002" // expired yesterday
	pLowRice   = "66e5a1f2c3b4a5d6e7f84003" // running low, not In Stock
	pChives    = "66e5a1f2c3b4a5d6e7f84004"
	pUnknown   = "66e5a1f2c3b4a5d6e7f84fff"
	rRisotto   = "66e5a1f2c3b4a5d6e7f8100d"
)

// fakePantry lists a household's pantry items by status.
type fakePantry struct {
	mu    sync.Mutex
	items map[string][]pantry.Item
}

func (f *fakePantry) List(_ context.Context, householdID string, q pantry.ListQuery) ([]pantry.Item, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	var out []pantry.Item
	for _, it := range f.items[householdID] {
		if q.Status == "" || string(it.Status) == q.Status {
			out = append(out, it)
		}
	}
	return out, nil
}

func (f *fakePantry) update(householdID, id string, change func(*pantry.Item)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for i := range f.items[householdID] {
		if f.items[householdID][i].ID == id {
			change(&f.items[householdID][i])
		}
	}
}

// memoryUseIngredients is an in-memory UseIngredientStore.
type memoryUseIngredients struct {
	mu    sync.Mutex
	lists map[string][]string
}

func (m *memoryUseIngredients) GetUseIngredients(_ context.Context, householdID, week string) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return slices.Clone(m.lists[householdID+"/"+week]), nil
}

func (m *memoryUseIngredients) SaveUseIngredients(_ context.Context, householdID, week string, ids []string, _ string, _ time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(ids) == 0 {
		delete(m.lists, householdID+"/"+week)
		return nil
	}
	m.lists[householdID+"/"+week] = slices.Clone(ids)
	return nil
}

func (m *memoryUseIngredients) DeleteUseIngredients(_ context.Context, householdID, week string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.lists, householdID+"/"+week)
	return nil
}

// useEnv is the test environment with a pantry and a list store. testNow is
// 2026-09-15 in the household's time zone.
func useEnv(t *testing.T) (http.Handler, *testEnv, *fakePantry, *memoryUseIngredients) {
	t.Helper()
	router, env := newTestRouter(t)
	p := &fakePantry{items: map[string][]pantry.Item{hhA: {
		{ID: pAsparagus, HouseholdID: hhA, DisplayName: "Asparagus", Category: ingredients.CategoryProduce, Quantity: "1", Unit: "lb", Status: pantry.StatusInStock, ExpiresOn: "2026-09-15"},
		{ID: pSourCream, HouseholdID: hhA, DisplayName: "Sour Cream", Category: ingredients.CategoryDairyEggs, Status: pantry.StatusInStock, ExpiresOn: "2026-09-14"},
		{ID: pLowRice, HouseholdID: hhA, DisplayName: "Rice", Category: ingredients.CategoryPantry, Status: pantry.StatusLow},
		{ID: pChives, HouseholdID: hhA, DisplayName: "Chives", Category: ingredients.CategoryProduce, Status: pantry.StatusInStock},
	}}}
	store := &memoryUseIngredients{lists: map[string][]string{}}
	env.svc.pantry, env.svc.useIngredients = p, store
	return router, env, p, store
}

func useIDs(t *testing.T, body UseIngredientsResponse) []string {
	t.Helper()
	ids := []string{}
	for _, it := range body.Items {
		ids = append(ids, it.PantryItemID)
	}
	return ids
}

func TestUseIngredientsPermissions(t *testing.T) {
	router, _, _, _ := useEnv(t)
	path := "/weeks/" + testWeek + "/use-ingredients"
	for _, tt := range []struct {
		method, body, user string
		status             int
		code               string
	}{
		{http.MethodGet, "", userView, http.StatusOK, ""},
		{http.MethodGet, "", "", http.StatusUnauthorized, "unauthenticated"},
		{http.MethodGet, "", userAlan, http.StatusNotFound, "not_found"},
		{http.MethodPut, `{"pantryItemIds":[]}`, userView, http.StatusForbidden, "forbidden"},
		{http.MethodDelete, "", userView, http.StatusForbidden, "forbidden"},
		{http.MethodPut, `{"pantryItemIds":[]}`, userAda, http.StatusOK, ""},
		{http.MethodDelete, "", userAda, http.StatusNoContent, ""},
	} {
		t.Run(tt.method+" as "+tt.user, func(t *testing.T) {
			wantStatus(t, do(t, router, tt.method, path, tt.body, tt.user), tt.status, tt.code)
		})
	}
}

func TestUseIngredientsValidation(t *testing.T) {
	router, _, _, store := useEnv(t)
	path := "/weeks/" + testWeek + "/use-ingredients"
	var eleven []string
	for i := range 11 {
		eleven = append(eleven, fmt.Sprintf("%q", fmt.Sprintf("66e5a1f2c3b4a5d6e7f85%03x", i)))
	}
	rec := do(t, router, http.MethodPut, path, `{"pantryItemIds":[`+strings.Join(eleven, ",")+`]}`, userAda)
	wantStatus(t, rec, http.StatusBadRequest, "validation_failed")
	if !strings.Contains(rec.Body.String(), "Choose up to 10 ingredients.") {
		t.Errorf("body = %s, want a plain message", rec.Body.String())
	}
	// Ten, with a repeat, is fine.
	ten := append(slices.Clone(eleven[:9]), eleven[0], eleven[9])
	wantStatus(t, do(t, router, http.MethodPut, path, `{"pantryItemIds":[`+strings.Join(ten, ",")+`]}`, userAda), http.StatusOK, "")
	wantStatus(t, do(t, router, http.MethodPut, path, `{}`, userAda), http.StatusBadRequest, "validation_failed")
	wantStatus(t, do(t, router, http.MethodPut, path, `{"pantryItemIds":"x"}`, userAda), http.StatusBadRequest, "invalid_request")
	wantStatus(t, do(t, router, http.MethodPut, "/weeks/2026-W99/use-ingredients", `{"pantryItemIds":[]}`, userAda), http.StatusBadRequest, "validation_failed")
	wantStatus(t, do(t, router, http.MethodGet, "/weeks/nope/use-ingredients", "", userAda), http.StatusBadRequest, "validation_failed")
	if len(store.lists) != 0 {
		t.Errorf("stored = %v, want nothing (none of the ids are in the pantry)", store.lists)
	}
}

func TestUseIngredientsKeepsOnlyInStockItems(t *testing.T) {
	router, _, p, store := useEnv(t)
	path := "/weeks/" + testWeek + "/use-ingredients"

	// Unknown, expired, and low items are dropped silently; order is kept.
	rec := do(t, router, http.MethodPut, path, fmt.Sprintf(`{"pantryItemIds":[%q,%q,%q,%q,%q]}`, pChives, pSourCream, pLowRice, pUnknown, pAsparagus), userAda)
	wantStatus(t, rec, http.StatusOK, "")
	body := decodeBody[UseIngredientsResponse](t, rec)
	if got := useIDs(t, body); !slices.Equal(got, []string{pChives, pAsparagus}) {
		t.Fatalf("items = %v, want chives then asparagus", got)
	}
	if got := store.lists[hhA+"/"+testWeek]; !slices.Equal(got, []string{pChives, pAsparagus}) {
		t.Errorf("stored = %v, want only the valid ids", got)
	}
	if a := body.Items[1]; a.Name != "Asparagus" || a.Quantity != "1" || a.Unit != "lb" {
		t.Errorf("asparagus = %+v", a)
	}
	if c := body.Items[0]; c.Quantity != "" || c.Unit != "" {
		t.Errorf("chives = %+v, want no amount", c)
	}

	// The amount is read from the pantry now, so an edit shows.
	p.update(hhA, pAsparagus, func(it *pantry.Item) { it.Quantity, it.Unit = "8", "oz" })
	rec = do(t, router, http.MethodGet, path, "", userView)
	wantStatus(t, rec, http.StatusOK, "")
	body = decodeBody[UseIngredientsResponse](t, rec)
	if len(body.Items) != 2 || body.Items[1].Quantity != "8" || body.Items[1].Unit != "oz" {
		t.Fatalf("items = %+v, want the edited amount", body.Items)
	}

	// Once its date passes it drops out, but stays stored.
	p.update(hhA, pAsparagus, func(it *pantry.Item) { it.ExpiresOn = "2026-09-14" })
	body = decodeBody[UseIngredientsResponse](t, do(t, router, http.MethodGet, path, "", userView))
	if got := useIDs(t, body); !slices.Equal(got, []string{pChives}) {
		t.Errorf("items = %v, want only the chives", got)
	}

	// Another week has its own list.
	body = decodeBody[UseIngredientsResponse](t, do(t, router, http.MethodGet, "/weeks/2026-W39/use-ingredients", "", userView))
	if body.Items == nil || len(body.Items) != 0 {
		t.Errorf("next week = %+v, want an empty list", body.Items)
	}

	// [] clears.
	rec = do(t, router, http.MethodPut, path, `{"pantryItemIds":[]}`, userAda)
	wantStatus(t, rec, http.StatusOK, "")
	if body := decodeBody[UseIngredientsResponse](t, rec); body.Items == nil || len(body.Items) != 0 {
		t.Errorf("items = %+v, want []", body.Items)
	}
	if _, ok := store.lists[hhA+"/"+testWeek]; ok {
		t.Errorf("stored = %v, want it cleared", store.lists)
	}
}

// The list and the week context are separate: changing or clearing either
// leaves the other alone.
func TestUseIngredientsIndependentOfWeekContext(t *testing.T) {
	router, env, _, store := useEnv(t)
	path := "/weeks/" + testWeek + "/use-ingredients"
	wantStatus(t, do(t, router, http.MethodPut, path, fmt.Sprintf(`{"pantryItemIds":[%q]}`, pAsparagus), userAda), http.StatusOK, "")
	if _, err := env.store.GetWeekContext(context.Background(), hhA, testWeek); err == nil {
		t.Error("saving the list created a week context")
	}
	wantStatus(t, do(t, router, http.MethodPut, "/weeks/"+testWeek+"/context", `{"busy":true}`, userAda), http.StatusOK, "")
	wantStatus(t, do(t, router, http.MethodDelete, "/weeks/"+testWeek+"/context", "", userAda), http.StatusNoContent, "")
	body := decodeBody[UseIngredientsResponse](t, do(t, router, http.MethodGet, path, "", userAda))
	if len(body.Items) != 1 || body.Items[0].PantryItemID != pAsparagus {
		t.Fatalf("items = %+v, want the asparagus kept through the context changes", body.Items)
	}

	wantStatus(t, do(t, router, http.MethodPut, "/weeks/"+testWeek+"/context", `{"busy":true}`, userAda), http.StatusOK, "")
	wantStatus(t, do(t, router, http.MethodDelete, path, "", userAda), http.StatusNoContent, "")
	if len(store.lists) != 0 {
		t.Errorf("stored = %v, want cleared", store.lists)
	}
	if c, err := env.store.GetWeekContext(context.Background(), hhA, testWeek); err != nil || !c.Busy {
		t.Errorf("context = %+v, %v; want it kept busy", c, err)
	}
	// Clearing an empty list is fine.
	wantStatus(t, do(t, router, http.MethodDelete, path, "", userAda), http.StatusNoContent, "")
}

// Generating the week reads the list: the meal using the asparagus says so
// first.
func TestGenerateUsesChosenIngredients(t *testing.T) {
	router, env, _, _ := useEnv(t)
	risotto := recipes.Recipe{
		ID: rRisotto, HouseholdID: hhA, Name: "Asparagus Risotto", Servings: []int{2, 4}, PrepMinutes: 10, TotalMinutes: 35,
		Cuisines: []string{"Italian"}, Ingredients: line("Asparagus", "Arborio", "Parmesan Cheese"),
	}
	env.recipes.list = append(env.recipes.list, risotto)

	reasonFor := func(slots []SlotJSON) (string, bool) {
		for _, s := range slots {
			if s.Recipe.ID == rRisotto {
				if len(s.Reasons) == 0 {
					return "", true
				}
				return s.Reasons[0].Code + ": " + s.Reasons[0].Text, true
			}
		}
		return "", false
	}
	rec := do(t, router, http.MethodPost, "/weeks/"+testWeek+"/generate", "", userAda)
	wantStatus(t, rec, http.StatusCreated, "")
	if first, _ := reasonFor(decodeBody[ProposalResponse](t, rec).Slots); strings.HasPrefix(first, "useIngredient") {
		t.Fatalf("first reason = %q before choosing anything", first)
	}

	wantStatus(t, do(t, router, http.MethodPut, "/weeks/"+testWeek+"/use-ingredients", fmt.Sprintf(`{"pantryItemIds":[%q]}`, pAsparagus), userAda), http.StatusOK, "")
	rec = do(t, router, http.MethodPost, "/weeks/"+testWeek+"/generate", `{"avoidPrevious":false}`, userAda)
	wantStatus(t, rec, http.StatusCreated, "")
	proposal := decodeBody[ProposalResponse](t, rec)
	first, picked := reasonFor(proposal.Slots)
	if !picked || first != "useIngredient: Uses your asparagus" {
		t.Fatalf("risotto picked = %v, first reason = %q; want \"Uses your asparagus\" first", picked, first)
	}
	for _, s := range proposal.Slots {
		if s.Recipe.ID == rRisotto && (s.Signals["chosen"] != 1 || s.Signals["pantry"] != 0) {
			t.Errorf("signals = %v, want chosen 1 and no pantry credit", s.Signals)
		}
	}
}

func TestWithChosenMarksAndAddsItems(t *testing.T) {
	onHand := []autopilot.OnHand{{Name: "asparagus", Weight: 0.7, Label: "your asparagus"}, {Name: "ground pork", Weight: 1}}
	chosen := []UseIngredient{
		{PantryItemID: pAsparagus, item: pantry.Item{ID: pAsparagus, DisplayName: "Asparagus"}},
		{PantryItemID: pChives, item: pantry.Item{ID: pChives, DisplayName: "Smoked Paprika", Category: ingredients.CategorySpices}},
	}
	got := withChosen(onHand, chosen, nil, 2)
	if len(got) != 3 || !got[0].Chosen || got[0].ChosenName != "asparagus" || got[0].Weight != 0.7 || got[1].Chosen {
		t.Fatalf("on hand = %+v", got)
	}
	if !got[2].Chosen || got[2].Name != "smoked paprika" || got[2].ChosenName != "smoked paprika" || got[2].Weight != 0 {
		t.Errorf("added = %+v, want the spice added as chosen", got[2])
	}
	if onHand[0].Chosen {
		t.Error("withChosen changed its input")
	}
}

// A recipe needing more than the pantry has, in a unit that converts, is
// listed; one that fits, or whose amount can't be compared, isn't.
func TestNeedsMoreComparesAmounts(t *testing.T) {
	asparagus := pantry.Item{ID: pAsparagus, DisplayName: "Asparagus", Category: ingredients.CategoryProduce, Quantity: "1", Unit: "lb"}
	recipe := func(id string, amounts ...recipes.Amount) catalogRecipe {
		return catalogRecipe{recipe: recipes.Recipe{ID: id, Ingredients: []recipes.RecipeIngredient{
			{Name: "Penne"}, {Name: "Asparagus Spears", Amounts: amounts},
		}}}
	}
	catalog := []catalogRecipe{
		recipe("fits", recipes.Amount{Servings: 2, Quantity: "8", Unit: "oz"}, recipes.Amount{Servings: 4, Quantity: "32", Unit: "oz"}),
		recipe("too-much", recipes.Amount{Servings: 2, Quantity: "2", Unit: "lb"}),
		recipe("exactly", recipes.Amount{Servings: 2, Quantity: "16", Unit: "oz"}),
		recipe("no-amount", recipes.Amount{Servings: 2}),
		recipe("no-sizes"),
		{recipe: recipes.Recipe{ID: "no-asparagus", Ingredients: []recipes.RecipeIngredient{{Name: "Penne", Amounts: []recipes.Amount{{Servings: 2, Quantity: "5", Unit: "lb"}}}}}},
	}
	if got := needsMore(asparagus, catalog, 2); !slices.Equal(got, []string{"too-much"}) {
		t.Errorf("needs more for 2 = %v, want [too-much]", got)
	}
	// For 4 the larger size is cooked: 32 oz is more than a pound.
	if got := needsMore(asparagus, catalog, 4); !slices.Equal(got, []string{"fits", "too-much"}) {
		t.Errorf("needs more for 4 = %v, want [fits too-much]", got)
	}
	asparagus.Quantity = ""
	if got := needsMore(asparagus, catalog, 2); got != nil {
		t.Errorf("needs more with no pantry amount = %v, want none", got)
	}
}

func TestUseIngredientsFromKeepsOrderAndRule(t *testing.T) {
	items := []pantry.Item{
		{ID: "a", DisplayName: "Asparagus", Status: pantry.StatusInStock},
		{ID: "b", DisplayName: "Basil", Status: pantry.StatusInStock, ExpiresOn: "2026-09-15"},
		{ID: "c", DisplayName: "Cream", Status: pantry.StatusInStock, ExpiresOn: "2026-09-14"},
		{ID: "d", DisplayName: "Dill", Status: pantry.StatusOut},
	}
	got := useIngredientsFrom(items, []string{"d", "b", "c", "x", "a"}, "2026-09-15")
	var ids []string
	for _, it := range got {
		ids = append(ids, it.PantryItemID)
	}
	if !slices.Equal(ids, []string{"b", "a"}) {
		t.Errorf("ids = %v, want [b a]: in stock, dated today or later, in the order chosen", ids)
	}
}
