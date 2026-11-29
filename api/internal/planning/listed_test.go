package planning

import (
	"context"
	"errors"
	"slices"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

const (
	recipeStirFry  = "66e5a1f2c3b4a5d6e7f81011"
	ingRiceVinegar = "66e5a1f2c3b4a5d6e7f82011"
)

// stirFryRecipe uses rice wine vinegar, which this week's meals don't.
func stirFryRecipe() recipes.Recipe {
	return recipes.Recipe{
		ID: recipeStirFry, HouseholdID: hhAda, Name: "Veggie Stir Fry", Servings: []int{2},
		Ingredients: []recipes.RecipeIngredient{
			ingredientLine(ingRiceVinegar, "Rice Wine Vinegar", "pantry", false, amt(2, "2", "tbsp")),
			ingredientLine(ingGarlic, "Garlic", "produce", false, amt(2, "2", "clove")),
			ingredientLine("", "Baby Bok Choy", "produce", false, amt(2, "2", "count")),
		},
	}
}

func listedKeys(items []ListedItem) []string {
	var out []string
	for _, it := range items {
		out = append(out, it.Key)
	}
	return out
}

func listedItemsFixture(t *testing.T, store Store) *Service {
	t.Helper()
	svc, reader := newTestService(t, store)
	reader.put(stirFryRecipe())
	// This week: onion soup. Two weeks ago: stir fry. Five weeks ago: chicken
	// salad.
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeSoup, Servings: 2})
	mustAdd(t, svc, hhAda, userAda, "2026-W36", NewEntry{RecipeID: recipeStirFry, Servings: 2})
	mustAdd(t, svc, hhAda, userAda, "2026-W33", NewEntry{RecipeID: recipeSalad, Servings: 2})
	return svc
}

// The Same As picker offers past weeks' items as well as this week's (Merrill,
// Nov 29): an item on this week's list is only ever this week's, past items
// come newest week first, and weeks beyond the look-back aren't read.
func TestListedItemsCoverPastWeeks(t *testing.T) {
	svc := listedItemsFixture(t, newMemoryStore())
	ctx := context.Background()

	thisWeek, past, err := svc.ListedItems(ctx, hhAda, testWeek, 12)
	if err != nil {
		t.Fatalf("ListedItems() error = %v", err)
	}
	wantThis := []string{ingOnion, ingGarlic, ingSourCream, ingSalt, ingOliveOil}
	if got := listedKeys(thisWeek); !slices.Equal(got, wantThis) {
		t.Errorf("this week = %v; want %v", got, wantThis)
	}
	// Garlic was in the stir fry too, but it's on this week's list.
	wantPast := []string{ingRiceVinegar, "name:baby bok choy", ingChicken}
	if got := listedKeys(past); !slices.Equal(got, wantPast) {
		t.Errorf("past = %v; want %v (newest week first, nothing from this week)", got, wantPast)
	}
	if past[0].Name != "Rice Wine Vinegar" || past[1].Name != "Baby Bok Choy" || past[2].Name != "Chicken Breast" {
		t.Errorf("past names = %+v", past)
	}

	// Three weeks back reaches the stir fry but not the salad.
	_, past, err = svc.ListedItems(ctx, hhAda, testWeek, 3)
	if err != nil || !slices.Equal(listedKeys(past), wantPast[:2]) {
		t.Errorf("3 weeks back = %v, %v; want %v", listedKeys(past), err, wantPast[:2])
	}
	// No look-back is this week alone.
	if _, past, err := svc.ListedItems(ctx, hhAda, testWeek, 0); err != nil || past != nil {
		t.Errorf("0 weeks back = %v, %v; want nothing past", past, err)
	}
	// Another household sees none of it.
	if this, past, err := svc.ListedItems(ctx, hhBob, testWeek, 12); err != nil || len(this)+len(past) != 0 {
		t.Errorf("another household = %v %v, %v", this, past, err)
	}
	if _, _, err := svc.ListedItems(ctx, hhAda, "not-a-week", 12); !errors.Is(err, ErrInvalidWeek) {
		t.Errorf("bad week = %v; want ErrInvalidWeek", err)
	}
}

// A past week's items come back under the names they'd be bought by now: a
// linked name is its kept item.
func TestListedItemsUseLinkedNames(t *testing.T) {
	svc := listedItemsFixture(t, newMemoryStore())
	svc.WithSameItems(fakeSameItems{links: grocery.SameItems{{
		LinkID: "link-1", VariantKeys: []string{ingRiceVinegar}, VariantName: "Rice Wine Vinegar",
		KeptKey: "name:white wine vinegar", KeptName: "White Wine Vinegar",
	}}})
	_, past, err := svc.ListedItems(context.Background(), hhAda, testWeek, 12)
	if err != nil {
		t.Fatal(err)
	}
	if len(past) == 0 || past[0].Key != "name:white wine vinegar" || past[0].Name != "White Wine Vinegar" {
		t.Errorf("past = %+v; want the vinegar under its kept name", past)
	}
}

// A past week whose list can't be worked out is left out, not an error.
func TestListedItemsSkipAWeekThatCantLoad(t *testing.T) {
	svc := listedItemsFixture(t, newMemoryStore())
	svc.WithSameItems(&failingAfter{n: 1, err: errors.New("links down")})
	this, past, err := svc.ListedItems(context.Background(), hhAda, testWeek, 12)
	if err != nil || len(this) == 0 {
		t.Fatalf("ListedItems() = %v, %v; want this week's items", this, err)
	}
	if len(past) != 0 {
		t.Errorf("past = %v; want the weeks that failed left out", past)
	}
}

// failingAfter answers the first n calls with no links, then fails.
type failingAfter struct {
	n, calls int
	err      error
}

func (f *failingAfter) GrocerySameItems(context.Context, string) (grocery.SameItems, error) {
	f.calls++
	if f.calls > f.n {
		return nil, f.err
	}
	return nil, nil
}

func TestIntegrationListedItemsReadPastPlans(t *testing.T) {
	store, _ := newTestMongoStore(t)
	svc := listedItemsFixture(t, store)
	this, past, err := svc.ListedItems(context.Background(), hhAda, testWeek, 12)
	if err != nil {
		t.Fatalf("ListedItems() error = %v", err)
	}
	if len(this) != 5 {
		t.Errorf("this week = %v; want the soup's 5 items", listedKeys(this))
	}
	if want := []string{ingRiceVinegar, "name:baby bok choy", ingChicken}; !slices.Equal(listedKeys(past), want) {
		t.Errorf("past = %v; want %v", listedKeys(past), want)
	}
}
