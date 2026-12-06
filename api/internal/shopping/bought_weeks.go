package shopping

import (
	"context"
	"fmt"
)

// WeekBought reports whether the household's groceries for week were bought:
// a member marked the week ordered, or its list was sent to a store's cart
// (any handoff but one the store refused outright). It implements
// planning.BoughtWeekSource, so a meal moved from that week asks on the Shop
// list whether its ingredients were bought then (Merrill, Dec 6).
func (s *Service) WeekBought(ctx context.Context, householdID, week string) (bool, error) {
	if householdID == "" {
		return false, errHouseholdRequired
	}
	ordered, err := s.orderedWeek(ctx, householdID, week)
	if err != nil {
		return false, err
	}
	if ordered != nil {
		return true, nil
	}
	handoffs, err := s.store.ListHandoffs(ctx, householdID, HandoffFilter{Week: week, Limit: 10})
	if err != nil {
		return false, fmt.Errorf("list the week's handoffs: %w", err)
	}
	for _, h := range handoffs {
		if h.ClosedReason != ClosedCartFailed {
			return true, nil
		}
	}
	return false, nil
}
