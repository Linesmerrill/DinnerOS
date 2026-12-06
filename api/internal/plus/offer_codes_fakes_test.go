package plus

import (
	"context"
	"fmt"
	"slices"
	"sync"
	"time"
)

// memoryOfferCodes is an in-memory OfferCodeStore following the Mongo
// contract.
type memoryOfferCodes struct {
	mu      sync.Mutex
	codes   []memoryCode
	keys    map[string]bool
	months  []FreeMonth
	alerts  bool
	daily   map[string]time.Time
	batches []BatchRecord
	next    int
	// refs are qualified referrals for Report: ID -> rewarded.
	refs map[string]bool
}

type memoryCode struct {
	code, key, state, household, month, offer, batch string
	expires, redeemable                              time.Time
	revealed                                         bool
}

func newMemoryOfferCodes() *memoryOfferCodes {
	return &memoryOfferCodes{keys: map[string]bool{}, daily: map[string]time.Time{}, refs: map[string]bool{}}
}

// stock adds n codes ending at expires.
func (s *memoryOfferCodes) stock(n int, expires time.Time) {
	codes := make([]string, 0, n)
	for range n {
		codes = append(codes, devCode())
	}
	_, _ = s.Import(context.Background(), codes, OfferBatch{Offer: "test", Batch: "test", ExpiresAt: expires}, time.Now())
}

func (s *memoryOfferCodes) AddMonth(_ context.Context, m FreeMonth) (FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, old := range s.months {
		if MonthKey(old.ReferralID, old.Role) == MonthKey(m.ReferralID, m.Role) {
			return old, nil
		}
	}
	s.next++
	m.ID, m.State = fmt.Sprintf("%024x", 0xf000+s.next), MonthOwed
	s.months = append(s.months, m)
	return m, nil
}

func (s *memoryOfferCodes) Months(_ context.Context, householdID string) ([]FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []FreeMonth
	for _, m := range s.months {
		if m.HouseholdID == householdID {
			out = append(out, m)
		}
	}
	return out, nil
}

func (s *memoryOfferCodes) Owed(_ context.Context, limit int) ([]FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []FreeMonth
	for _, m := range s.months {
		if m.State == MonthOwed && len(out) < limit {
			out = append(out, m)
		}
	}
	return out, nil
}

func (s *memoryOfferCodes) monthLocked(id string) int {
	for i, m := range s.months {
		if m.ID == id {
			return i
		}
	}
	return -1
}

func (s *memoryOfferCodes) Give(_ context.Context, monthID string, now, notBefore time.Time) (GiveResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	i := s.monthLocked(monthID)
	if i < 0 {
		return GiveEmpty, ErrFreeMonthNotFound
	}
	if st := s.months[i].State; st != MonthOwed && st != MonthHeld {
		return GiveGiven, nil
	}
	used := map[string]bool{}
	for _, c := range s.codes {
		if c.household == s.months[i].HouseholdID && c.month != monthID && (c.state == codeGiven || c.state == codeRedeemed) {
			used[c.offer] = true
		}
	}
	best := -1
	for j, c := range s.codes {
		if c.state == codeAvailable && c.expires.After(notBefore) && !c.redeemable.After(now) && !used[c.offer] &&
			(best < 0 || c.expires.Before(s.codes[best].expires)) {
			best = j
		}
	}
	if best < 0 {
		if len(used) == 0 {
			return GiveEmpty, nil
		}
		if s.months[i].State == MonthOwed {
			s.months[i].State = MonthHeld
		}
		return GiveHeld, nil
	}
	c := &s.codes[best]
	c.state, c.household, c.month = codeGiven, s.months[i].HouseholdID, monthID
	s.months[i].State, s.months[i].GivenAt, s.months[i].CodeExpiresAt = MonthReady, now, c.expires
	return GiveGiven, nil
}

func (s *memoryOfferCodes) Held(_ context.Context, limit int) ([]FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []FreeMonth
	for _, m := range s.months {
		if m.State == MonthHeld && len(out) < limit {
			out = append(out, m)
		}
	}
	return out, nil
}

func (s *memoryOfferCodes) MarkNotified(_ context.Context, monthID string, at time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if i := s.monthLocked(monthID); i >= 0 && s.months[i].NotifiedAt.IsZero() {
		s.months[i].NotifiedAt = at
	}
	return nil
}

func (s *memoryOfferCodes) Unnotified(_ context.Context, before time.Time, limit int) ([]FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []FreeMonth
	for _, m := range s.months {
		if m.State == MonthReady && m.NotifiedAt.IsZero() && m.GivenAt.Before(before) && len(out) < limit {
			out = append(out, m)
		}
	}
	return out, nil
}

func (s *memoryOfferCodes) ClaimAlert(_ context.Context, kind string, now time.Time, every time.Duration) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if last, ok := s.daily[kind]; ok && now.Sub(last) < every {
		return false, nil
	}
	s.daily[kind] = now
	return true, nil
}

func (s *memoryOfferCodes) RecordBatch(_ context.Context, b BatchRecord) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := range s.batches {
		if s.batches[i].ID == b.ID {
			made := s.batches[i].MadeByAPI
			imported, added := s.batches[i].ImportedAt, s.batches[i].Added
			s.batches[i] = b
			s.batches[i].MadeByAPI = made || b.MadeByAPI
			if b.ImportedAt.IsZero() {
				s.batches[i].ImportedAt, s.batches[i].Added = imported, added
			}
			return nil
		}
	}
	s.batches = append([]BatchRecord{b}, s.batches...)
	return nil
}

func (s *memoryOfferCodes) Batches(context.Context) ([]BatchRecord, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.batches), nil
}

func (s *memoryOfferCodes) Report(_ context.Context, since time.Time) (FreeMonthReport, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := FreeMonthReport{Since: since}
	for id, rewarded := range s.refs {
		out.Referrals++
		roles := []string{RoleReferred}
		if rewarded {
			roles = append(roles, RoleReferrer)
		}
		for _, role := range roles {
			out.Months++
			found := false
			for _, m := range s.months {
				if MonthKey(m.ReferralID, m.Role) != MonthKey(id, role) {
					continue
				}
				found = true
				switch m.State {
				case MonthReady:
					out.Ready++
				case MonthRedeemed:
					out.Redeemed++
				case MonthHeld:
					out.Held++
				default:
					out.Owed++
				}
			}
			if !found {
				out.Missing++
			}
		}
	}
	out.GotNothing = out.Owed + out.Held + out.Missing
	return out, nil
}

func (s *memoryOfferCodes) ExpiredGiven(_ context.Context, now time.Time, limit int) ([]FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []FreeMonth
	for _, m := range s.months {
		if m.State == MonthReady && !m.CodeExpiresAt.After(now) && len(out) < limit {
			out = append(out, m)
		}
	}
	return out, nil
}

func (s *memoryOfferCodes) Requeue(_ context.Context, monthID string, _ time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	for j := range s.codes {
		if s.codes[j].month == monthID {
			s.codes[j].state, s.codes[j].month, s.codes[j].code = codeExpired, "", ""
		}
	}
	if i := s.monthLocked(monthID); i >= 0 && s.months[i].State == MonthReady {
		s.months[i].State, s.months[i].GivenAt, s.months[i].CodeExpiresAt, s.months[i].RevealedAt = MonthOwed, time.Time{}, time.Time{}, time.Time{}
	}
	return nil
}

func (s *memoryOfferCodes) Reveal(_ context.Context, householdID, monthID string, now time.Time) (string, FreeMonth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	i := s.monthLocked(monthID)
	if i < 0 || s.months[i].HouseholdID != householdID {
		return "", FreeMonth{}, ErrFreeMonthNotFound
	}
	switch s.months[i].State {
	case MonthOwed:
		return "", FreeMonth{}, ErrFreeMonthOwed
	case MonthRedeemed:
		return "", FreeMonth{}, ErrFreeMonthRedeemed
	}
	for j := range s.codes {
		if s.codes[j].month == monthID {
			s.codes[j].revealed = true
			if s.months[i].RevealedAt.IsZero() {
				s.months[i].RevealedAt = now
			}
			return s.codes[j].code, s.months[i], nil
		}
	}
	return "", FreeMonth{}, ErrFreeMonthNotFound
}

func (s *memoryOfferCodes) MarkRedeemed(_ context.Context, householdID string, at time.Time) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	best := -1
	for i, m := range s.months {
		if m.HouseholdID == householdID && m.State == MonthReady && !m.RevealedAt.IsZero() &&
			(best < 0 || m.RevealedAt.Before(s.months[best].RevealedAt)) {
			best = i
		}
	}
	if best < 0 {
		return false, nil
	}
	s.months[best].State, s.months[best].RedeemedAt = MonthRedeemed, at
	for j := range s.codes {
		if s.codes[j].month == s.months[best].ID {
			s.codes[j].state, s.codes[j].code = codeRedeemed, ""
		}
	}
	return true, nil
}

func (s *memoryOfferCodes) Import(_ context.Context, codes []string, b OfferBatch, _ time.Time) (ImportResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var res ImportResult
	for _, c := range codes {
		k := OfferCodeKey(c)
		if s.keys[k] {
			res.Duplicates++
			continue
		}
		s.keys[k] = true
		s.codes = append(s.codes, memoryCode{code: c, key: k, state: codeAvailable, expires: b.ExpiresAt, redeemable: b.RedeemableAt, offer: b.Offer, batch: b.Batch})
		res.Added++
	}
	if res.Added > 0 {
		s.alerts = false
	}
	return res, nil
}

func (s *memoryOfferCodes) Stock(_ context.Context, now time.Time) (OfferStock, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var st OfferStock
	for _, c := range s.codes {
		switch c.state {
		case codeAvailable:
			if c.expires.After(now.Add(CodeMinLife)) {
				st.Available++
				if c.redeemable.After(now) {
					st.NotYetReady++
				} else {
					st.Ready++
				}
				if c.expires.After(now.Add(RefillMinLife)) {
					st.Lasting++
				}
			} else {
				st.Expired++
			}
		case codeGiven:
			st.Given++
			if c.revealed {
				st.Revealed++
			}
		case codeRedeemed:
			st.Redeemed++
		}
	}
	for _, m := range s.months {
		switch m.State {
		case MonthOwed:
			st.Owed++
			if !m.EarnedAt.After(now.Add(-LateAfter)) {
				st.Late++
			}
		case MonthHeld:
			st.Held++
		}
	}
	if len(s.codes) > 0 {
		st.Batches = []BatchStock{{Offer: "test", Batch: "test"}}
	}
	return st, nil
}

func (s *memoryOfferCodes) ClaimShortageAlert(context.Context, time.Time) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.alerts {
		return false, nil
	}
	s.alerts = true
	return true, nil
}

func (s *memoryOfferCodes) PurgeHousehold(_ context.Context, householdID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	for j := range s.codes {
		c := &s.codes[j]
		if c.household != householdID {
			continue
		}
		if c.state == codeGiven && !c.revealed {
			c.state, c.household, c.month = codeAvailable, "", ""
		} else {
			c.state, c.household, c.month, c.code = codeDeleted, "", "", ""
		}
	}
	s.months = slices.DeleteFunc(s.months, func(m FreeMonth) bool { return m.HouseholdID == householdID })
	return nil
}

// memoryAlerts records alert emails.
type memoryAlerts struct {
	mu   sync.Mutex
	sent []string
}

func (a *memoryAlerts) SendPlain(_ context.Context, _, subject, text string) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.sent = append(a.sent, subject+"\n"+text)
	return nil
}
