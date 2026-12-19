package cooking

import (
	"context"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
)

const hh = "66e5a1f2c3b4a5d6e7f80a01"

func newStore(t *testing.T) *Store {
	t.Helper()
	client := mongotest.Client(t)
	if err := client.EnsureIndexes(context.Background(), Indexes()...); err != nil {
		t.Fatal(err)
	}
	return NewStore(client.Database())
}

// Two devices checking things off at once both land; the step and the day's
// timers are shared; another dish has its own checks but the same timers.
func TestIntegrationSessionsMergeAcrossDevices(t *testing.T) {
	s := newStore(t)
	ctx := context.Background()
	date := "2026-09-28"

	if got, err := s.Get(ctx, hh, "tacos", date); err != nil || len(got.Checked) != 0 || got.CurrentStep != nil {
		t.Fatalf("empty session = %+v, %v", got, err)
	}
	if _, err := s.Apply(ctx, hh, "tacos", date, []Op{{Kind: "check", IDs: []string{"a", "b"}}}); err != nil {
		t.Fatal(err)
	}
	// The other device, which hadn't seen a or b.
	step := 3
	got, err := s.Apply(ctx, hh, "tacos", date, []Op{{Kind: "check", IDs: []string{"c"}}, {Kind: "uncheck", IDs: []string{"a"}}, {Kind: "step", Step: &step}})
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Checked) != 2 || got.CurrentStep == nil || *got.CurrentStep != 3 {
		t.Fatalf("merged = %+v, want b and c checked, step 3", got)
	}

	ends := time.Now().Add(5 * time.Minute).UTC().Truncate(time.Millisecond)
	timer := Timer{ID: "t1", Label: "Pasta", TotalSeconds: 600, EndsAt: &ends}
	if _, err := s.Apply(ctx, hh, "tacos", date, []Op{{Kind: "timer", Timer: &timer}}); err != nil {
		t.Fatal(err)
	}
	other, err := s.Get(ctx, hh, "bread", date)
	if err != nil || len(other.Checked) != 0 || len(other.Timers) != 1 || !other.Timers[0].EndsAt.Equal(ends) {
		t.Fatalf("another dish = %+v, %v; want no checks and the same timer", other, err)
	}
	// Updating a timer replaces it; removing it removes it.
	timer.Finished, timer.EndsAt = true, nil
	if got, _ = s.Apply(ctx, hh, "bread", date, []Op{{Kind: "timer", Timer: &timer}}); len(got.Timers) != 1 || !got.Timers[0].Finished {
		t.Errorf("updated timer = %+v", got.Timers)
	}
	if got, _ = s.Apply(ctx, hh, "bread", date, []Op{{Kind: "removeTimer", ID: "t1"}}); len(got.Timers) != 0 {
		t.Errorf("after remove = %+v", got.Timers)
	}
	if _, err := s.Apply(ctx, hh, "tacos", "not-a-date", []Op{{Kind: "check", IDs: []string{"x"}}}); err == nil {
		t.Error("a bad date should be rejected")
	}
}

// A timer the app can send is kept, never turned away: a label past 80
// characters is cut short and one past 12 hours stays at 12. Turned away, the
// app sent it again and again and its kitchen stopped updating.
func TestIntegrationLongTimersAreKeptShortened(t *testing.T) {
	s := newStore(t)
	ctx := context.Background()
	date := "2026-12-13"
	ends := time.Now().Add(time.Hour).UTC().Truncate(time.Millisecond)
	long := "Step 3, Sweet Chili Glazed Chicken Thighs with Garlicky Green Beans and Jasmine Rice"
	timer := Timer{ID: "t1", Label: long, TotalSeconds: 12*3600 + 60, EndsAt: &ends}
	got, err := s.Apply(ctx, hh, "dinner", date, []Op{{Kind: "timer", Timer: &timer}})
	if err != nil {
		t.Fatalf("a long timer was turned away: %v", err)
	}
	if len(got.Timers) != 1 || len([]rune(got.Timers[0].Label)) != MaxLabel || got.Timers[0].TotalSeconds != MaxTimerSeconds {
		t.Errorf("stored = %+v, want an %d-character label and 12 hours", got.Timers, MaxLabel)
	}
	if _, err := s.Apply(ctx, hh, "dinner", date, []Op{{Kind: "timer", Timer: &Timer{ID: "", Label: "x", TotalSeconds: 60}}}); err == nil {
		t.Error("a timer with no id was kept")
	}
}

// Three timers started one after another are all kept, in the order they were
// started, and a change to the first replaces it where it is: it's never
// missing from the kitchen, even for a moment between two writes.
func TestIntegrationTimerChangesKeepEveryTimer(t *testing.T) {
	s := newStore(t)
	ctx := context.Background()
	date := "2026-12-13"
	ends := time.Now().Add(20 * time.Minute).UTC().Truncate(time.Millisecond)
	for _, tm := range []Timer{
		{ID: "a", Label: "Rice", TotalSeconds: 1080, EndsAt: &ends},
		{ID: "b", Label: "Meatballs", TotalSeconds: 960, EndsAt: &ends},
		{ID: "c", Label: "Ginger", TotalSeconds: 30, EndsAt: &ends},
	} {
		if _, err := s.Apply(ctx, hh, "dinner", date, []Op{{Kind: "timer", Timer: &tm}}); err != nil {
			t.Fatal(err)
		}
	}
	left := 300
	paused := Timer{ID: "a", Label: "Rice", TotalSeconds: 1080, RemainingSeconds: &left}
	got, err := s.Apply(ctx, hh, "dinner", date, []Op{{Kind: "timer", Timer: &paused}})
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, tm := range got.Timers {
		ids = append(ids, tm.ID)
	}
	if len(ids) != 3 || ids[0] != "a" || ids[1] != "b" || ids[2] != "c" || got.Timers[0].RemainingSeconds == nil {
		t.Errorf("timers = %v (%+v), want a (paused), b, c", ids, got.Timers)
	}
}

// Timers that share a label and a length are still separate timers: tapping the
// same time again starts another, and the kitchen never merges or replaces them.
// A change to one leaves its twin alone.
func TestIntegrationTimersWithTheSameLabelAndLengthBothPersist(t *testing.T) {
	s := newStore(t)
	ctx := context.Background()
	date := "2026-12-14"
	ends := time.Now().Add(30 * time.Second).UTC().Truncate(time.Millisecond)
	for _, tm := range []Timer{
		{ID: "one", Label: "Ginger 30 sec", TotalSeconds: 30, EndsAt: &ends},
		{ID: "two", Label: "Ginger 30 sec (2)", TotalSeconds: 30, EndsAt: &ends},
		{ID: "three", Label: "Ginger 30 sec (2)", TotalSeconds: 30, EndsAt: &ends},
	} {
		if _, err := s.Apply(ctx, hh, "dinner", date, []Op{{Kind: "timer", Timer: &tm}}); err != nil {
			t.Fatal(err)
		}
	}
	left := 10
	paused := Timer{ID: "two", Label: "Ginger 30 sec (2)", TotalSeconds: 30, RemainingSeconds: &left}
	got, err := s.Apply(ctx, hh, "dinner", date, []Op{{Kind: "timer", Timer: &paused}})
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, tm := range got.Timers {
		ids = append(ids, tm.ID)
	}
	if len(ids) != 3 || ids[0] != "one" || ids[1] != "two" || ids[2] != "three" {
		t.Fatalf("timers = %v, want one, two, three", ids)
	}
	if got.Timers[1].RemainingSeconds == nil || got.Timers[2].RemainingSeconds != nil || got.Timers[0].RemainingSeconds != nil {
		t.Errorf("pausing two changed its twins: %+v", got.Timers)
	}
	// Seen from another dish on the same day, the same three.
	other, err := s.Get(ctx, hh, "other", date)
	if err != nil || len(other.Timers) != 3 {
		t.Errorf("another dish sees %d timers (err %v), want 3", len(other.Timers), err)
	}
}
