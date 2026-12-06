package skips

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// fakeCatalog resolves normalized names to catalog ingredient IDs.
type fakeCatalog struct {
	byKey map[string]string
	calls [][]string
	err   error
}

func (f *fakeCatalog) IngredientsByKey(_ context.Context, keys []string) ([]recipes.Ingredient, error) {
	f.calls = append(f.calls, keys)
	if f.err != nil {
		return nil, f.err
	}
	var out []recipes.Ingredient
	for _, k := range keys {
		if id, ok := f.byKey[k]; ok {
			out = append(out, recipes.Ingredient{ID: id, Key: k, Name: k})
		}
	}
	return out, nil
}

// Recipes: testRecipe is the household's curry, otherRecipe belongs to
// another household.
const (
	testRecipe  = "66e5a1f2c3b4a5d6e7f81001"
	tacoRecipe  = "66e5a1f2c3b4a5d6e7f81002"
	otherRecipe = "66e5a1f2c3b4a5d6e7f81009"
)

// fakeRecipes is a RecipeReader over two of the household's recipes.
type fakeRecipes struct{}

func (fakeRecipes) Get(_ context.Context, householdID, id string) (recipes.Recipe, error) {
	names := map[string]string{testRecipe: "Thai Coconut Curry Chicken", tacoRecipe: "Pork Tacos"}
	if name, ok := names[id]; ok && householdID == testHousehold {
		return recipes.Recipe{ID: id, HouseholdID: householdID, Name: name}, nil
	}
	return recipes.Recipe{}, recipes.ErrNotFound
}

func newTestService(t *testing.T, catalog Catalog) (*Service, *memoryStore) {
	t.Helper()
	store := newMemoryStore()
	svc := NewService(store, catalog, nil).WithRecipes(fakeRecipes{})
	svc.now = func() time.Time { return testNow }
	return svc, store
}

func editor(householdID string) households.Membership {
	return households.Membership{HouseholdID: householdID, UserID: testUser, Role: households.RoleAdmin}
}

// viewer may see the household but not change the plan, so it may not skip.
func viewer(householdID string) households.Membership {
	return households.Membership{HouseholdID: householdID, UserID: otherUser, Role: households.Role("viewer")}
}

func TestSetSkipCreatesThenReplacesWithoutStacking(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)

	skip, created, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeWeek, Week: "2026-W38",
	})
	if err != nil || !created {
		t.Fatalf("Set() = %+v, created %v, error %v; want created", skip, created, err)
	}
	if skip.Key != "cilantro" {
		t.Errorf("normalized key = %q, want %q", skip.Key, "cilantro")
	}

	// "Skip once" → "skip forever" replaces rather than adding a second skip.
	forever, created, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways,
	})
	if err != nil {
		t.Fatalf("Set() forever error = %v", err)
	}
	if created {
		t.Error("changing the lifetime must replace the skip, not create a second one")
	}
	if forever.ID != skip.ID || forever.Scope != ScopeAlways || forever.Week != "" {
		t.Errorf("replaced skip = %+v, want the same ID with scope always and no week", forever)
	}
	items, err := svc.List(ctx, testHousehold)
	if err != nil || len(items) != 1 {
		t.Fatalf("List() = %d skips, %v; want 1", len(items), err)
	}
}

func TestSetSkipValidates(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	cases := []struct {
		name string
		in   Input
	}{
		{"no ingredient key", Input{Name: "Cilantro", Scope: ScopeAlways}},
		{"unknown scope", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: Scope("forever")}},
		{"week scope without a week", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeWeek}},
		{"always scope with a week", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways, Week: "2026-W38"}},
		{"catalog key without a name", Input{IngredientKey: "66e5a1f2c3b4a5d6e7f82001", Scope: ScopeAlways}},
		{"recipe scope without a recipe", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeRecipe}},
		{"always scope with a week", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways, Week: "2026-W38"}},
		{"always scope with a recipe", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways, RecipeID: testRecipe}},
		{"a recipe outside the household", Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeRecipe, RecipeID: otherRecipe}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var validation *ValidationError
			if _, _, err := svc.Set(ctx, editor(testHousehold), tc.in); !errors.As(err, &validation) {
				t.Fatalf("Set(%+v) error = %v, want a ValidationError", tc.in, err)
			}
		})
	}
}

func TestSetSkipNeedsPlanEdit(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	in := Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways}
	if _, _, err := svc.Set(ctx, viewer(testHousehold), in); !errors.Is(err, ErrForbidden) {
		t.Fatalf("Set() as a viewer = %v, want ErrForbidden", err)
	}
	if err := svc.Remove(ctx, viewer(testHousehold), "66e5a1f2c3b4a5d6e7f80001"); !errors.Is(err, ErrForbidden) {
		t.Fatalf("Remove() as a viewer = %v, want ErrForbidden", err)
	}
}

func TestRemoveResumesTheIngredient(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	skip, _, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways,
	})
	if err != nil {
		t.Fatalf("Set() error = %v", err)
	}
	if err := svc.Remove(ctx, editor(testHousehold), skip.ID); err != nil {
		t.Fatalf("Remove() error = %v", err)
	}
	set, err := svc.GrocerySkips(ctx, testHousehold, "2026-W38")
	if err != nil {
		t.Fatalf("GrocerySkips() error = %v", err)
	}
	if len(set.Ingredients) != 0 || len(set.Recipes) != 0 {
		t.Errorf("a resumed ingredient still skips: %v", set)
	}
	if err := svc.Remove(ctx, editor(testHousehold), skip.ID); !errors.Is(err, ErrNotFound) {
		t.Errorf("Remove() twice = %v, want ErrNotFound", err)
	}
}

func TestGrocerySkipsAppliesWeekScopeToOneWeekOnly(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeWeek, Week: "2026-W38",
	}); err != nil {
		t.Fatalf("Set() error = %v", err)
	}
	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:dill", Name: "Dill", Scope: ScopeAlways,
	}); err != nil {
		t.Fatalf("Set() error = %v", err)
	}

	thisWeek, err := svc.GrocerySkips(ctx, testHousehold, "2026-W38")
	if err != nil {
		t.Fatalf("GrocerySkips() error = %v", err)
	}
	if scope, ok := thisWeek.Skip("name:cilantro"); !ok || scope != grocery.SkipThisWeek {
		t.Errorf("this week's cilantro = %q, %v; want a week skip", scope, ok)
	}
	if scope, ok := thisWeek.Skip("name:dill"); !ok || scope != grocery.SkipAlways {
		t.Errorf("this week's dill = %q, %v; want an always skip", scope, ok)
	}

	// Next week the once-skip is gone on its own, and the forever-skip stays.
	nextWeek, err := svc.GrocerySkips(ctx, testHousehold, "2026-W39")
	if err != nil {
		t.Fatalf("GrocerySkips() error = %v", err)
	}
	if _, ok := nextWeek.Skip("name:cilantro"); ok {
		t.Error("a skip-once must come back the next week")
	}
	if _, ok := nextWeek.Skip("name:dill"); !ok {
		t.Error("a skip-forever must apply to every week")
	}
}

func TestGrocerySkipsMatchesCatalogAndFreeTextLines(t *testing.T) {
	ctx := context.Background()
	const catalogID = "66e5a1f2c3b4a5d6e7f82001"
	catalog := &fakeCatalog{byKey: map[string]string{"cilantro": catalogID}}
	svc, _ := newTestService(t, catalog)
	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways,
	}); err != nil {
		t.Fatalf("Set() error = %v", err)
	}

	set, err := svc.GrocerySkips(ctx, testHousehold, "2026-W38")
	if err != nil {
		t.Fatalf("GrocerySkips() error = %v", err)
	}
	// Skipping the ingredient skips it however a recipe reaches it.
	if _, ok := set.Skip("name:cilantro"); !ok {
		t.Error("the free-text line must be skipped")
	}
	if _, ok := set.Skip(catalogID); !ok {
		t.Error("a recipe reaching cilantro through the catalog must be skipped too")
	}
}

func TestGrocerySkipsIgnoresOtherHouseholds(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	if _, _, err := svc.Set(ctx, editor(otherHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways,
	}); err != nil {
		t.Fatalf("Set() error = %v", err)
	}
	set, err := svc.GrocerySkips(ctx, testHousehold, "2026-W38")
	if err != nil {
		t.Fatalf("GrocerySkips() error = %v", err)
	}
	if len(set.Ingredients) != 0 || len(set.Recipes) != 0 {
		t.Errorf("another household's skips leaked: %v", set)
	}
}

func TestSetSkipCapsOneHousehold(t *testing.T) {
	ctx := context.Background()
	svc, store := newTestService(t, nil)
	for i := range MaxPerHousehold {
		if _, _, err := store.PutSkip(ctx, Skip{
			HouseholdID: testHousehold, IngredientKey: "name:herb " + string(rune('a'+i%26)) + string(rune('a'+i/26)),
			Key: "herb", Name: "Herb", Scope: ScopeAlways, CreatedBy: testUser, CreatedAt: testNow,
			UpdatedBy: testUser, UpdatedAt: testNow,
		}); err != nil {
			t.Fatalf("seeding skip %d error = %v", i, err)
		}
	}
	var validation *ValidationError
	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeAlways,
	}); !errors.As(err, &validation) {
		t.Fatalf("Set() past the cap = %v, want a ValidationError", err)
	}
	// Changing a skip that is already stored still works at the cap.
	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:herb aa", Name: "Herb", Scope: ScopeWeek, Week: "2026-W38",
	}); err != nil {
		t.Fatalf("changing an existing skip at the cap error = %v", err)
	}
}

// "Just this dish": a recipe skip stands beside a household-wide skip for the
// same ingredient, one per recipe, and replacing one never touches another.
func TestSetRecipeSkipIsOnePerIngredientAndRecipe(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	curry, created, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:Fresh  Cilantro", Name: "Fresh Cilantro", Scope: ScopeRecipe, RecipeID: testRecipe,
	})
	if err != nil || !created {
		t.Fatalf("Set(recipe) = %+v, %v, %v; want created", curry, created, err)
	}
	if curry.IngredientKey != "name:fresh cilantro" {
		t.Errorf("free-text key = %q, want it normalized like the list's", curry.IngredientKey)
	}
	if curry.RecipeID != testRecipe || curry.RecipeName != "Thai Coconut Curry Chicken" || curry.Text() != "Skipped in Thai Coconut Curry Chicken" {
		t.Errorf("recipe skip = %+v, want the curry's ID and name", curry)
	}
	again, created, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:fresh cilantro", Name: "Fresh Cilantro", Scope: ScopeRecipe, RecipeID: testRecipe,
	})
	if err != nil || created || again.ID != curry.ID {
		t.Errorf("setting it again = %+v, created %v, %v; want the same skip replaced", again, created, err)
	}
	if _, created, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:fresh cilantro", Name: "Fresh Cilantro", Scope: ScopeRecipe, RecipeID: tacoRecipe,
	}); err != nil || !created {
		t.Errorf("the same ingredient for another recipe = created %v, %v; want a second skip", created, err)
	}
	if _, created, err := svc.Set(ctx, editor(testHousehold), Input{
		IngredientKey: "name:fresh cilantro", Name: "Fresh Cilantro", Scope: ScopeAlways,
	}); err != nil || !created {
		t.Errorf("an always skip beside recipe skips = created %v, %v; want a third skip", created, err)
	}
	items, _ := svc.List(ctx, testHousehold)
	if len(items) != 3 {
		t.Errorf("List() = %d skips, want 3", len(items))
	}
}

func TestSetRecipeSkipNeedsARecipeReader(t *testing.T) {
	svc := NewService(newMemoryStore(), nil, nil)
	var validation *ValidationError
	_, _, err := svc.Set(context.Background(), editor(testHousehold), Input{
		IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeRecipe, RecipeID: testRecipe,
	})
	if !errors.As(err, &validation) {
		t.Fatalf("Set(recipe) without recipes = %v, want a ValidationError", err)
	}
}

func TestGrocerySkipsSeparatesRecipeSkips(t *testing.T) {
	ctx := context.Background()
	const catalogID = "66e5a1f2c3b4a5d6e7f82001"
	svc, _ := newTestService(t, &fakeCatalog{byKey: map[string]string{"cilantro": catalogID}})
	mustSet(t, svc, Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeRecipe, RecipeID: testRecipe})

	rules, err := svc.GrocerySkips(ctx, testHousehold, "2026-W38")
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := rules.Skip("name:cilantro"); ok {
		t.Error("a recipe skip must not skip the ingredient for every recipe")
	}
	if !rules.SkipInRecipe(testRecipe, "name:cilantro") || !rules.SkipInRecipe(testRecipe, catalogID) {
		t.Error("the curry must leave cilantro out under both spellings")
	}
	if rules.SkipInRecipe(tacoRecipe, "name:cilantro") {
		t.Error("the tacos must still get cilantro")
	}
	// Recipe skips have no week: they apply every week.
	next, _ := svc.GrocerySkips(ctx, testHousehold, "2026-W52")
	if !next.SkipInRecipe(testRecipe, "name:cilantro") {
		t.Error("a recipe skip must apply to every week")
	}
}

// Two household-wide skips can land on one key (a free-text and a catalog
// spelling of the same ingredient); always outranks week whatever the order.
func TestGrocerySkipsAlwaysOutranksWeekOnTheSameKey(t *testing.T) {
	ctx := context.Background()
	const catalogID = "66e5a1f2c3b4a5d6e7f82001"
	for _, order := range [][]Input{
		{{IngredientKey: catalogID, Name: "Cilantro", Scope: ScopeAlways}, {IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeWeek, Week: "2026-W38"}},
		{{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeWeek, Week: "2026-W38"}, {IngredientKey: catalogID, Name: "Cilantro", Scope: ScopeAlways}},
	} {
		svc, _ := newTestService(t, &fakeCatalog{byKey: map[string]string{"cilantro": catalogID}})
		for _, in := range order {
			mustSet(t, svc, in)
		}
		rules, err := svc.GrocerySkips(ctx, testHousehold, "2026-W38")
		if err != nil {
			t.Fatal(err)
		}
		for _, key := range []string{"name:cilantro", catalogID} {
			if scope, _ := rules.Skip(key); scope != grocery.SkipAlways {
				t.Errorf("%s = %q, want always to outrank week", key, scope)
			}
		}
	}
}

func TestRecipeLeftOutIsTheRecipesAndAlwaysSkips(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	curry := mustSet(t, svc, Input{IngredientKey: "name:cilantro", Name: "Cilantro", Scope: ScopeRecipe, RecipeID: testRecipe})
	mustSet(t, svc, Input{IngredientKey: "name:peanuts", Name: "Peanuts", Scope: ScopeRecipe, RecipeID: tacoRecipe})
	dill := mustSet(t, svc, Input{IngredientKey: "name:dill", Name: "Dill", Scope: ScopeAlways})
	mustSet(t, svc, Input{IngredientKey: "name:lime", Name: "Lime", Scope: ScopeWeek, Week: "2026-W38"})

	set, err := svc.RecipeLeftOut(ctx, testHousehold, testRecipe, "2026-W38")
	if err != nil {
		t.Fatal(err)
	}
	if lo, ok := set.Lookup("name:cilantro"); !ok || lo.SkipID != curry.ID || lo.Scope != grocery.SkipRecipe {
		t.Errorf("cilantro = %+v, %v; want the curry's recipe skip", lo, ok)
	}
	if lo, ok := set.Lookup("name:dill"); !ok || lo.SkipID != dill.ID || lo.Scope != grocery.SkipAlways {
		t.Errorf("dill = %+v, %v; want the always skip", lo, ok)
	}
	if _, ok := set.Lookup("name:peanuts"); ok {
		t.Error("another recipe's skip leaked into the curry")
	}
	if _, ok := set.Lookup("name:lime"); ok {
		t.Error("a week skip is about buying, not cooking, and must not be left out of the recipe")
	}
}

// "Just this once": a recipe skip with a week leaves the sour cream out of
// that week's curry only, on the list and in the steps; next week it's back
// (decision 668).
func TestARecipeSkipForOneWeek(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	once := mustSet(t, svc, Input{IngredientKey: "name:sour cream", Name: "Sour Cream", Scope: ScopeRecipe, RecipeID: testRecipe, Week: "2026-W46"})
	if !once.Once() || once.Week != "2026-W46" || once.Text() != "Skipped in "+once.RecipeName+" this week" {
		t.Errorf("once = %+v, text %q", once, once.Text())
	}
	set, err := svc.RecipeLeftOut(ctx, testHousehold, testRecipe, "2026-W46")
	if err != nil {
		t.Fatal(err)
	}
	if lo, ok := set.Lookup("name:sour cream"); !ok || !lo.Once || lo.Scope != grocery.SkipRecipe {
		t.Errorf("this week = %+v, %v", lo, ok)
	}
	for _, week := range []string{"2026-W47", ""} {
		if set, _ := svc.RecipeLeftOut(ctx, testHousehold, testRecipe, week); len(set) != 0 {
			t.Errorf("week %q left out %v", week, set)
		}
	}
	rules, _ := svc.GrocerySkips(ctx, testHousehold, "2026-W46")
	if !rules.Recipes[testRecipe]["name:sour cream"] {
		t.Errorf("this week's list rules = %+v", rules.Recipes)
	}
	if rules, _ := svc.GrocerySkips(ctx, testHousehold, "2026-W47"); len(rules.Recipes[testRecipe]) != 0 {
		t.Errorf("next week's list rules = %+v", rules.Recipes)
	}

	// Choosing "every time" for the same dish replaces it with a lasting skip.
	always, created, err := svc.Set(ctx, editor(testHousehold), Input{IngredientKey: "name:sour cream", Name: "Sour Cream", Scope: ScopeRecipe, RecipeID: testRecipe})
	if err != nil || created || always.Once() || always.ID != once.ID {
		t.Fatalf("lasting = %+v, created %v, err %v", always, created, err)
	}
	if set, _ := svc.RecipeLeftOut(ctx, testHousehold, testRecipe, "2026-W47"); len(set) == 0 {
		t.Error("the lasting skip should apply every week")
	}

	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{IngredientKey: "name:dill", Name: "Dill", Scope: ScopeAlways, Week: "2026-W46"}); err == nil {
		t.Error("an always skip took a week")
	}
}

func mustSet(t *testing.T, svc *Service, in Input) Skip {
	t.Helper()
	skip, _, err := svc.Set(context.Background(), editor(testHousehold), in)
	if err != nil {
		t.Fatalf("Set(%+v) error = %v", in, err)
	}
	return skip
}

// "Skip carrots in the stir-fry this week" holds back only that meal's
// carrots; a week skip without a meal (every build before this one) still
// covers every meal.
func TestWeekSkipForOneMealIsKeyedByMealAndIngredient(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	skip := mustSet(t, svc, Input{IngredientKey: "name:carrot", Name: "Carrots", Scope: ScopeWeek, Week: "2026-W49", RecipeID: testRecipe})
	if skip.RecipeID != testRecipe || skip.Text() != "Skipped this week" {
		t.Errorf("skip = %+v (%q), want for the recipe, Skipped this week", skip, skip.Text())
	}
	rules, err := svc.GrocerySkips(ctx, testHousehold, "2026-W49")
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := rules.Skip("name:carrot"); ok {
		t.Error("a week skip for one meal must not skip carrots for every meal")
	}
	if have, ok := rules.SkipInMealThisWeek(testRecipe, "name:carrot"); !ok || have {
		t.Errorf("SkipInMealThisWeek(recipe) = %v, %v, want a plain skip", have, ok)
	}
	if _, ok := rules.SkipInMealThisWeek(tacoRecipe, "name:carrot"); ok {
		t.Error("the other meal must still buy carrots")
	}
	if next, _ := svc.GrocerySkips(ctx, testHousehold, "2026-W50"); len(next.MealsThisWeek) != 0 {
		t.Error("a week skip for one meal must end with its week")
	}

	// An older build's week skip: no meal, so every meal.
	mustSet(t, svc, Input{IngredientKey: "name:onion", Name: "Onion", Scope: ScopeWeek, Week: "2026-W49"})
	rules, _ = svc.GrocerySkips(ctx, testHousehold, "2026-W49")
	if scope, ok := rules.Skip("name:onion"); !ok || scope != grocery.SkipThisWeek || rules.SkipHave("name:onion") {
		t.Errorf("household week skip = %v, %v, want week for every meal, not have", scope, ok)
	}
}

func TestHaveItThisWeekSaysAlreadyHave(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, nil)
	meal := mustSet(t, svc, Input{IngredientKey: "name:carrot", Name: "Carrots", Scope: ScopeWeek, Week: "2026-W49", RecipeID: testRecipe, Have: true})
	if meal.Text() != "Already have" {
		t.Errorf("text = %q, want Already have", meal.Text())
	}
	whole := mustSet(t, svc, Input{IngredientKey: "name:onion", Name: "Onion", Scope: ScopeWeek, Week: "2026-W49", Have: true})
	if newSkipResponse(whole).Reason != "have" || whole.Text() != "Already have" {
		t.Errorf("response = %+v, want reason have, Already have", newSkipResponse(whole))
	}
	rules, err := svc.GrocerySkips(ctx, testHousehold, "2026-W49")
	if err != nil {
		t.Fatal(err)
	}
	if have, ok := rules.SkipInMealThisWeek(testRecipe, "name:carrot"); !ok || !have {
		t.Error("the meal's carrots must be held back as already have")
	}
	if !rules.SkipHave("name:onion") {
		t.Error("the household's onion must be held back as already have")
	}
	var validation *ValidationError
	if _, _, err := svc.Set(ctx, editor(testHousehold), Input{IngredientKey: "name:leek", Name: "Leek", Scope: ScopeAlways, Have: true}); !errors.As(err, &validation) {
		t.Errorf("have with scope always error = %v, want a ValidationError", err)
	}
}
