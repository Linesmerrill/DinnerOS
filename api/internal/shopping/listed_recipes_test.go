package shopping

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// importUnplanned adds a recipe to the test household without planning it.
func (f *fixture) importUnplanned(t *testing.T, id, name string, lines ...recipes.ImportIngredient) recipes.Recipe {
	t.Helper()
	if _, err := f.recipes.Import(f.ctx, testHousehold, recipes.ImportFile{
		Version: recipes.ImportVersion, Source: recipes.SourceHelloFresh, GeneratedAt: testNow,
		Recipes: []recipes.ImportRecipe{{
			Source: recipes.SourceHelloFresh, SourceRecipeID: id, SourceURL: "https://recipes.example.com/" + id, Name: name,
			Servings: []int{2}, TotalMinutes: 30, Ingredients: lines, Steps: []recipes.ImportStep{{Index: 1, Text: "Cook."}},
		}},
	}); err != nil {
		t.Fatal(err)
	}
	page, err := f.recipes.List(f.ctx, testHousehold, recipes.ListQuery{})
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range page.Items {
		if r.Name == name {
			full, err := f.recipes.Get(f.ctx, testHousehold, r.ID)
			if err != nil {
				t.Fatal(err)
			}
			return full
		}
	}
	t.Fatalf("%s wasn't imported", name)
	return recipes.Recipe{}
}

func TestAddToListPutsARecipesIngredientsOnTheWeeksList(t *testing.T) {
	f := newFixture(t)
	f.plans.WithExtras(f.svc)
	pie := f.importUnplanned(t, "r-pie", "Shepherd's Pie",
		line("Ground Beef", 1, "lb"), line("Yellow Onion", 1, "count"), line("Frozen Peas", 1, "cup"))

	before, err := f.plans.GroceryList(f.ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	beefBefore, _ := groceryItemNamed(t, before, f.keys["Ground Beef"])

	added, err := f.svc.AddItems(f.ctx, f.actor, testWeek, []AddItemInput{{RecipeID: pie.ID, Servings: 4}}, false)
	if err != nil {
		t.Fatal(err)
	}
	// The recipe offers only 2 servings, so 4 lists it at its largest size.
	if len(added) != 1 || added[0].IngredientKey != "recipe:"+pie.ID || added[0].Name != "Shepherd's Pie" ||
		added[0].RecipeID != pie.ID || added[0].Servings != 2 || added[0].Count != 1 || added[0].FromUsuals {
		t.Fatalf("added = %+v", added)
	}

	list, err := f.plans.GroceryList(f.ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	// Beef the tacos and chili already buy merges into the same line, with the pie as a third meal.
	beef, _ := groceryItemNamed(t, list, f.keys["Ground Beef"])
	if len(beef.Sources) != len(beefBefore.Sources)+1 || !hasSource(beef, "Shepherd's Pie") {
		t.Fatalf("beef = %+v: the pie's pound merges into the planned meals' line", beef)
	}
	if countNamed(list, "Ground Beef") != 1 {
		t.Errorf("beef is on the list once: %+v", list.Categories)
	}
	var peas grocery.Item
	for _, c := range list.Categories {
		for _, it := range c.Items {
			if it.Name == "Frozen Peas" {
				peas = it
			}
		}
	}
	if !hasSource(peas, "Shepherd's Pie") || len(peas.Extras) != 1 || peas.Extras[0].ID != added[0].ID ||
		peas.Extras[0].Origin != grocery.OriginListedRecipe || peas.Extras[0].Text != "For Shepherd's Pie" ||
		peas.Status != grocery.StatusToBuy || len(peas.Amounts) != 1 || peas.Amounts[0].Unit.Code != "cup" {
		t.Fatalf("peas = %+v", peas)
	}
	// It's a meal's ingredient, not an item counted in packages (an added item's).
	if src := lineSource("frozen", peas); src.Added {
		t.Errorf("peas are counted like a meal's line, not an added item's: %+v", src)
	}

	// Adding it again (a retried offline add) keeps the one record and the same list.
	again, err := f.svc.AddItems(f.ctx, f.actor, testWeek, []AddItemInput{{RecipeID: pie.ID, Servings: 2}}, false)
	if err != nil || len(again) != 1 || again[0].ID != added[0].ID {
		t.Fatalf("again = %+v, %v", again, err)
	}
	relisted, _ := f.plans.GroceryList(f.ctx, testHousehold, testWeek)
	if b, _ := groceryItemNamed(t, relisted, f.keys["Ground Beef"]); len(b.Sources) != len(beef.Sources) {
		t.Errorf("adding twice doesn't count the pie twice: %+v", b)
	}

	// A recipe on the list isn't one of the household's usuals.
	v, err := f.svc.Usuals(f.ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	for _, u := range v.Items {
		if strings.HasPrefix(u.IngredientKey, recipeKeyPrefix) {
			t.Errorf("usual = %+v", u)
		}
	}

	// Removing it takes every one of its lines off.
	if err := f.svc.RemoveAddedItem(f.ctx, f.actor, added[0].ID); err != nil {
		t.Fatal(err)
	}
	after, _ := f.plans.GroceryList(f.ctx, testHousehold, testWeek)
	if countNamed(after, "Frozen Peas") != 0 {
		t.Error("the pie's peas left with it")
	}
	if b, _ := groceryItemNamed(t, after, f.keys["Ground Beef"]); len(b.Sources) != len(beefBefore.Sources) {
		t.Errorf("beef = %+v", b)
	}
}

func TestAddToListRefusesARecipeItCantList(t *testing.T) {
	f := newFixture(t)
	var validation *ValidationError
	if _, err := f.svc.AddItems(f.ctx, f.actor, testWeek, []AddItemInput{{RecipeID: "000000000000000000000000"}}, false); !errors.As(err, &validation) {
		t.Errorf("unknown recipe: %v", err)
	}
	if _, err := f.svc.AddItems(f.ctx, viewer(), testWeek, []AddItemInput{{RecipeID: "000000000000000000000000"}}, false); !errors.Is(err, ErrForbidden) {
		t.Errorf("viewer: %v", err)
	}
	noRecipes := NewService(ServiceOptions{Store: f.store})
	pie := f.importUnplanned(t, "r-pie2", "Pie Two", line("Butter", 1, "tbsp"))
	if _, err := noRecipes.AddItems(f.ctx, f.actor, testWeek, []AddItemInput{{RecipeID: pie.ID}}, false); !errors.As(err, &validation) {
		t.Errorf("without a recipe source: %v", err)
	}
}

func TestAddToListAListedRecipeThatWasDeletedLeavesTheListAlone(t *testing.T) {
	f := newFixture(t)
	f.plans.WithExtras(f.svc)
	pie := f.importUnplanned(t, "r-gone", "Gone Pie", line("Frozen Peas", 1, "cup"))
	if _, err := f.svc.AddItems(f.ctx, f.actor, testWeek, []AddItemInput{{RecipeID: pie.ID}}, false); err != nil {
		t.Fatal(err)
	}
	if _, err := f.recipes.Delete(f.ctx, testHousehold, testUser, pie.ID); err != nil {
		t.Fatal(err)
	}
	list, err := f.plans.GroceryList(f.ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatalf("a deleted recipe doesn't fail the list: %v", err)
	}
	if countNamed(list, "Frozen Peas") != 0 {
		t.Error("a deleted recipe's lines are gone")
	}
}

func TestAddToListHTTP(t *testing.T) {
	f := newFixture(t)
	f.plans.WithExtras(f.svc)
	pie := f.importUnplanned(t, "r-pie3", "Shepherd's Pie", line("Frozen Peas", 1, "cup"))
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler(HandlerOptions{
		Service: f.svc, Pantry: f.pantry, Tokens: fakeTokens{},
		Authorizer: fakeAuthorizer{testHousehold + "/" + testUser: households.RoleMember},
		Households: fakeHouseholds{testUser: {testHousehold}},
	}).Mount)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/households/"+testHousehold+"/shopping/weeks/"+testWeek+"/items",
		strings.NewReader(`{"items":[{"name":"","recipeId":"`+pie.ID+`","servings":2}],"fromUsuals":false}`))
	req.Header.Set("Authorization", "Bearer token-"+testUser)
	rec := httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	var body map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &body)
	items, _ := body["items"].([]any)
	if rec.Code != http.StatusOK || len(items) != 1 {
		t.Fatalf("add = %d %v", rec.Code, body)
	}
	item := items[0].(map[string]any)
	if item["recipeId"] != pie.ID || item["servings"] != 2.0 || item["name"] != "Shepherd's Pie" || item["ingredientKey"] != "recipe:"+pie.ID {
		t.Errorf("item = %v", item)
	}
}

func TestServingsForPicksTheRecipesNearestSize(t *testing.T) {
	r := recipes.Recipe{Servings: []int{4, 2}}
	for want, got := range map[int]int{0: 2, 2: 2, 3: 4, 4: 4, 6: 4} {
		if n := servingsFor(r, want); n != got {
			t.Errorf("servingsFor(%d) = %d, want %d", want, n, got)
		}
	}
	if n := servingsFor(recipes.Recipe{}, 2); n != 0 {
		t.Errorf("no sizes = %d", n)
	}
	fromAmounts := recipes.Recipe{Ingredients: []recipes.RecipeIngredient{{Amounts: []recipes.Amount{{Servings: 3}}}}}
	if n := servingsFor(fromAmounts, 2); n != 3 {
		t.Errorf("from amounts = %d", n)
	}
}

func TestRecipesNeverCountTowardUsuals(t *testing.T) {
	added := []AddedItem{{IngredientKey: "name:eggs"}, {IngredientKey: "recipe:1", RecipeID: "1"}}
	if got := withoutRecipes(added); len(got) != 1 || got[0].IngredientKey != "name:eggs" || len(added) != 2 {
		t.Errorf("withoutRecipes = %+v (input %+v)", got, added)
	}
}

func hasSource(item grocery.Item, recipeName string) bool {
	for _, s := range item.Sources {
		if s.RecipeName == recipeName {
			return true
		}
	}
	return false
}

func countNamed(list planning.GroceryList, name string) int {
	n := 0
	for _, c := range list.Categories {
		for _, it := range c.Items {
			if it.Name == name {
				n++
			}
		}
	}
	return n
}
