package recommendations

import (
	"context"
	"errors"
	"reflect"
	"sync/atomic"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// countingRecipes counts catalog loads.
type countingRecipes struct {
	*fakeRecipes
	loads atomic.Int64
}

func (c *countingRecipes) Catalog(ctx context.Context, householdID string) ([]recipes.Recipe, error) {
	c.loads.Add(1)
	return c.fakeRecipes.Catalog(ctx, householdID)
}

// A week of bulk packs asks for all its second meals at once, and the
// household's catalog is read once for all of them, not once per pack: per
// pack, a Done on the prep checklist took half a minute. The answers are the
// ones each ingredient gets on its own.
func TestLeftoverPicksForReadsTheCatalogOnce(t *testing.T) {
	env := newTestEnv(t)
	counting := &countingRecipes{fakeRecipes: env.recipes}
	env.svc.recipes = counting
	env.planner.set(planning.Plan{
		HouseholdID: hhA, Week: mustWeek(t, testWeek), FirstDay: "sun",
		Entries: []planning.Entry{{ID: "e1", RecipeID: rTacos, RecipeName: "Beef Tacos", Day: "wed", Servings: 2}},
	})
	ctx := context.Background()
	queries := []LeftoverQuery{
		{IngredientName: "Ground Beef"},
		{IngredientName: "Butter"},
		{}, // names nothing
		{IngredientName: "Salmon Fillet"},
		{IngredientName: "Dragon Fruit"},
	}
	got, err := env.svc.LeftoverPicksFor(ctx, hhA, testWeek, queries, 0)
	if err != nil {
		t.Fatal(err)
	}
	if n := counting.loads.Load(); n != 1 {
		t.Errorf("catalog loads for %d ingredients = %d, want 1", len(queries), n)
	}
	if len(got) != len(queries) {
		t.Fatalf("results = %d, want one per query", len(got))
	}
	var picked int
	for i, q := range queries {
		want, wantErr := env.svc.LeftoverPicks(ctx, hhA, testWeek, q.IngredientID, q.IngredientName, 0)
		if (wantErr == nil) != (got[i].Err == nil) {
			t.Errorf("query %d error = %v, want %v", i, got[i].Err, wantErr)
		}
		if !reflect.DeepEqual(got[i].Picks, want) {
			t.Errorf("query %d (%q) picks = %+v, want %+v", i, q.IngredientName, got[i].Picks, want)
		}
		picked += len(got[i].Picks)
	}
	if picked == 0 {
		t.Error("no query found a second meal; the comparison proves nothing")
	}
	if !errors.Is(got[2].Err, ErrInvalid) {
		t.Errorf("a query naming nothing = %v, want a validation error of its own", got[2].Err)
	}
	if got[0].Picks == nil || got[0].Picks[0].RecipeID != rBurger {
		t.Errorf("ground beef = %+v, want the burgers (the tacos are already planned)", got[0].Picks)
	}
}
