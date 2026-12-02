package events

import (
	"context"
	"strings"
	"testing"
	"time"
)

// A cooked event may carry the leftover answers given when the meal was
// marked made: keep or toss, by item.
func TestIngestCookedLeftoverAnswers(t *testing.T) {
	store := &memoryStore{}
	svc, _ := newTestService(store)
	at := testNow.Add(-time.Hour).Format(time.RFC3339)
	cooked := func(payload string) ClientEvent {
		return ClientEvent{Type: string(TypeRecipeCooked), RecipeID: recipeA, OccurredAt: at, Payload: []byte(payload)}
	}
	many := make([]string, MaxCookedLeftovers+1)
	for i := range many {
		many[i] = `"i` + strings.Repeat("x", i%3) + string(rune('a'+i%26)) + string(rune('a'+i/26)) + `":"keep"`
	}
	res, err := svc.Ingest(context.Background(), memberOf(hhA, userA), []ClientEvent{
		0: cooked(`{"servings":2,"leftovers":{"crushed tomatoes":"toss","parmesan":"keep"}}`),
		1: cooked(`{"servings":2,"leftovers":{"crushed tomatoes":"later"}}`),
		2: cooked(`{"servings":2,"leftovers":{" ":"keep"}}`),
		3: cooked(`{"servings":2,"leftovers":{` + strings.Join(many, ",") + `}}`),
	})
	if err != nil {
		t.Fatal(err)
	}
	want := map[int]string{1: "keep or toss", 2: "item names", 3: "at most 50"}
	if res.Accepted != 1 || len(res.Rejected) != len(want) {
		t.Fatalf("result = %+v", res)
	}
	for _, rej := range res.Rejected {
		if !strings.Contains(rej.Message, want[rej.Index]) {
			t.Errorf("rejected[%d] = %q, want %q", rej.Index, rej.Message, want[rej.Index])
		}
	}
	stored := store.all()
	p, ok := stored[0].Payload.(RecipeCooked)
	if !ok || p.Leftovers == nil || (*p.Leftovers)["crushed tomatoes"] != "toss" || (*p.Leftovers)["parmesan"] != "keep" {
		t.Errorf("stored = %+v", stored[0].Payload)
	}
}
