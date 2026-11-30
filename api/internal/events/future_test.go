package events

import (
	"context"
	"errors"
	"slices"
	"testing"
	"time"
)

// fakeFutureMeals knows which entries are planned on a day still ahead.
type fakeFutureMeals struct {
	ahead map[string][]string // week -> entry IDs
	err   error
	asked []string
}

func (f *fakeFutureMeals) FutureEntryIDs(_ context.Context, householdID, week string, ids []string) ([]string, error) {
	f.asked = append(f.asked, householdID+" "+week)
	if f.err != nil {
		return nil, f.err
	}
	var out []string
	for _, id := range ids {
		if slices.Contains(f.ahead[week], id) {
			out = append(out, id)
		}
	}
	return out, nil
}

const (
	entryToday  = "66e5a1f2c3b4a5d6e7f80c01"
	entryAhead  = "66e5a1f2c3b4a5d6e7f80c02"
	entryOther  = "66e5a1f2c3b4a5d6e7f80c03"
	entryUnplan = "66e5a1f2c3b4a5d6e7f80c04"
)

func cookedEntry(entryID, week string) ClientEvent {
	return ClientEvent{
		Type: string(TypeRecipeCooked), RecipeID: recipeA, Week: week,
		OccurredAt: testNow.Add(-time.Minute).Format(time.RFC3339),
		Payload:    []byte(`{"entryId":"` + entryID + `","date":"2026-09-15","servings":2}`),
	}
}

// A planned meal can be marked made on its day or after, never before (Hark's
// build 123 review: Wednesday's dinner showed "Made" on Monday). The refusal
// is a plain sentence, and the rest of the batch is stored.
func TestIngestRefusesMarkingAMealMadeBeforeItsDay(t *testing.T) {
	store := &memoryStore{}
	svc, _ := newTestService(store)
	future := &fakeFutureMeals{ahead: map[string][]string{"2026-W38": {entryAhead}}}
	svc.WithFutureMeals(future)

	skipped := ClientEvent{
		Type: string(TypeRecipeSkipped), RecipeID: recipeA, Week: "2026-W38",
		OccurredAt: testNow.Add(-time.Minute).Format(time.RFC3339),
		Payload:    []byte(`{"entryId":"` + entryAhead + `","date":"2026-09-15"}`),
	}
	batch := []ClientEvent{
		0: cookedEntry(entryToday, "2026-W38"),
		1: cookedEntry(entryAhead, "2026-W38"),
		2: skipped,                             // not made can be said ahead of the day
		3: cookedEntry(entryAhead, "2026-W39"), // same ID, another week: not ahead there
		4: cookedEntry(entryUnplan, ""),        // no week: nothing to check
		5: clientCooked(-time.Minute),          // no entry
	}
	res, err := svc.Ingest(context.Background(), memberOf(hhA, userA), batch)
	if err != nil {
		t.Fatal(err)
	}
	if res.Accepted != 5 || len(res.Rejected) != 1 {
		t.Fatalf("Ingest = %+v, want 5 accepted and the meal ahead refused", res)
	}
	if rej := res.Rejected[0]; rej.Index != 1 || rej.Message != "You can mark a meal made on its day or after." {
		t.Errorf("rejection = %+v", rej)
	}
	for _, e := range store.events {
		if p, ok := e.Payload.(RecipeCooked); ok && p.EntryID == entryAhead && e.Week == "2026-W38" {
			t.Errorf("stored the meal ahead as made: %+v", e)
		}
	}
	slices.Sort(future.asked)
	if want := []string{hhA + " 2026-W38", hhA + " 2026-W39"}; !slices.Equal(future.asked, want) {
		t.Errorf("asked %v, want one question per week %v", future.asked, want)
	}
}

// A failed lookup fails the request, so the app keeps the event and retries,
// instead of storing a meal made before its day.
func TestIngestRetriesWhenMealDaysCantBeRead(t *testing.T) {
	store := &memoryStore{}
	svc, _ := newTestService(store)
	svc.WithFutureMeals(&fakeFutureMeals{err: errors.New("mongo down")})
	if _, err := svc.Ingest(context.Background(), memberOf(hhA, userA), []ClientEvent{cookedEntry(entryOther, "2026-W38")}); err == nil {
		t.Fatal("Ingest succeeded without knowing the meal's day")
	}
	if len(store.events) != 0 {
		t.Errorf("stored %d events", len(store.events))
	}
}

// Without the planner (tools, older wiring) any day is accepted.
func TestIngestWithoutFutureMealsAcceptsAnyDay(t *testing.T) {
	svc, _ := newTestService(&memoryStore{})
	res, err := svc.Ingest(context.Background(), memberOf(hhA, userA), []ClientEvent{cookedEntry(entryAhead, "2026-W38")})
	if err != nil || res.Accepted != 1 {
		t.Fatalf("Ingest = %+v, %v", res, err)
	}
}
