package shopping

import (
	"context"
	"slices"
	"sync"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
)

// leftoverRows is an in-memory pantry.LeftoverStore.
type leftoverRows struct {
	mu   sync.Mutex
	rows []pantry.LeftoverPreference
}

func (m *leftoverRows) ListLeftoverPreferences(_ context.Context, householdID string) ([]pantry.LeftoverPreference, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []pantry.LeftoverPreference
	for _, p := range m.rows {
		if p.HouseholdID == householdID {
			out = append(out, p)
		}
	}
	return out, nil
}

func (m *leftoverRows) PutLeftoverPreference(_ context.Context, p pantry.LeftoverPreference) (pantry.LeftoverPreference, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if i := slices.IndexFunc(m.rows, func(r pantry.LeftoverPreference) bool { return r.HouseholdID == p.HouseholdID && r.Key == p.Key }); i >= 0 {
		m.rows[i] = p
	} else {
		m.rows = append(m.rows, p)
	}
	return p, nil
}

func (m *leftoverRows) DeleteLeftoverPreference(_ context.Context, householdID, key string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.rows = slices.DeleteFunc(m.rows, func(r pantry.LeftoverPreference) bool { return r.HouseholdID == householdID && r.Key == key })
	return nil
}

// A line the household doesn't keep is bought for the week and never goes in
// the pantry: "Ordered this week", not "In your pantry". The same order with
// Keep tracks it.
func TestIntegrationConfirmLeavesDontKeepOutOfThePantry(t *testing.T) {
	f := newFixture(t)
	f.pantry.SetLeftovers(&leftoverRows{}, f.recipes)
	if _, err := f.svc.UpdateSettings(f.ctx, f.actor, "walmart", "5435"); err != nil {
		t.Fatal(err)
	}
	f.save(t, "Milk", "https://www.walmart.com/ip/Test-Milk/100000004", &PackageSize{Quantity: "16", Unit: "floz"})
	f.save(t, "Kidney Beans", "https://www.walmart.com/ip/Test-Beans/100000005", &PackageSize{Quantity: "1", Unit: "can"})
	if _, err := f.pantry.SetLeftoverChoice(f.ctx, f.actor, "Kidney Beans", pantry.LeftoversDontKeep); err != nil {
		t.Fatal(err)
	}
	h, _, err := f.svc.CreateHandoff(f.ctx, f.actor, testWeek, "walmart", MatchInput{})
	if err != nil {
		t.Fatal(err)
	}
	milk, beans := lineFor(t, h.Proposal, "Milk"), lineFor(t, h.Proposal, "Kidney Beans")
	res, err := f.svc.Confirm(f.ctx, f.actor, h.ID, ConfirmInput{Lines: []ConfirmLine{{LineID: milk.ID}, {LineID: beans.ID}}})
	if err != nil {
		t.Fatal(err)
	}
	lines := map[string]HandoffLine{}
	for _, l := range res.Handoff.Lines {
		lines[l.Name] = l
	}
	if l := lines["Kidney Beans"]; l.Status != LineConfirmed || l.Pantry != PantryNotTracked || l.PurchaseID != "" {
		t.Errorf("Don't keep beans = %+v", l)
	}
	if l := lines["Milk"]; l.Pantry != PantryTracked || l.PurchaseID == "" {
		t.Errorf("kept milk = %+v", l)
	}
	items, err := f.pantry.List(f.ctx, testHousehold, pantry.ListQuery{})
	if err != nil {
		t.Fatal(err)
	}
	for _, it := range items {
		if it.Key == "kidney beans" {
			t.Errorf("beans went in the pantry: %+v", it)
		}
	}
	// This week's Shop tab: the beans were ordered, so not sent again.
	m, err := f.svc.Match(f.ctx, testHousehold, testWeek, "walmart", MatchInput{})
	if err != nil {
		t.Fatal(err)
	}
	if got := reasons(m); got[f.keys["Kidney Beans"]] != ExcludedOrdered {
		t.Errorf("beans after ordering = %v", got)
	}
}

// No freeze card or bulk-pack offer for what the household doesn't keep.
func TestIntegrationPrepSkipsDontKeep(t *testing.T) {
	f, h := prepFixture(t)
	f.pantry.SetLeftovers(&leftoverRows{}, f.recipes)
	session, err := f.svc.PrepSession(f.ctx, testHousehold, testWeek)
	if err != nil || len(session.Cards) != 1 {
		t.Fatalf("before = %+v, %v", session.Cards, err)
	}
	packs, err := f.svc.BulkPacks(f.ctx, testHousehold, h.ID)
	if err != nil || len(packs.Packs) != 1 {
		t.Fatalf("packs before = %+v, %v", packs.Packs, err)
	}
	if _, err := f.pantry.SetLeftoverChoice(f.ctx, f.actor, "Ground Beef", pantry.LeftoversDontKeep); err != nil {
		t.Fatal(err)
	}
	if session, err = f.svc.PrepSession(f.ctx, testHousehold, testWeek); err != nil || len(session.Cards) != 0 {
		t.Errorf("after Don't keep = %+v, %v", session.Cards, err)
	}
	if packs, err = f.svc.BulkPacks(f.ctx, testHousehold, h.ID); err != nil || len(packs.Packs) != 0 {
		t.Errorf("packs after Don't keep = %+v, %v", packs.Packs, err)
	}
	// Ask still offers the card: the card is the question.
	if _, err := f.pantry.SetLeftoverChoice(f.ctx, f.actor, "Ground Beef", pantry.LeftoversAsk); err != nil {
		t.Fatal(err)
	}
	if session, err = f.svc.PrepSession(f.ctx, testHousehold, testWeek); err != nil || len(session.Cards) != 1 {
		t.Errorf("after Ask = %+v, %v", session.Cards, err)
	}
}
