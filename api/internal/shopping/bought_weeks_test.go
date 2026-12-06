package shopping

import (
	"context"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
)

// boughtStore is an orderStore with fixed handoffs per week.
type boughtStore struct {
	*orderStore
	handoffs map[string][]Handoff
}

func (s *boughtStore) ListHandoffs(_ context.Context, householdID string, f HandoffFilter) ([]Handoff, error) {
	return s.handoffs[householdID+"/"+f.Week], nil
}

var _ planning.BoughtWeekSource = (*Service)(nil)

// A week's groceries count as bought when the week was marked ordered or its
// list was sent to a store's cart; a send the store refused outright put
// nothing in the cart, and a week with neither wasn't bought.
func TestWeekBought(t *testing.T) {
	store := &boughtStore{orderStore: newOrderStore(), handoffs: map[string][]Handoff{
		testHousehold + "/2026-W40": {{ID: "h1", Active: true}},
		testHousehold + "/2026-W41": {{ID: "h2", ClosedReason: ClosedCartFailed}},
		testHousehold + "/2026-W42": {{ID: "h3", ClosedReason: ClosedOrdered}},
	}}
	store.weeks[testHousehold+"/2026-W39"] = OrderedWeek{HouseholdID: testHousehold, Week: "2026-W39"}
	svc := NewService(ServiceOptions{Store: store})

	for week, want := range map[string]bool{
		"2026-W39": true,  // marked ordered
		"2026-W40": true,  // sent to the cart
		"2026-W41": false, // the store refused the first send
		"2026-W42": true,  // sent, then ordered
		"2026-W43": false, // nothing
	} {
		got, err := svc.WeekBought(context.Background(), testHousehold, week)
		if err != nil {
			t.Fatalf("%s: %v", week, err)
		}
		if got != want {
			t.Errorf("WeekBought(%s) = %v, want %v", week, got, want)
		}
	}
	if _, err := svc.WeekBought(context.Background(), "", "2026-W39"); err == nil {
		t.Error("WeekBought without a household must fail")
	}
}
