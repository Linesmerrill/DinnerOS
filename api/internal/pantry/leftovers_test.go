package pantry

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// memoryLeftoverStore is an in-memory LeftoverStore with MongoStore's
// contract (runLeftoverStoreContract).
type memoryLeftoverStore struct {
	mu   sync.Mutex
	rows []LeftoverPreference
}

func (m *memoryLeftoverStore) ListLeftoverPreferences(_ context.Context, householdID string) ([]LeftoverPreference, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []LeftoverPreference
	for _, p := range m.rows {
		if p.HouseholdID == householdID {
			out = append(out, p)
		}
	}
	slices.SortFunc(out, func(a, b LeftoverPreference) int { return strings.Compare(a.Key, b.Key) })
	return out, nil
}

func (m *memoryLeftoverStore) PutLeftoverPreference(_ context.Context, p LeftoverPreference) (LeftoverPreference, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	p.UpdatedAt = p.UpdatedAt.UTC().Truncate(time.Millisecond)
	for i, r := range m.rows {
		if r.HouseholdID == p.HouseholdID && r.Key == p.Key {
			m.rows[i] = p
			return p, nil
		}
	}
	m.rows = append(m.rows, p)
	return p, nil
}

func (m *memoryLeftoverStore) DeleteLeftoverPreference(_ context.Context, householdID, key string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	i := slices.IndexFunc(m.rows, func(r LeftoverPreference) bool { return r.HouseholdID == householdID && r.Key == key })
	if i < 0 {
		return ErrNotFound
	}
	m.rows = slices.Delete(m.rows, i, i+1)
	return nil
}

// fakeRecipeCatalog lists a household's recipes for the one-time check.
type fakeRecipeCatalog []recipes.Recipe

func (f fakeRecipeCatalog) Catalog(context.Context, string) ([]recipes.Recipe, error) { return f, nil }

func recipeUsing(id string, names ...string) recipes.Recipe {
	r := recipes.Recipe{ID: id, Name: id}
	for _, n := range names {
		r.Ingredients = append(r.Ingredients, recipes.RecipeIngredient{Name: n, Amounts: []recipes.Amount{{Servings: 2, Quantity: "1", Unit: "cup"}}})
	}
	return r
}

// The suggestions, one row per rule (Merrill's build 124 list).
func TestSuggestLeftoversRuleTable(t *testing.T) {
	tests := []struct {
		name    string
		units   []string
		recipes int
		want    LeftoverChoice
		reason  LeftoverReason
	}{
		// Cans that can't be sealed again.
		{"Crushed Tomatoes", nil, 3, LeftoversAsk, ReasonCanned},
		{"Diced Tomatoes", nil, 3, LeftoversAsk, ReasonCanned},
		{"Fire-Roasted Tomatoes", nil, 3, LeftoversAsk, ReasonCanned},
		{"Tomato Paste", nil, 3, LeftoversAsk, ReasonCanned},
		{"Tomato Paste in a Tube", nil, 3, LeftoversKeep, ReasonKeeps},
		{"Coconut Milk", nil, 3, LeftoversAsk, ReasonCanned},
		{"Coconut Milk Beverage, carton", nil, 3, LeftoversKeep, ReasonKeeps},
		{"Black Beans", nil, 3, LeftoversAsk, ReasonCanned},
		{"Chickpeas", nil, 3, LeftoversAsk, ReasonCanned},
		{"Dried Black Beans", nil, 3, LeftoversKeep, ReasonKeeps},
		{"Diced Green Chiles", nil, 3, LeftoversAsk, ReasonCanned},
		{"Chipotle Peppers in Adobo", nil, 3, LeftoversAsk, ReasonCanned},
		{"Chicken Broth", []string{"can"}, 3, LeftoversAsk, ReasonCanned},
		{"Chicken Broth", []string{"cup"}, 3, LeftoversKeep, ReasonKeeps},
		{"Canned Corn", nil, 3, LeftoversAsk, ReasonCanned},
		// Staples.
		{"Olive Oil", nil, 1, LeftoversKeep, ReasonStaple},
		{"Rice Vinegar", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Soy Sauce", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Jasmine Rice", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Penne Pasta", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Flour", nil, 1, LeftoversKeep, ReasonStaple},
		{"Baking Powder", nil, 1, LeftoversKeep, ReasonKeeps},
		// Spices and dried herbs.
		{"Smoked Paprika", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Dried Thyme", nil, 1, LeftoversKeep, ReasonKeeps},
		// Frozen, meat, poultry, fish: the freezer.
		{"Frozen Peas", nil, 1, LeftoversKeep, ReasonFreezer},
		{"Chicken Thighs", nil, 1, LeftoversKeep, ReasonFreezer},
		{"Salmon Fillets", nil, 1, LeftoversKeep, ReasonFreezer},
		// Dairy.
		{"Sour Cream", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Cheddar Cheese", nil, 1, LeftoversKeep, ReasonKeeps},
		// Produce that keeps.
		{"Yellow Onion", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Garlic", nil, 1, LeftoversKeep, ReasonKeeps},
		{"Russet Potatoes", nil, 1, LeftoversKeep, ReasonKeeps},
		// One-time items, and everything else.
		{"Green Onions", nil, 1, LeftoversAsk, ReasonOneTime},
		{"Lemongrass", nil, 1, LeftoversAsk, ReasonOneTime},
		{"Lemongrass", nil, 2, LeftoversKeep, ReasonFallback},
		{"Cilantro", nil, 4, LeftoversKeep, ReasonFallback},
		{"Naan", nil, 0, LeftoversKeep, ReasonFallback},
	}
	for _, tt := range tests {
		got := suggestLeftovers(LeftoverFacts{Name: tt.name, Units: tt.units, Recipes: tt.recipes})
		if got.Choice != tt.want || got.Reason != tt.reason || got.Source != SourceSuggested {
			t.Errorf("suggest(%q, units %v, recipes %d) = %+v, want %s (%s)", tt.name, tt.units, tt.recipes, got, tt.want, tt.reason)
		}
	}
}

// Precedence: the item's own choice, then an always-have staple, then the
// household default when it's Ask or Don't keep, then the suggestions.
func TestLeftoverRulesPrecedence(t *testing.T) {
	rows := func(def LeftoverChoice, items map[string]LeftoverChoice) []LeftoverPreference {
		out := []LeftoverPreference{{Key: "", Choice: def}}
		for k, c := range items {
			out = append(out, LeftoverPreference{Key: k, Name: k, Choice: c})
		}
		return out
	}
	tests := []struct {
		name   string
		rules  LeftoverRules
		facts  LeftoverFacts
		want   LeftoverChoice
		source LeftoverSource
	}{
		{"own choice beats a suggestion", NewLeftoverRules(rows(LeftoversKeep, map[string]LeftoverChoice{"crushed tomatoes": LeftoversKeep})),
			LeftoverFacts{Name: "Crushed Tomatoes"}, LeftoversKeep, SourceYours},
		{"own choice beats the household default", NewLeftoverRules(rows(LeftoversDontKeep, map[string]LeftoverChoice{"rice": LeftoversAsk})),
			LeftoverFacts{Name: "Rice"}, LeftoversAsk, SourceYours},
		{"own choice beats a staple", NewLeftoverRules(rows(LeftoversKeep, map[string]LeftoverChoice{"salt": LeftoversDontKeep})),
			LeftoverFacts{Name: "Salt", Staple: true}, LeftoversDontKeep, SourceYours},
		{"an always-have staple beats the household default", NewLeftoverRules(rows(LeftoversDontKeep, nil)),
			LeftoverFacts{Name: "Salt", Staple: true}, LeftoversKeep, SourceSuggested},
		{"household Don't keep applies to every item", NewLeftoverRules(rows(LeftoversDontKeep, nil)),
			LeftoverFacts{Name: "Jasmine Rice"}, LeftoversDontKeep, SourceHousehold},
		{"household Ask applies to every item", NewLeftoverRules(rows(LeftoversAsk, nil)),
			LeftoverFacts{Name: "Chicken Thighs"}, LeftoversAsk, SourceHousehold},
		{"household Keep leaves the suggestions", NewLeftoverRules(rows(LeftoversKeep, nil)),
			LeftoverFacts{Name: "Coconut Milk"}, LeftoversAsk, SourceSuggested},
		{"nothing stored starts at Keep", NewLeftoverRules(nil),
			LeftoverFacts{Name: "Cheddar"}, LeftoversKeep, SourceSuggested},
		{"names match by key", NewLeftoverRules(rows(LeftoversKeep, map[string]LeftoverChoice{"creme fraiche": LeftoversDontKeep})),
			LeftoverFacts{Name: "Crème Fraîche"}, LeftoversDontKeep, SourceYours},
	}
	for _, tt := range tests {
		if got := tt.rules.Decide(tt.facts); got.Choice != tt.want || got.Source != tt.source {
			t.Errorf("%s: Decide = %+v, want %s from %s", tt.name, got, tt.want, tt.source)
		}
	}
	// The suggestions never answer Don't keep, so nothing tosses without the
	// household saying so.
	for _, r := range leftoverRules {
		if r.choice == LeftoversDontKeep {
			t.Errorf("rule %s suggests Don't keep", r.reason)
		}
	}
}

func newLeftoverFixture(t *testing.T, catalog ...recipes.Recipe) (*usageFixture, *memoryLeftoverStore) {
	t.Helper()
	f := newUsageFixture(t)
	store := &memoryLeftoverStore{}
	f.svc.SetLeftovers(store, fakeRecipeCatalog(catalog))
	return f, store
}

func (f *usageFixture) buy(t *testing.T, name, quantity, unit string) Item {
	t.Helper()
	res, err := f.svc.RecordPurchase(f.ctx, f.actor, PurchaseInput{Name: name, Source: PurchaseGroceryList, Quantity: quantity, Unit: unit, ClientPurchaseID: "buy-" + name + f.clock.String()})
	if err != nil {
		t.Fatalf("buy %s: %v", name, err)
	}
	return res.Item
}

func (f *usageFixture) gone(t *testing.T, id string) bool {
	t.Helper()
	_, err := f.store.GetItem(f.ctx, testHousehold, id)
	if err != nil && !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	return errors.Is(err, ErrNotFound)
}

func (f *usageFixture) cookWith(t *testing.T, entryID string, answers map[string]LeftoverOnce) {
	t.Helper()
	_, _, err := f.svc.ApplyCooked(f.ctx, CookedMeal{
		HouseholdID: testHousehold, UserID: testUser, RecipeID: noodlesRecipe, EntryID: entryID, Servings: 2, OccurredAt: *f.clock,
		Leftovers: answers,
	})
	if err != nil {
		t.Fatalf("ApplyCooked(%s) = %v", entryID, err)
	}
}

// Cooking: Don't keep tosses what's left, Keep and an unanswered Ask keep it,
// and the meal's own answer beats both.
func TestCookingTossesWhatTheHouseholdDoesntKeep(t *testing.T) {
	f, _ := newLeftoverFixture(t)
	parmesan := f.buy(t, "Parmesan", "2", "cup")
	butter := f.buy(t, "Butter", "1", "cup")
	f.advance(time.Hour)
	if _, err := f.svc.SetLeftoverChoice(f.ctx, f.actor, "Parmesan", LeftoversDontKeep); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.SetLeftoverChoice(f.ctx, f.actor, "Butter", LeftoversAsk); err != nil {
		t.Fatal(err)
	}
	f.cookWith(t, "e1", nil)
	if !f.gone(t, parmesan.ID) {
		t.Error("Don't keep parmesan is still in the pantry after cooking")
	}
	if f.gone(t, butter.ID) {
		t.Error("an unanswered Ask tossed the butter")
	}

	// The meal's answer: Toss it for the butter.
	f.cookWith(t, "e2", map[string]LeftoverOnce{"butter": OnceToss})
	if !f.gone(t, butter.ID) {
		t.Error("Toss it left the butter in the pantry")
	}

	// Save the rest beats Don't keep for this meal only.
	parmesan = f.buy(t, "Parmesan", "2", "cup")
	f.advance(time.Hour)
	f.cookWith(t, "e3", map[string]LeftoverOnce{"parmesan": OnceKeep})
	if f.gone(t, parmesan.ID) {
		t.Error("Save the rest still tossed the parmesan")
	}
	f.cookWith(t, "e4", nil)
	if !f.gone(t, parmesan.ID) {
		t.Error("the next meal didn't toss the parmesan")
	}
}

// With no choices stored, cooking keeps everything, as before.
func TestCookingKeepsEverythingByDefault(t *testing.T) {
	f, _ := newLeftoverFixture(t)
	parmesan := f.buy(t, "Parmesan", "2", "cup")
	f.advance(time.Hour)
	f.cook(t, "e1", 2)
	if f.gone(t, parmesan.ID) {
		t.Error("cooking tossed parmesan with no choice stored")
	}
}

// "Keep what's left?" from putting the groceries away: Don't keep holds the
// item for this week's meals, then the next meal tosses it and the answer is
// forgotten. Remember this makes it the item's choice.
func TestKeepWhatsLeftAnswers(t *testing.T) {
	r1 := recipeUsing("r1", "Crushed Tomatoes", "Parmesan")
	f, store := newLeftoverFixture(t, r1, recipeUsing("r2", "Parmesan"))
	fixtureRecipes(f)[testHousehold+"/r1"] = r1
	tomatoes := f.buy(t, "Crushed Tomatoes", "28", "oz")
	f.buy(t, "Parmesan", "2", "cup")

	o, err := f.svc.Leftovers(f.ctx, testHousehold, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(o.KeepWhatsLeft) != 1 || o.KeepWhatsLeft[0].Key != "crushed tomatoes" || o.KeepWhatsLeft[0].Choice != LeftoversAsk {
		t.Fatalf("keep what's left = %+v", o.KeepWhatsLeft)
	}

	if _, err := f.svc.AnswerKeepWhatsLeft(f.ctx, f.actor, "Crushed Tomatoes", false, false); err != nil {
		t.Fatal(err)
	}
	o, _ = f.svc.Leftovers(f.ctx, testHousehold, []string{"crushed tomatoes"})
	if len(o.KeepWhatsLeft) != 0 || len(o.Items) != 1 || o.Items[0].Once != OnceToss || o.Items[0].Choice != LeftoversAsk || len(o.Choices) != 0 {
		t.Fatalf("after Don't keep = %+v", o)
	}
	// Held for the week: planning still counts it as at home.
	stock, err := f.svc.GroceryPantry(f.ctx, testHousehold)
	if err != nil {
		t.Fatal(err)
	}
	if !stock.InStock[UnresolvedKeyPrefix+"crushed tomatoes"] {
		t.Errorf("held tomatoes aren't at home: %+v", stock)
	}
	// A meal that uses it tosses the rest and forgets the answer.
	f.advance(time.Hour)
	if _, _, err := f.svc.ApplyCooked(f.ctx, CookedMeal{HouseholdID: testHousehold, UserID: testUser, RecipeID: "r1", EntryID: "e1", Servings: 2, OccurredAt: *f.clock}); err != nil {
		t.Fatal(err)
	}
	if !f.gone(t, tomatoes.ID) {
		t.Error("the held tomatoes weren't tossed after the meal")
	}
	if rows, _ := store.ListLeftoverPreferences(f.ctx, testHousehold); len(rows) != 0 {
		t.Errorf("the one-time answer stayed: %+v", rows)
	}

	// Remember this: the item's choice.
	if _, err := f.svc.AnswerKeepWhatsLeft(f.ctx, f.actor, "Parmesan", true, true); err != nil {
		t.Fatal(err)
	}
	o, _ = f.svc.Leftovers(f.ctx, testHousehold, nil)
	if len(o.Choices) != 1 || o.Choices[0].Key != "parmesan" || o.Choices[0].Choice != LeftoversKeep {
		t.Errorf("remembered choices = %+v", o.Choices)
	}
	// Removing the choice keeps the one-time answer; removing it twice is fine.
	for range 2 {
		if err := f.svc.RemoveLeftoverChoice(f.ctx, f.actor, "Parmesan"); err != nil {
			t.Fatal(err)
		}
	}
	o, _ = f.svc.Leftovers(f.ctx, testHousehold, []string{"Parmesan"})
	if len(o.Choices) != 0 || o.Items[0].Once != OnceKeep {
		t.Errorf("after removing = %+v", o)
	}
}

func fixtureRecipes(f *usageFixture) fakeRecipes { return f.svc.recipes.(fakeRecipes) }

// Planning: Don't keep counts as none at home, even in stock.
func TestPlanningNeverCountsDontKeepAsAtHome(t *testing.T) {
	f, _ := newLeftoverFixture(t)
	f.buy(t, "Parmesan", "2", "cup")
	stock, err := f.svc.GroceryPantry(f.ctx, testHousehold)
	if err != nil {
		t.Fatal(err)
	}
	key := UnresolvedKeyPrefix + "parmesan"
	if !stock.InStock[key] {
		t.Fatalf("parmesan isn't at home before the choice: %+v", stock)
	}
	if _, err := f.svc.SetLeftoverChoice(f.ctx, f.actor, "Parmesan", LeftoversDontKeep); err != nil {
		t.Fatal(err)
	}
	stock, err = f.svc.GroceryPantry(f.ctx, testHousehold)
	if err != nil {
		t.Fatal(err)
	}
	if stock.InStock[key] || !stock.OutOfStock[key] {
		t.Errorf("Don't keep parmesan: in stock %v, out %v", stock.InStock[key], stock.OutOfStock[key])
	}
	if _, ok := stock.Amounts[key]; ok {
		t.Errorf("Don't keep parmesan has an amount at home: %v", stock.Amounts[key])
	}
	// The household default does the same for every item.
	if err := f.svc.RemoveLeftoverChoice(f.ctx, f.actor, "Parmesan"); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.SetLeftoverDefault(f.ctx, f.actor, LeftoversDontKeep); err != nil {
		t.Fatal(err)
	}
	if stock, _ = f.svc.GroceryPantry(f.ctx, testHousehold); stock.InStock[key] {
		t.Error("household Don't keep still counts parmesan")
	}
	// Ask counts it.
	if _, err := f.svc.SetLeftoverDefault(f.ctx, f.actor, LeftoversAsk); err != nil {
		t.Fatal(err)
	}
	if stock, _ = f.svc.GroceryPantry(f.ctx, testHousehold); !stock.InStock[key] {
		t.Error("Ask doesn't count parmesan at home")
	}
}

// The meal's list: what it leaves some of, Ask and Don't keep only.
func TestMealLeftoversListsWhatToDecide(t *testing.T) {
	f, _ := newLeftoverFixture(t)
	parmesan := f.buy(t, "Parmesan", "2", "cup")
	f.buy(t, "Butter", "1", "cup")
	noodles := f.buy(t, "Egg Noodles", "8", "oz") // the meal uses all 8 oz
	f.advance(time.Hour)
	for name, c := range map[string]LeftoverChoice{"Parmesan": LeftoversAsk, "Butter": LeftoversKeep, "Egg Noodles": LeftoversAsk} {
		if _, err := f.svc.SetLeftoverChoice(f.ctx, f.actor, name, c); err != nil {
			t.Fatal(err)
		}
	}
	list, err := f.svc.MealLeftovers(f.ctx, testHousehold, noodlesRecipe, "e1", 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(list) != 1 || list[0].ItemID != parmesan.ID || list[0].Choice != LeftoversAsk || list[0].Source != SourceYours {
		t.Fatalf("meal leftovers = %+v (noodles %s)", list, noodles.ID)
	}
	if _, err := f.svc.SetLeftoverChoice(f.ctx, f.actor, "Parmesan", LeftoversDontKeep); err != nil {
		t.Fatal(err)
	}
	if list, _ = f.svc.MealLeftovers(f.ctx, testHousehold, noodlesRecipe, "e1", 2); len(list) != 1 || list[0].Choice != LeftoversDontKeep {
		t.Errorf("Don't keep parmesan = %+v", list)
	}
	if _, err := f.svc.MealLeftovers(f.ctx, testHousehold, noodlesRecipe, "e1", 0); err == nil {
		t.Error("no servings was accepted")
	}
	if _, err := f.svc.MealLeftovers(f.ctx, testHousehold, "66e5a1f2c3b4a5d6e7f80eff", "e1", 2); !errors.Is(err, ErrNotFound) {
		t.Errorf("unknown recipe error = %v", err)
	}
}

// Writes need pantry.edit and a valid choice.
func TestLeftoverWritesValidate(t *testing.T) {
	f, _ := newLeftoverFixture(t)
	viewer := f.actor
	viewer.Role = households.Role("guest")
	if _, err := f.svc.SetLeftoverChoice(f.ctx, viewer, "Rice", LeftoversKeep); !errors.Is(err, ErrForbidden) {
		t.Errorf("viewer error = %v", err)
	}
	_, err := f.svc.SetLeftoverChoice(f.ctx, f.actor, "Rice", "sometimes")
	wantValidation(t, err, "Keep in Pantry")
	_, err = f.svc.SetLeftoverChoice(f.ctx, f.actor, "  ", LeftoversKeep)
	wantValidation(t, err, "Say which item")
	_, err = f.svc.SetLeftoverDefault(f.ctx, f.actor, "")
	wantValidation(t, err, "Keep in Pantry")
	// Without a store nothing is configured to write to.
	plain := newUsageFixture(t)
	if _, err := plain.svc.SetLeftoverDefault(plain.ctx, plain.actor, LeftoversAsk); err == nil {
		t.Error("a write without a store succeeded")
	}
}

func TestLeftoverHandlersFlow(t *testing.T) {
	f, _ := newLeftoverFixture(t, recipeUsing("r1", "Lemongrass", "Crushed Tomatoes"), recipeUsing("r2", "Crushed Tomatoes"))
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler(HandlerOptions{Service: f.svc, Authorizer: testAuthorizer, Tokens: fakeTokens{}}).Mount)
	srv := &pantryTestServer{router: r, catalog: f.catalog}
	base := pantryPath(hhAda) + "/leftovers"

	rec := srv.do(t, http.MethodGet, base, "", userViewer)
	wantStatus(t, rec, http.StatusOK)
	got := decodeBody[LeftoversResponse](t, rec)
	byKey := map[string]LeftoverItemResponse{}
	for _, it := range got.Items {
		byKey[it.Key] = it
	}
	if got.Default != LeftoversKeep || len(got.Choices) != 0 || byKey["lemongrass"].Choice != LeftoversAsk ||
		byKey["crushed tomatoes"].Choice != LeftoversAsk || byKey["crushed tomatoes"].Source != SourceSuggested || byKey["lemongrass"].Once != nil {
		t.Fatalf("leftovers = %s", rec.Body.String())
	}

	rec = srv.do(t, http.MethodPut, base, `{"default":"ask"}`, userViewer)
	wantStatus(t, rec, http.StatusForbidden)
	rec = srv.do(t, http.MethodPut, base, `{"default":"dont_keep"}`, userAda)
	wantStatus(t, rec, http.StatusOK)
	if got := decodeBody[LeftoversResponse](t, rec); got.Default != LeftoversDontKeep {
		t.Errorf("default = %s", rec.Body.String())
	}
	rec = srv.do(t, http.MethodPut, base, `{"default":"maybe"}`, userAda)
	wantError(t, rec, http.StatusBadRequest, "validation_failed")

	rec = srv.do(t, http.MethodPut, base+"/items", `{"name":"Crushed Tomatoes","choice":"keep"}`, userAda)
	wantStatus(t, rec, http.StatusOK)
	if c := decodeBody[LeftoverChoiceResponse](t, rec); c.Key != "crushed tomatoes" || c.Name != "Crushed Tomatoes" || c.Choice != LeftoversKeep {
		t.Errorf("choice = %s", rec.Body.String())
	}
	rec = srv.do(t, http.MethodGet, base+"?name=Crushed+Tomatoes&name=Rice", "", userViewer)
	wantStatus(t, rec, http.StatusOK)
	got = decodeBody[LeftoversResponse](t, rec)
	if len(got.Items) != 2 || got.Items[0].Choice != LeftoversKeep || got.Items[0].Source != SourceYours ||
		got.Items[1].Choice != LeftoversDontKeep || got.Items[1].Source != SourceHousehold || len(got.Choices) != 1 {
		t.Errorf("by name = %s", rec.Body.String())
	}

	rec = srv.do(t, http.MethodDelete, base+"/items", `{"name":"crushed tomatoes"}`, userAda)
	wantStatus(t, rec, http.StatusNoContent)
	if got := decodeBody[LeftoversResponse](t, srv.do(t, http.MethodGet, base, "", userViewer)); len(got.Choices) != 0 {
		t.Errorf("after delete = %+v", got.Choices)
	}

	rec = srv.do(t, http.MethodPost, base+"/answers", `{"name":"Lemongrass","keep":false,"remember":true}`, userAda)
	wantStatus(t, rec, http.StatusOK)
	got = decodeBody[LeftoversResponse](t, rec)
	if len(got.Choices) != 1 || got.Choices[0].Choice != LeftoversDontKeep {
		t.Errorf("answer = %s", rec.Body.String())
	}

	rec = srv.do(t, http.MethodGet, base+"/meal?recipeId="+noodlesRecipe+"&entryId=e1&servings=2", "", userViewer)
	wantStatus(t, rec, http.StatusOK)
	if strings.TrimSpace(rec.Body.String()) != `{"items":[]}` {
		t.Errorf("meal with an empty pantry = %s", rec.Body.String())
	}
	rec = srv.do(t, http.MethodGet, base+"/meal?recipeId="+noodlesRecipe, "", userViewer)
	wantError(t, rec, http.StatusBadRequest, "validation_failed")
}

// The cooked event carries the answers to the pantry.
func TestCookedEventCarriesLeftoverAnswers(t *testing.T) {
	f, _ := newLeftoverFixture(t)
	parmesan := f.buy(t, "Parmesan", "2", "cup")
	f.advance(time.Hour)
	answers := events.CookedLeftovers{"Parmesan": "toss", "butter": "maybe"}
	f.svc.CookedListener().EventsStored(f.ctx, []events.Event{{
		Type: events.TypeRecipeCooked, HouseholdID: testHousehold, UserID: testUser, RecipeID: noodlesRecipe, OccurredAt: *f.clock,
		Payload: events.RecipeCooked{EntryID: "e1", Servings: 2, Leftovers: &answers},
	}})
	if !f.gone(t, parmesan.ID) {
		t.Error("the event's Toss it didn't toss the parmesan")
	}
	if got := cookedLeftovers(&answers); len(got) != 1 || got["parmesan"] != OnceToss {
		t.Errorf("cookedLeftovers = %v", got)
	}
	if cookedLeftovers(nil) != nil {
		t.Error("no answers made a map")
	}
}

func runLeftoverStoreContract(t *testing.T, s LeftoverStore) {
	t.Helper()
	ctx := context.Background()
	at := testNow.Truncate(time.Millisecond)
	if rows, err := s.ListLeftoverPreferences(ctx, testHousehold); err != nil || len(rows) != 0 {
		t.Fatalf("empty list = %+v, %v", rows, err)
	}
	for _, p := range []LeftoverPreference{
		{HouseholdID: testHousehold, Choice: LeftoversAsk, UpdatedBy: testUser, UpdatedAt: at},
		{HouseholdID: testHousehold, Key: "rice", Name: "Rice", Choice: LeftoversKeep, UpdatedBy: testUser, UpdatedAt: at},
		{HouseholdID: testHousehold, Key: "crushed tomatoes", Name: "Crushed Tomatoes", Once: OnceToss, UpdatedAt: at},
		{HouseholdID: otherHousehold, Key: "rice", Name: "Rice", Choice: LeftoversDontKeep, UpdatedAt: at},
	} {
		if _, err := s.PutLeftoverPreference(ctx, p); err != nil {
			t.Fatal(err)
		}
	}
	// Put replaces the row for the same key.
	if _, err := s.PutLeftoverPreference(ctx, LeftoverPreference{HouseholdID: testHousehold, Key: "rice", Name: "Rice", Choice: LeftoversDontKeep, UpdatedAt: at}); err != nil {
		t.Fatal(err)
	}
	rows, err := s.ListLeftoverPreferences(ctx, testHousehold)
	if err != nil {
		t.Fatal(err)
	}
	want := []LeftoverPreference{
		{HouseholdID: testHousehold, Choice: LeftoversAsk, UpdatedBy: testUser, UpdatedAt: at},
		{HouseholdID: testHousehold, Key: "crushed tomatoes", Name: "Crushed Tomatoes", Once: OnceToss, UpdatedAt: at},
		{HouseholdID: testHousehold, Key: "rice", Name: "Rice", Choice: LeftoversDontKeep, UpdatedAt: at},
	}
	if !slices.Equal(rows, want) {
		t.Errorf("rows = %+v\nwant %+v", rows, want)
	}
	if err := s.DeleteLeftoverPreference(ctx, testHousehold, "rice"); err != nil {
		t.Fatal(err)
	}
	if err := s.DeleteLeftoverPreference(ctx, testHousehold, "rice"); !errors.Is(err, ErrNotFound) {
		t.Errorf("second delete = %v", err)
	}
	if rows, _ := s.ListLeftoverPreferences(ctx, otherHousehold); len(rows) != 1 || rows[0].Choice != LeftoversDontKeep {
		t.Errorf("other household = %+v", rows)
	}
}

func TestLeftoverMemoryStoreContract(t *testing.T) {
	runLeftoverStoreContract(t, &memoryLeftoverStore{})
}

func TestIntegrationLeftoverMongoStore(t *testing.T) {
	_, db := newTestMongoStore(t)
	runLeftoverStoreContract(t, NewLeftoverMongoStore(db))
}
