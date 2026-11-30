package shopping

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// recipeIDs returns the fixture's recipes by name.
func (f *fixture) recipeIDs(t *testing.T) map[string]string {
	t.Helper()
	page, err := f.recipes.List(f.ctx, testHousehold, recipes.ListQuery{})
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, r := range page.Items {
		out[r.Name] = r.ID
	}
	return out
}

func linesByKey(p Proposal) map[string]HandoffLine {
	out := map[string]HandoffLine{}
	for _, l := range p.Lines {
		out[l.IngredientKey] = l
	}
	return out
}

// Ground beef is in both meals: 20 oz for Beef Tacos, 1 lb for Beef Chili.
// A product chosen just for the chili is stored under its own key, splits
// the week's line so each product is bought for its own meal's amount, and
// goes again when cleared or when a product is chosen for every recipe.
func TestIntegrationRecipeProducts(t *testing.T) {
	f := newFixture(t)
	ctx := f.ctx
	beef := f.keys["Ground Beef"]
	chili := f.recipeIDs(t)["Beef Chili"]
	chiliKey := RecipeProductKey(beef, chili)
	f.saveMeasured(t, "Ground Beef", "https://www.walmart.com/ip/Test-Beef-16-oz/100000001", &PackageSize{Quantity: "16", Unit: "oz"})

	// Before: one line, 36 oz in 16 oz packs, and both meals offered.
	p, err := f.svc.Match(ctx, testHousehold, testWeek, "walmart", MatchInput{})
	if err != nil {
		t.Fatal(err)
	}
	if l := linesByKey(p)[beef]; l.Packages != 3 || len(l.ProductRecipes) != 2 {
		t.Fatalf("beef before = %+v", l)
	}

	// Storing one for the chili.
	saved, created, err := f.svc.PutPreference(ctx, f.actor, "walmart", strings.ToUpper(chiliKey), PreferenceInput{
		ProductURL: "https://www.walmart.com/ip/Test-Lean-Beef-1-lb/100000031", DisplayName: "Lean beef 1 lb",
		PackageSize: &PackageSize{Quantity: "1", Unit: "lb"}, RecipeName: "Beef Chili", Coverage: "per_amount",
	})
	if err != nil || !created || saved.IngredientKey != chiliKey || saved.RecipeName != "Beef Chili" || saved.IngredientName != "Ground Beef" {
		t.Fatalf("put chili = %+v, %v, %v", saved, created, err)
	}
	got, err := f.svc.GetPreference(ctx, testHousehold, "walmart", chiliKey)
	if err != nil || got.ProductID != "100000031" || got.RecipeName != "Beef Chili" {
		t.Errorf("get chili = %+v, %v", got, err)
	}
	if usual, err := f.svc.GetPreference(ctx, testHousehold, "walmart", beef); err != nil || usual.ProductID != "100000001" {
		t.Errorf("the usual changed: %+v, %v", usual, err)
	}
	_, _, err = f.svc.PutPreference(ctx, f.actor, "walmart", chiliKey, PreferenceInput{ProductID: "100000031", DisplayName: "x", EveryRecipe: true})
	wantValidation(t, err, "every recipe")

	// The list resolves: the tacos' 20 oz with the usual (2 × 16 oz), the
	// chili's 1 lb with its own (1 × 1 lb).
	p, err = f.svc.Match(ctx, testHousehold, testWeek, "walmart", MatchInput{})
	if err != nil {
		t.Fatal(err)
	}
	lines := linesByKey(p)
	usual, own := lines[beef], lines[chiliKey]
	if usual.ProductID != "100000001" || usual.Packages != 2 || len(usual.Shares) != 1 || usual.Shares[0].RecipeName != "Beef Tacos" {
		t.Errorf("usual line = %+v", usual)
	}
	if own.ProductID != "100000031" || own.Packages != 1 || own.Name != "Ground Beef" || own.IngredientID() != beef ||
		productNote(own.LineSource) != "Just for Beef Chili" {
		t.Errorf("chili line = %+v", own)
	}

	// The cart buys both, each in its own amount, and remembers them apart.
	h, created, err := f.svc.CreateHandoff(ctx, f.actor, testWeek, "walmart", MatchInput{})
	if err != nil || !created {
		t.Fatalf("handoff = %v", err)
	}
	if len(h.Links) != 1 || !strings.Contains(h.Links[0].URL, "100000001_2") || !strings.Contains(h.Links[0].URL, "100000031") {
		t.Errorf("links = %+v", h.Links)
	}
	if p, err = f.svc.Match(ctx, testHousehold, testWeek, "walmart", MatchInput{}); err != nil {
		t.Fatal(err)
	}
	for _, l := range p.Lines {
		if (l.IngredientKey == beef || l.IngredientKey == chiliKey) && (l.Cart == nil || l.Cart.AddPackages != 0) {
			t.Errorf("%s after sending = %+v", l.IngredientKey, l.Cart)
		}
	}

	// Over HTTP: the line says which meal its product is for, and what
	// Change Product can offer.
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler(HandlerOptions{
		Service: f.svc, Pantry: f.pantry, Tokens: fakeTokens{},
		Authorizer: fakeAuthorizer{testHousehold + "/" + testUser: households.RoleMember},
	}).Mount)
	do := func(method, path, body string) (int, map[string]any) {
		t.Helper()
		req := httptest.NewRequest(method, "/api/v1/households/"+testHousehold+path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer token-"+testUser)
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		var out map[string]any
		_ = json.Unmarshal(rec.Body.Bytes(), &out)
		return rec.Code, out
	}
	code, body := do(http.MethodPost, "/plans/"+testWeek+"/shopping/walmart/match", `{}`)
	if code != http.StatusOK {
		t.Fatalf("match = %d %v", code, body)
	}
	byKey := map[string]map[string]any{}
	for _, l := range body["lines"].([]any) {
		line := l.(map[string]any)
		byKey[line["ingredientKey"].(string)] = line
	}
	choices := byKey[chiliKey]["productChoices"].(map[string]any)
	if choices["ingredientKey"] != beef || choices["note"] != "Just for Beef Chili" ||
		choices["forRecipe"].(map[string]any)["name"] != "Beef Chili" || len(choices["recipes"].([]any)) != 1 {
		t.Errorf("chili choices = %v", choices)
	}
	// The chili's own line offers the chili alone (Hark's build 123 review).
	first := choices["recipes"].([]any)[0].(map[string]any)
	if first["key"] != chiliKey || first["recipeId"] != chili || first["recipeName"] != "Beef Chili" {
		t.Errorf("recipe choice = %v", first)
	}
	usualChoices := byKey[beef]["productChoices"].(map[string]any)
	if usualChoices["forRecipe"] != nil || usualChoices["note"] != "Usual Product" {
		t.Errorf("usual choices = %v", usualChoices)
	}
	// The usual line offers the meals still on it, not the chili.
	for _, r := range usualChoices["recipes"].([]any) {
		if r.(map[string]any)["recipeId"] == chili {
			t.Errorf("usual line offers the chili, which has its own line: %v", usualChoices)
		}
	}
	code, body = do(http.MethodGet, "/shopping/walmart/preferences/"+url.PathEscape(chiliKey), "")
	if code != http.StatusOK || body["recipeId"] != chili || body["recipeName"] != "Beef Chili" || body["note"] != "Just for Beef Chili" {
		t.Errorf("get over HTTP = %d %v", code, body)
	}

	// Clearing it puts the chili back on the usual product.
	if code, _ = do(http.MethodDelete, "/shopping/walmart/preferences/"+url.PathEscape(chiliKey), ""); code != http.StatusNoContent {
		t.Errorf("delete = %d", code)
	}
	p, _ = f.svc.Match(ctx, testHousehold, testWeek, "walmart", MatchInput{})
	if _, ok := linesByKey(p)[chiliKey]; ok || linesByKey(p)[beef].Packages != 3 {
		t.Errorf("after clearing = %+v", p.Lines)
	}

	// Every Recipe: the new usual product, and the per-recipe ones go.
	if _, _, err := f.svc.PutPreference(ctx, f.actor, "walmart", chiliKey, PreferenceInput{ProductID: "100000031", DisplayName: "Lean beef 1 lb", RecipeName: "Beef Chili"}); err != nil {
		t.Fatal(err)
	}
	code, body = do(http.MethodPut, "/shopping/walmart/preferences/"+beef,
		`{"productId":"100000041","displayName":"Grass-fed beef 1 lb","packageSize":{"quantity":"1","unit":"lb"},"everyRecipe":true}`)
	if code != http.StatusOK || body["productId"] != "100000041" || body["recipeId"] != nil {
		t.Errorf("every recipe = %d %v", code, body)
	}
	if _, err := f.svc.GetPreference(ctx, testHousehold, "walmart", chiliKey); !errors.Is(err, ErrNotFound) {
		t.Errorf("the chili's own product is still saved: %v", err)
	}
	p, _ = f.svc.Match(ctx, testHousehold, testWeek, "walmart", MatchInput{})
	if l := linesByKey(p)[beef]; l.ProductID != "100000041" || len(l.Shares) != 2 {
		t.Errorf("after every recipe = %+v", p.Lines)
	}
}
