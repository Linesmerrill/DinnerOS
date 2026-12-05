package plus

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
)

// fakeMaker is App Store Connect for the refill: batches it made, and
// whether Apple hands over each batch's codes yet.
type fakeMaker struct {
	mu      sync.Mutex
	now     func() time.Time
	batches []AppleBatch
	codes   map[string][]string
	ready   map[string]bool
	created int
	// listErr fails Batches; rejectLongest refuses BatchExpiry once.
	listErr       error
	rejectLongest bool
	expiries      []time.Time
	// hold, when set, makes CreateBatch wait for it (to overlap two runs).
	hold chan struct{}
	// readyAtOnce hands codes over right after a batch is made.
	readyAtOnce bool
}

type rejected struct{}

func (rejected) Error() string  { return "app store connect: 409 ENTITY_ERROR expiration date" }
func (rejected) Rejected() bool { return true }

func newFakeMaker(now func() time.Time) *fakeMaker {
	return &fakeMaker{now: now, codes: map[string][]string{}, ready: map[string]bool{}}
}

func (m *fakeMaker) Batches(context.Context) ([]AppleBatch, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.listErr != nil {
		return nil, m.listErr
	}
	return append([]AppleBatch(nil), m.batches...), nil
}

func (m *fakeMaker) CreateBatch(_ context.Context, n int, expires time.Time) (AppleBatch, error) {
	if m.hold != nil {
		<-m.hold
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.expiries = append(m.expiries, expires)
	if m.rejectLongest && expires.Equal(BatchExpiry(m.now())) {
		return AppleBatch{}, rejected{}
	}
	m.created++
	b := AppleBatch{ID: fmt.Sprintf("apple-batch-%d", m.created), Codes: n, CreatedAt: m.now(), ExpiresAt: expires, Active: true, Production: true}
	codes := make([]string, 0, n)
	for i := range n {
		codes = append(codes, fmt.Sprintf("APL%02dX%07d", m.created, i))
	}
	m.codes[b.ID], m.ready[b.ID] = codes, m.readyAtOnce
	m.batches = append(m.batches, b)
	return b, nil
}

func (m *fakeMaker) Values(_ context.Context, id string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.ready[id] {
		return "", errors.New("app store connect: 404 NOT_FOUND")
	}
	return "Code\n" + strings.Join(m.codes[id], "\n") + "\n", nil
}

func (m *fakeMaker) handOver(id string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.ready[id] = true
}

func (m *fakeMaker) made() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.created
}

// refillHarness is a referral harness with an empty pool and the refill on.
func refillHarness(t *testing.T, now time.Time) (*harness, *fakeMaker, *memoryLocks) {
	t.Helper()
	s, _, _, _ := referralService(t, now)
	h := harnessOf(s)
	h.offers.codes, h.offers.keys = nil, map[string]bool{}
	maker := newFakeMaker(func() time.Time { return h.s.now() })
	locks := &memoryLocks{m: map[string]time.Time{}}
	s.WithRefill(RefillOptions{Maker: maker, Offer: DefaultOfferName, Locks: locks})
	t.Cleanup(s.waitRefill)
	return h, maker, locks
}

func (h *harness) alertSubjects() []string {
	h.alerts.mu.Lock()
	defer h.alerts.mu.Unlock()
	var out []string
	for _, a := range h.alerts.sent {
		out = append(out, strings.SplitN(a, "\n", 2)[0])
	}
	return out
}

func countPrefix(list []string, prefix string) int {
	n := 0
	for _, s := range list {
		if strings.HasPrefix(s, prefix) {
			n++
		}
	}
	return n
}

func TestPlanRefill(t *testing.T) {
	for _, c := range []struct {
		have, coming int
		needed       bool
	}{
		{0, 0, true}, {999, 0, true}, {1000, 0, false}, {400, 599, true}, {400, 600, false}, {5000, 0, false},
	} {
		p := PlanRefill(c.have, c.coming)
		if p.Needed != c.needed {
			t.Errorf("PlanRefill(%d, %d) = %+v, want needed %v", c.have, c.coming, p, c.needed)
		}
		if p.Needed && p.Count != RefillBatch {
			t.Errorf("PlanRefill(%d, %d) asks for %d, want %d", c.have, c.coming, p.Count, RefillBatch)
		}
	}
}

func TestBatchExpiryIsInsideSixMonths(t *testing.T) {
	for _, c := range []struct{ now, want string }{
		{"2026-12-05", "2027-06-04"},
		{"2026-08-31", "2027-02-27"}, // Feb has 28 days: Feb 28 is six months, less a day
		{"2027-01-01", "2027-06-30"},
	} {
		now, _ := time.Parse(time.DateOnly, c.now)
		now = now.Add(15 * time.Hour)
		if got := BatchExpiry(now).Format(time.DateOnly); got != c.want {
			t.Errorf("BatchExpiry(%s) = %s, want %s", c.now, got, c.want)
		}
	}
	now := time.Date(2026, 12, 5, 9, 0, 0, 0, time.UTC)
	if got := fallbackExpiry(now).Format(time.DateOnly); got != "2027-05-05" {
		t.Errorf("fallbackExpiry = %s", got)
	}
}

// From an empty pool: the first run makes 2,000 codes; while Apple holds
// them back no second batch is made; once handed over they're imported,
// but no code is given until the batch is an hour old, and then the month
// that waited gets one and is told.
func TestRefillFromEmptyPool(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	ctx := t.Context()

	res, err := h.s.RefillOfferCodes(ctx, false)
	if err != nil || !res.Ran || res.Created != RefillBatch || res.Waiting != 1 || res.Imported != 0 {
		t.Fatalf("first run = %+v, %v", res, err)
	}
	if want := BatchExpiry(now); !maker.batches[0].ExpiresAt.Equal(want) {
		t.Errorf("expiry = %v, want %v", maker.batches[0].ExpiresAt, want)
	}
	// A month earned now waits: nothing is ready.
	qualifyOne(t, h.s)
	h.s.waitRefill()
	if m := h.months(hhB); len(m) != 1 || m[0].State != MonthOwed {
		t.Fatalf("months = %+v, want owed", m)
	}
	// Apple hasn't handed them over: the codes on their way count, so a
	// second run makes nothing.
	h.at(now.Add(5 * time.Minute))
	if res, err := h.s.RefillOfferCodes(ctx, true); err != nil || res.Created != 0 || res.Plan.Coming != RefillBatch {
		t.Fatalf("second run = %+v, %v", res, err)
	}
	maker.handOver("apple-batch-1")
	h.at(now.Add(20 * time.Minute))
	res, err = h.s.RefillOfferCodes(ctx, true)
	if err != nil || res.Imported != RefillBatch || res.BatchesImported != 1 || res.Created != 0 {
		t.Fatalf("import run = %+v, %v", res, err)
	}
	if res.Stock.NotYetReady != RefillBatch || res.Stock.Ready != 0 || res.Filled != 0 {
		t.Errorf("under an hour old: stock = %+v, filled %d", res.Stock, res.Filled)
	}
	if m := h.months(hhB); m[0].State != MonthOwed {
		t.Fatalf("a code under an hour old was given: %+v", m)
	}
	// An hour after Apple made them, the sweep gives them out.
	h.at(now.Add(61 * time.Minute))
	if n, err := h.s.FillOwed(ctx); err != nil || n != 2 {
		t.Fatalf("fill = %d, %v", n, err)
	}
	for _, id := range []string{hh, hhB} {
		m := h.months(id)
		if len(m) != 1 || m[0].State != MonthReady {
			t.Errorf("%s months = %+v", id, m)
		}
		if got := h.notes.to(id); got[len(got)-1].Title != FreeMonthReadyTitle {
			t.Errorf("%s told %+v", id, got)
		}
	}
	h.s.waitRefill()
	if maker.made() != 1 {
		t.Errorf("batches made = %d, want 1", maker.made())
	}
	if rec := h.offers.batches; len(rec) != 1 || rec[0].ImportedAt.IsZero() || !rec[0].MadeByAPI || rec[0].Added != RefillBatch {
		t.Errorf("batch records = %+v", rec)
	}
}

// Giving a code that takes the pool under the line starts a refill at once.
func TestGivingACodeKicksTheRefill(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	// 1,000 lasting codes: full enough.
	h.offers.stock(RefillBelow, now.Add(150*24*time.Hour))
	qualifyOne(t, h.s) // gives two
	h.s.waitRefill()
	if maker.made() != 1 {
		t.Fatalf("batches made = %d, want 1 after the pool went under %d", maker.made(), RefillBelow)
	}
	// Full now (998 + 2,000 on the way): no more.
	h.at(now.Add(time.Hour))
	h.s.kickRefill()
	h.s.waitRefill()
	if maker.made() != 1 {
		t.Errorf("batches made = %d, want 1", maker.made())
	}
}

// A full pool skips Apple; a pool whose codes all end within a month is
// refilled.
func TestRefillCountsOnlyCodesThatLast(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	h.offers.stock(3000, now.Add(90*24*time.Hour))
	if res, err := h.s.RefillOfferCodes(t.Context(), false); err != nil || res.Ran || maker.made() != 0 {
		t.Fatalf("full pool = %+v, %v; made %d", res, err, maker.made())
	}
	h.offers.codes, h.offers.keys = nil, map[string]bool{}
	h.offers.stock(3000, now.Add(20*24*time.Hour))
	if res, err := h.s.RefillOfferCodes(t.Context(), false); err != nil || res.Created != RefillBatch {
		t.Fatalf("ending pool = %+v, %v", res, err)
	}
}

// Two runs at once, on two dynos sharing the lease: one batch.
func TestRefillLeaseStopsTwoBatches(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, locks := refillHarness(t, now)
	maker.hold = make(chan struct{})
	// A second service on the same store, Apple and lease: another dyno.
	other := NewService(h.subs, true).WithReferrals(h.free, h.refs)
	other.WithOfferCodes(OfferCodeOptions{Store: h.offers})
	other.WithRefill(RefillOptions{Maker: maker, Offer: DefaultOfferName, Locks: locks})
	other.now = h.s.now

	var wg sync.WaitGroup
	results := make([]RefillResult, 2)
	for i, s := range []*Service{h.s, other} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i], _ = s.RefillOfferCodes(context.Background(), true)
		}()
	}
	// Let one reach Apple, then the other finds the lease held.
	time.Sleep(50 * time.Millisecond)
	close(maker.hold)
	wg.Wait()
	if maker.made() != 1 {
		t.Errorf("batches made = %d, want 1", maker.made())
	}
	if results[0].Busy == results[1].Busy {
		t.Errorf("results = %+v; want exactly one busy", results)
	}
	// The lease is free again afterwards.
	if ok, _ := locks.Acquire(t.Context(), refillLockKey, now, now.Add(time.Minute)); !ok {
		t.Error("lease left held")
	}
}

// Apple refusing the longest expiry gets a five-month batch instead.
func TestRefillFallsBackToAShorterExpiry(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	maker.rejectLongest = true
	res, err := h.s.RefillOfferCodes(t.Context(), true)
	if err != nil || res.Created != RefillBatch {
		t.Fatalf("run = %+v, %v", res, err)
	}
	if len(maker.expiries) != 2 || !maker.expiries[1].Equal(fallbackExpiry(now)) {
		t.Errorf("expiries asked = %v", maker.expiries)
	}
}

// A run that can't import never makes batch after batch.
func TestRefillMakesAtMostTwoBatchesADay(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	for i := range 4 {
		h.at(now.Add(time.Duration(i) * time.Hour))
		// Apple's list loses the batches, so each looks like the first.
		maker.mu.Lock()
		maker.batches = nil
		maker.mu.Unlock()
		_, _ = h.s.RefillOfferCodes(t.Context(), true)
	}
	if maker.made() != MaxBatchesPerDay {
		t.Errorf("batches made = %d, want %d", maker.made(), MaxBatchesPerDay)
	}
	if n := countPrefix(h.alertSubjects(), "DinnerOS: free month code refill failed"); n != 1 {
		t.Errorf("refill alerts = %d, want 1 (once a day)", n)
	}
}

// A failing refill emails once a day, and again the next day.
func TestRefillFailureAlertsOnceADay(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	maker.listErr = errors.New("app store connect: 401 NOT_AUTHORIZED")
	for i := range 3 {
		h.at(now.Add(time.Duration(i) * time.Hour))
		if _, err := h.s.RefillOfferCodes(t.Context(), true); err == nil {
			t.Fatal("want an error")
		}
	}
	if n := countPrefix(h.alertSubjects(), "DinnerOS: free month code refill failed"); n != 1 {
		t.Fatalf("alerts = %v", h.alertSubjects())
	}
	h.at(now.Add(25 * time.Hour))
	_, _ = h.s.RefillOfferCodes(t.Context(), true)
	if n := countPrefix(h.alertSubjects(), "DinnerOS: free month code refill failed"); n != 2 {
		t.Errorf("alerts next day = %v", h.alertSubjects())
	}
	for _, a := range h.alerts.sent {
		if strings.Contains(a, "APL") {
			t.Error("an alert holds a code")
		}
	}
}

// A batch Apple still holds back two hours on is a failure staff hear of.
func TestRefillBatchLateFromAppleAlerts(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, _, _ := refillHarness(t, now)
	if _, err := h.s.RefillOfferCodes(t.Context(), true); err != nil {
		t.Fatal(err)
	}
	h.at(now.Add(3 * time.Hour))
	if _, err := h.s.RefillOfferCodes(t.Context(), true); err == nil || !strings.Contains(err.Error(), "no codes from Apple") {
		t.Fatalf("err = %v", err)
	}
	if n := countPrefix(h.alertSubjects(), "DinnerOS: free month code refill failed"); n != 1 {
		t.Errorf("alerts = %v", h.alertSubjects())
	}
}

// Under 50 ready codes, and months waiting over two hours: one email each a
// day.
func TestPoolLowAndLateMonthsAlertOnceADay(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	s, _, _, _ := referralService(t, now)
	h := harnessOf(s)
	h.offers.codes, h.offers.keys = nil, map[string]bool{}
	h.offers.stock(10, now.Add(150*24*time.Hour))
	_, _ = h.offers.AddMonth(t.Context(), FreeMonth{HouseholdID: hhC, ReferralID: "late", Role: RoleReferred, EarnedAt: now.Add(-3 * time.Hour)})
	h.offers.mu.Lock()
	for i := range h.offers.codes {
		h.offers.codes[i].state = codeGiven // none left for it
	}
	h.offers.mu.Unlock()
	for i := range 3 {
		h.at(now.Add(time.Duration(i) * time.Hour))
		s.SweepOfferCodes(t.Context())
	}
	subjects := h.alertSubjects()
	if countPrefix(subjects, "DinnerOS: free month codes are running low") != 1 || countPrefix(subjects, "DinnerOS: free months waiting for a code") != 1 {
		t.Fatalf("alerts = %v", subjects)
	}
	h.at(now.Add(25 * time.Hour))
	s.SweepOfferCodes(t.Context())
	subjects = h.alertSubjects()
	if countPrefix(subjects, "DinnerOS: free month codes are running low") != 2 || countPrefix(subjects, "DinnerOS: free months waiting for a code") != 2 {
		t.Errorf("alerts next day = %v", subjects)
	}
}

// A pool that was never stocked, with nobody waiting, sends nothing.
func TestNoLowPoolAlertBeforeTheFirstBatch(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	s, _, _, _ := referralService(t, now)
	h := harnessOf(s)
	h.offers.codes, h.offers.keys = nil, map[string]bool{}
	s.SweepOfferCodes(t.Context())
	if got := h.alertSubjects(); len(got) != 0 {
		t.Errorf("alerts = %v", got)
	}
}

// Apple takes one code per offer per customer: a household's second month
// is held, never shown, and the sharer isn't promised it. A code from
// another offer fills it.
func TestSecondMonthFromTheSameOfferIsHeld(t *testing.T) {
	now := time.Date(2026, 11, 13, 12, 0, 0, 0, time.UTC)
	s, _, _, _ := referralService(t, now)
	h := harnessOf(s)
	code := h.code(hh)
	for _, id := range []string{hhB, hhC} {
		if _, err := h.redeem(id, code, "device-"+id); err != nil {
			t.Fatal(err)
		}
		h.setUp(id)
	}
	if r, held := h.countState(hh, MonthReady), h.countState(hh, MonthHeld); r != 1 || held != 1 {
		t.Fatalf("sharer has %d ready, %d held", r, held)
	}
	if shown := h.months(hh); len(shown) != 1 || shown[0].State != MonthReady {
		t.Errorf("shown = %+v", shown)
	}
	notes := h.notes.to(hh)
	if last := notes[len(notes)-1]; last.Body != "Okafors joined from your invite. "+ReferrerThanksText {
		t.Errorf("sharer told %q", last.Body)
	}
	// Held months never count as late or empty-pool alerts.
	if st, _ := h.offers.Stock(t.Context(), now.Add(3*time.Hour)); st.Held != 1 || st.Late != 0 || st.Owed != 0 {
		t.Errorf("stock = %+v", st)
	}
	// A code from another offer is given to it.
	_, _ = h.offers.Import(t.Context(), []string{"SECONDOFFER1"}, OfferBatch{Offer: "Invite thank-you month", Batch: "b", ExpiresAt: now.Add(150 * 24 * time.Hour)}, now)
	if n, err := s.FillOwed(t.Context()); err != nil || n != 1 {
		t.Fatalf("fill = %d, %v", n, err)
	}
	if r := h.countState(hh, MonthReady); r != 2 {
		t.Errorf("ready = %d, want 2", r)
	}
}

// A redeemed code still counts: the household never gets a second code
// from that offer.
func TestRedeemedCodeBlocksASecondFromTheSameOffer(t *testing.T) {
	now := time.Date(2026, 11, 13, 12, 0, 0, 0, time.UTC)
	s, _, _, _ := referralService(t, now)
	h := harnessOf(s)
	first, _ := h.offers.AddMonth(t.Context(), FreeMonth{HouseholdID: hh, ReferralID: "r1", Role: RoleReferrer, EarnedAt: now})
	if r, _ := h.offers.Give(t.Context(), first.ID, now, now.Add(CodeMinLife)); r != GiveGiven {
		t.Fatal("no code")
	}
	_, _, _ = h.offers.Reveal(t.Context(), hh, first.ID, now)
	_, _ = h.offers.MarkRedeemed(t.Context(), hh, now)
	second, _ := h.offers.AddMonth(t.Context(), FreeMonth{HouseholdID: hh, ReferralID: "r2", Role: RoleReferrer, EarnedAt: now})
	if r, _ := h.offers.Give(t.Context(), second.ID, now, now.Add(CodeMinLife)); r != GiveHeld {
		t.Errorf("second = %v, want held", r)
	}
}

// A failed notification leaves the month ready and shown; the sweep tells
// the household later, once.
func TestReadyMonthIsDeliveredWhenThePushFailed(t *testing.T) {
	now := time.Date(2026, 11, 13, 12, 0, 0, 0, time.UTC)
	s, _, _, _ := referralService(t, now)
	h := harnessOf(s)
	h.offers.codes, h.offers.keys = nil, map[string]bool{}
	qualifyOne(t, s) // owed: no codes
	h.offers.stock(10, now.Add(150*24*time.Hour))
	h.notes.mu.Lock()
	h.notes.fail = true
	h.notes.mu.Unlock()
	if n, err := s.FillOwed(t.Context()); err != nil || n != 2 {
		t.Fatalf("fill = %d, %v", n, err)
	}
	m := h.months(hhB)
	if len(m) != 1 || m[0].State != MonthReady || !m[0].NotifiedAt.IsZero() {
		t.Fatalf("months = %+v; want ready, shown, not told", m)
	}
	h.notes.mu.Lock()
	h.notes.fail = false
	h.notes.mu.Unlock()
	// Too soon: the call that gave it may still be telling them.
	if n, _ := s.DeliverReady(t.Context()); n != 0 {
		t.Errorf("delivered at once = %d", n)
	}
	h.at(now.Add(time.Hour))
	if n, err := s.DeliverReady(t.Context()); err != nil || n != 2 {
		t.Fatalf("delivered = %d, %v", n, err)
	}
	if got := h.notes.to(hhB); got[len(got)-1].Title != FreeMonthReadyTitle {
		t.Errorf("told %+v", got)
	}
	if n, _ := s.DeliverReady(t.Context()); n != 0 {
		t.Errorf("delivered twice")
	}
}

// Codes ending within two weeks are never given, and the soonest-ending
// code that lasts is given first.
func TestGiveSkipsEndingCodesAndTakesTheSoonestThatLasts(t *testing.T) {
	now := time.Date(2026, 11, 13, 12, 0, 0, 0, time.UTC)
	store := newMemoryOfferCodes()
	ctx := t.Context()
	_, _ = store.Import(ctx, []string{"ENDING000001"}, OfferBatch{Offer: "o", Batch: "a", ExpiresAt: now.Add(10 * 24 * time.Hour)}, now)
	_, _ = store.Import(ctx, []string{"LATER0000001"}, OfferBatch{Offer: "o", Batch: "b", ExpiresAt: now.Add(120 * 24 * time.Hour)}, now)
	_, _ = store.Import(ctx, []string{"SOONER000001"}, OfferBatch{Offer: "o", Batch: "c", ExpiresAt: now.Add(40 * 24 * time.Hour)}, now)
	m, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: hh, ReferralID: "r", Role: RoleReferred, EarnedAt: now})
	if r, _ := store.Give(ctx, m.ID, now, now.Add(CodeMinLife)); r != GiveGiven {
		t.Fatal("no code")
	}
	if code, _, _ := store.Reveal(ctx, hh, m.ID, now); code != "SOONER000001" {
		t.Errorf("gave %q, want the soonest-ending that lasts", code)
	}
}

// The refill and report routes: the admin token or an operator.
func TestOfferCodeAdminRoutes(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	h, maker, _ := refillHarness(t, now)
	maker.readyAtOnce = true
	h.offers.refs["000000000000000000000001"] = true
	const token = "0123456789abcdef0123456789abcdef"
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler(HandlerOptions{
		Service: h.s, Authorizer: twoHouseholds{}, Tokens: fakeTokens{}, Operators: []string{"op"}, AdminToken: token,
	}).Mount)
	do := func(method, path, user, admin string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, "/api/v1"+path, nil)
		if user != "" {
			req.Header.Set("Authorization", "Bearer token-"+user)
		}
		if admin != "" {
			req.Header.Set(AdminTokenHeader, admin)
		}
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		return rec
	}
	for name, c := range map[string]struct {
		user, admin string
		want        int
	}{
		"nobody":      {"", "", http.StatusUnauthorized},
		"member":      {"u1", "", http.StatusForbidden},
		"wrong token": {"op", "0123456789abcdef0123456789abcdeX", http.StatusUnauthorized},
		"short token": {"", token[:10], http.StatusUnauthorized},
	} {
		if rec := do(http.MethodGet, "/admin/plus/offer-codes/stock", c.user, c.admin); rec.Code != c.want {
			t.Errorf("%s: stock = %d, want %d", name, rec.Code, c.want)
		}
		if rec := do(http.MethodPost, "/admin/plus/offer-codes/refill", c.user, c.admin); rec.Code != c.want {
			t.Errorf("%s: refill = %d, want %d", name, rec.Code, c.want)
		}
	}
	if maker.made() != 0 {
		t.Fatal("a refused call made a batch")
	}
	rec := do(http.MethodPost, "/admin/plus/offer-codes/refill", "", token)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"created":2000`) || !strings.Contains(rec.Body.String(), `"imported":2000`) {
		t.Fatalf("refill = %d %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "APL01") {
		t.Error("the answer holds a code")
	}
	rec = do(http.MethodGet, "/admin/plus/offer-codes/stock", "op", "")
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"refillOn":true`) || !strings.Contains(rec.Body.String(), `"apple-batch-1"`) ||
		!strings.Contains(rec.Body.String(), `"notYetReady":2000`) || strings.Contains(rec.Body.String(), "APL01") {
		t.Errorf("stock = %d %s", rec.Code, rec.Body.String())
	}
	rec = do(http.MethodGet, "/admin/plus/free-months/report?since=2026-11-30", "", token)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"months":2`) || !strings.Contains(rec.Body.String(), `"gotNothing":2`) {
		t.Errorf("report = %d %s", rec.Code, rec.Body.String())
	}
	if rec := do(http.MethodGet, "/admin/plus/free-months/report?since=soon", "", token); rec.Code != http.StatusBadRequest {
		t.Errorf("bad since = %d", rec.Code)
	}
}

// With the refill off, the refill route says so; with no token set, a
// token is never accepted.
func TestOfferCodeRefillRouteWhenOff(t *testing.T) {
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	s, _, _, _ := referralService(t, now)
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler(HandlerOptions{Service: s, Authorizer: twoHouseholds{}, Tokens: fakeTokens{}, Operators: []string{"op"}}).Mount)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/admin/plus/offer-codes/refill", nil)
	req.Header.Set("Authorization", "Bearer token-op")
	rec := httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	if rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), "refill_off") {
		t.Errorf("refill off = %d %s", rec.Code, rec.Body.String())
	}
	req = httptest.NewRequest(http.MethodGet, "/api/v1/admin/plus/offer-codes/stock", nil)
	req.Header.Set(AdminTokenHeader, "anything-at-all-anything-at-all-anything")
	rec = httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("token with none set = %d", rec.Code)
	}
}
