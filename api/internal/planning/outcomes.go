package planning

import (
	"context"
	"errors"
	"slices"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/events"
)

// A planned meal's "did you make it?" answer is a household fact: one member
// taps Cooked and every phone should say so. The answer is stored as the
// recipe.cooked or recipe.skipped event the app sends, tied to the entry; the
// plan carries the newest one per entry, so every member's Menu reads it.

// EventLister reads stored events. *events.Service implements it.
type EventLister interface {
	List(ctx context.Context, q events.Query) ([]events.Event, error)
}

// Outcome kinds.
const (
	OutcomeCooked  = "cooked"
	OutcomeSkipped = "skipped"
)

// EntryOutcomeResponse is what happened to a planned meal.
type EntryOutcomeResponse struct {
	// Kind is cooked or skipped.
	Kind string `json:"kind"`
	// Reason is the skip reason, when one was given.
	Reason string `json:"reason,omitempty"`
	// By is the member who answered; empty for a meal assumed made.
	By string    `json:"by"`
	At time.Time `json:"at"`
	// Implicit is true for a meal nobody answered for, counted as made when
	// its week ended (decision 662).
	Implicit bool `json:"implicit,omitempty"`
}

// outcomeLookback is how far before the week's first day an answer is looked
// for: a meal can be cooked early, and the plan is a week long.
const outcomeLookback = 14 * 24 * time.Hour

// withOutcomes fills each entry's answer from the household's events. A
// failed lookup leaves them out: the plan still loads, and the app keeps what
// it recorded itself.
func (h *Handler) withOutcomes(ctx context.Context, householdID string, resp *PlanResponse) {
	if h.opts.Outcomes == nil || len(resp.Entries) == 0 {
		return
	}
	start, err := time.Parse(time.DateOnly, resp.StartDate)
	if err != nil {
		return
	}
	list, err := h.opts.Outcomes.List(ctx, events.Query{
		HouseholdID: householdID, Types: []events.Type{events.TypeRecipeCooked, events.TypeRecipeSkipped},
		Since: start.Add(-outcomeLookback), Newest: true,
	})
	if err != nil {
		h.logger.WarnContext(ctx, "load meal outcomes", "error", err)
		return
	}
	newest := map[string]EntryOutcomeResponse{}
	for _, e := range list {
		var entryID string
		outcome := EntryOutcomeResponse{By: e.UserID, At: e.OccurredAt.UTC()}
		switch p := e.Payload.(type) {
		case events.RecipeCooked:
			entryID, outcome.Kind, outcome.Implicit = p.EntryID, OutcomeCooked, p.Implicit
		case events.RecipeSkipped:
			entryID, outcome.Kind, outcome.Reason = p.EntryID, OutcomeSkipped, p.Reason
		}
		if entryID == "" {
			continue
		}
		// Any member's answer beats the end of the week's assumption, even
		// one that reached the server late from a phone that was offline.
		if prev, seen := newest[entryID]; !seen || (prev.Implicit && !outcome.Implicit) {
			newest[entryID] = outcome
		}
	}
	// A meal can't have been made before its day. An answer given before
	// the API refused that, or one whose meal was moved to a later day, isn't
	// shown (Hark's build 123 review: "Made" on Wednesday, seen on Monday).
	today := ""
	if h.opts.Service != nil {
		if t, err := h.opts.Service.Today(ctx, householdID); err == nil {
			today = t
		} else {
			h.logger.WarnContext(ctx, "load household today", "error", err)
		}
	}
	for i := range resp.Entries {
		o, ok := newest[resp.Entries[i].ID]
		if !ok {
			continue
		}
		if o.Kind == OutcomeCooked && isFuture(resp.Entries[i].Date, today) {
			continue
		}
		resp.Entries[i].Outcome = &o
	}
}

// isFuture reports whether date (YYYY-MM-DD) is after today. An unscheduled
// meal, or an unknown today, is never in the future.
func isFuture(date *string, today string) bool {
	return date != nil && *date != "" && today != "" && *date > today
}

// Today is the household's date (YYYY-MM-DD) in its time zone.
func (s *Service) Today(ctx context.Context, householdID string) (string, error) {
	now, _, err := s.householdClock(ctx, householdID)
	if err != nil {
		return "", err
	}
	return now.Format(time.DateOnly), nil
}

// FutureEntryIDs returns those of ids that are planned in week on a day after
// the household's today, so the events module can refuse them being marked
// made. An unscheduled meal, an unknown entry, and a week nobody planned
// return none.
func (s *Service) FutureEntryIDs(ctx context.Context, householdID, week string, ids []string) ([]string, error) {
	w, err := ParseWeek(week)
	if err != nil || len(ids) == 0 {
		return nil, nil
	}
	p, err := s.store.GetPlan(ctx, householdID, w)
	if errors.Is(err, ErrNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	now, first, err := s.householdClock(ctx, householdID)
	if err != nil {
		return nil, err
	}
	p.FirstDay = first
	today := now.Format(time.DateOnly)
	var out []string
	for _, e := range p.Entries {
		if !slices.Contains(ids, e.ID) {
			continue
		}
		if date := p.DateOf(e.Day); date != "" && date > today {
			out = append(out, e.ID)
		}
	}
	return out, nil
}
