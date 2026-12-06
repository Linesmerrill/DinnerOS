package planning

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
)

// fakeBoughtWeeks is a BoughtWeekSource with a fixed set of bought weeks.
type fakeBoughtWeeks struct {
	bought map[string]bool
	err    error
	calls  []string
}

func (f *fakeBoughtWeeks) WeekBought(_ context.Context, householdID, week string) (bool, error) {
	f.calls = append(f.calls, householdID+"/"+week)
	return f.bought[week], f.err
}

func groceryMeal(t *testing.T, g GroceryList, recipeID string) GroceryMeal {
	t.Helper()
	for _, m := range g.Meals {
		if m.RecipeID == recipeID {
			return m
		}
	}
	t.Fatalf("no meal %s on the list: %+v", recipeID, g.Meals)
	return GroceryMeal{}
}

// movedTacos plans the tacos in testWeek and moves them to nextWeek.
func movedTacos(t *testing.T, svc *Service) Entry {
	t.Helper()
	_, tacos := mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeTacos, Servings: 2, Day: "fri"})
	m, err := svc.MoveEntryToWeek(context.Background(), hhAda, testWeek, tacos.ID, nextWeek, nil)
	if err != nil {
		t.Fatal(err)
	}
	return m.Entry
}

// Merrill moved Szechuan Pork Noodle Stir-Fry from last week, whose groceries
// were already bought, and Shop listed all of it again (Dec 6). The meal
// remembers the week it came from, and this week's list marks it with that
// week so the app can ask whether they were bought then.
func TestGroceryListMarksAMealMovedFromABoughtWeek(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, newMemoryStore())
	bought := &fakeBoughtWeeks{bought: map[string]bool{testWeek: true}}
	if got := svc.WithBoughtWeeks(bought); got != svc {
		t.Fatal("WithBoughtWeeks must return the service it configures")
	}
	moved := movedTacos(t, svc)
	if moved.MovedFromWeek != testWeek {
		t.Errorf("moved entry's MovedFromWeek = %q, want %q", moved.MovedFromWeek, testWeek)
	}
	mustAdd(t, svc, hhAda, userAda, nextWeek, NewEntry{RecipeID: recipeSoup, Servings: 2})

	g, err := svc.GroceryList(ctx, hhAda, nextWeek)
	if err != nil {
		t.Fatal(err)
	}
	if got := groceryMeal(t, g, recipeTacos).MovedFromBoughtWeek; got != testWeek {
		t.Errorf("tacos MovedFromBoughtWeek = %q, want %q", got, testWeek)
	}
	if got := groceryMeal(t, g, recipeSoup).MovedFromBoughtWeek; got != "" {
		t.Errorf("soup, planned here, MovedFromBoughtWeek = %q, want none", got)
	}
	if len(bought.calls) != 1 || bought.calls[0] != hhAda+"/"+testWeek {
		t.Errorf("bought weeks asked %v, want once for the week the tacos came from", bought.calls)
	}

	// The API field: the week on the moved meal, null on the other.
	body, err := json.Marshal(newGroceryListResponse(g))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(body), `"movedFromBoughtWeek":"`+testWeek+`"`) ||
		!strings.Contains(string(body), `"movedFromBoughtWeek":null`) {
		t.Errorf("response meals = %s", body)
	}
}

// A week nobody ordered or sent to a store asks nothing: those groceries
// weren't bought.
func TestGroceryListLeavesAMealMovedFromAWeekNotBought(t *testing.T) {
	svc, _ := newTestService(t, newMemoryStore())
	svc.WithBoughtWeeks(&fakeBoughtWeeks{})
	movedTacos(t, svc)

	g, err := svc.GroceryList(context.Background(), hhAda, nextWeek)
	if err != nil {
		t.Fatal(err)
	}
	if got := groceryMeal(t, g, recipeTacos).MovedFromBoughtWeek; got != "" {
		t.Errorf("MovedFromBoughtWeek = %q, want none", got)
	}
}

// A meal moved back to an earlier week came from a week still ahead: nothing
// for it was bought yet, so it isn't asked about, and the source isn't read.
func TestGroceryListIgnoresAMealMovedFromALaterWeek(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, newMemoryStore())
	bought := &fakeBoughtWeeks{bought: map[string]bool{nextWeek: true}}
	svc.WithBoughtWeeks(bought)
	_, tacos := mustAdd(t, svc, hhAda, userAda, nextWeek, NewEntry{RecipeID: recipeTacos, Servings: 2})
	if _, err := svc.MoveEntryToWeek(ctx, hhAda, nextWeek, tacos.ID, testWeek, nil); err != nil {
		t.Fatal(err)
	}

	g, err := svc.GroceryList(ctx, hhAda, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	if got := groceryMeal(t, g, recipeTacos).MovedFromBoughtWeek; got != "" {
		t.Errorf("MovedFromBoughtWeek = %q, want none", got)
	}
	if len(bought.calls) != 0 {
		t.Errorf("bought weeks asked %v, want no call", bought.calls)
	}
}

// After "Yes, I have them" every line of the meal is had this week, so there's
// nothing left to ask about and the mark goes.
func TestGroceryListStopsAskingOnceTheMealsLinesAreHad(t *testing.T) {
	svc, _ := newTestService(t, newMemoryStore())
	svc.WithBoughtWeeks(&fakeBoughtWeeks{bought: map[string]bool{testWeek: true}})
	svc.WithSkips(&fakeSkips{byWeek: map[string]grocery.SkipSet{
		nextWeek: {ingOnion: grocery.SkipThisWeek, ingGarlic: grocery.SkipThisWeek, ingSourCream: grocery.SkipThisWeek},
	}})
	movedTacos(t, svc)

	g, err := svc.GroceryList(context.Background(), hhAda, nextWeek)
	if err != nil {
		t.Fatal(err)
	}
	if got := groceryMeal(t, g, recipeTacos).MovedFromBoughtWeek; got != "" {
		t.Errorf("MovedFromBoughtWeek = %q with every line had, want none", got)
	}
}

// Whether a week was bought is a convenience: failing to read it leaves the
// meal unmarked and the list still loads.
func TestGroceryListLoadsWhenBoughtWeeksFail(t *testing.T) {
	svc, _ := newTestService(t, newMemoryStore())
	svc.WithBoughtWeeks(&fakeBoughtWeeks{bought: map[string]bool{testWeek: true}, err: errors.New("mongo down")})
	movedTacos(t, svc)

	g, err := svc.GroceryList(context.Background(), hhAda, nextWeek)
	if err != nil {
		t.Fatalf("GroceryList() error = %v, want the list", err)
	}
	if got := groceryMeal(t, g, recipeTacos).MovedFromBoughtWeek; got != "" {
		t.Errorf("MovedFromBoughtWeek = %q after a failed read, want none", got)
	}
}

// Swapping the moved meal for another recipe drops where it came from: the new
// recipe's groceries weren't bought last week.
func TestSwappingAMovedMealForgetsItsWeek(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, newMemoryStore())
	svc.WithBoughtWeeks(&fakeBoughtWeeks{bought: map[string]bool{testWeek: true}})
	moved := movedTacos(t, svc)
	if _, _, _, err := svc.ReplaceEntryRecipe(ctx, hhAda, nextWeek, moved.ID, recipeSoup, OriginManual); err != nil {
		t.Fatal(err)
	}

	g, err := svc.GroceryList(ctx, hhAda, nextWeek)
	if err != nil {
		t.Fatal(err)
	}
	if got := groceryMeal(t, g, recipeSoup).MovedFromBoughtWeek; got != "" {
		t.Errorf("swapped meal MovedFromBoughtWeek = %q, want none", got)
	}
}
