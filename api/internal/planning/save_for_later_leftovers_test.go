package planning

import (
	"context"
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
)

// tossingPantry is a pantry that says which names the household doesn't keep.
type tossingPantry struct {
	fakePantry
	dontKeep []string
}

func (p *tossingPantry) DontKeepNames(context.Context, string) (func(string) bool, error) {
	return func(name string) bool {
		for _, n := range p.dontKeep {
			if strings.EqualFold(n, name) {
				return true
			}
		}
		return false
	}, nil
}

// Save Some for Later keeps its note for an item the household doesn't keep:
// a later planned meal this week still needs it (build 124, lead's call).
func TestSaveForLaterKeepsDontKeepForALaterMeal(t *testing.T) {
	ctx := context.Background()
	svc, _ := settleService(t)
	svc.WithPantry(&tossingPantry{fakePantry: fakePantry{stock: grocery.PantryStock{}}, dontKeep: []string{"Sour Cream"}})
	mustAdd(t, svc, hhAda, userAda, "2026-W47", NewEntry{RecipeID: recipeTacos, Day: "mon", Servings: 2})
	mustAdd(t, svc, hhAda, userAda, "2026-W47", NewEntry{RecipeID: recipeSoup, Day: "thu", Servings: 2})
	notes, err := svc.SaveForLater(ctx, hhAda, recipeTacos)
	if err != nil {
		t.Fatal(err)
	}
	got := notesByName(notes)
	if got["Sour Cream"].Text != "Use 2 Tbsp. Save ¼ cup for Onion Soup on Thursday." {
		t.Errorf("Don't keep sour cream lost its note: %+v", got["Sour Cream"])
	}
	if _, ok := got["Garlic"]; !ok {
		t.Errorf("garlic lost its note: %+v", notes)
	}
}
