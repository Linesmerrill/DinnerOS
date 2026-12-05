package plus

import (
	"fmt"
	"sync"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
)

// A batch under an hour old is never given; once it is, the soonest-ending
// code that lasts is given first. Stock counts them apart.
func TestIntegrationGiveWaitsForRedeemableAndTakesSoonest(t *testing.T) {
	store, _ := mongoOfferCodes(t)
	ctx := t.Context()
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	// New: Apple takes these from 12:50. Old download: no wait.
	_, _ = store.Import(ctx, []string{"NEWLATE00001", "NEWSOON00001"}, OfferBatch{Offer: "o", Batch: "new", ExpiresAt: now.Add(40 * 24 * time.Hour), RedeemableAt: now.Add(50 * time.Minute)}, now)
	_, _ = store.Import(ctx, []string{"OLD000000001"}, OfferBatch{Offer: "o", Batch: "old", ExpiresAt: now.Add(170 * 24 * time.Hour)}, now)
	_, _ = store.Import(ctx, []string{"ENDING000001"}, OfferBatch{Offer: "o", Batch: "ending", ExpiresAt: now.Add(5 * 24 * time.Hour)}, now)
	st, err := store.Stock(ctx, now)
	if err != nil || st.Available != 3 || st.Ready != 1 || st.NotYetReady != 2 || st.Lasting != 3 || st.Expired != 1 {
		t.Fatalf("stock = %+v, %v", st, err)
	}
	a, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: householdHex(1), ReferralID: "a", Role: RoleReferred, EarnedAt: now})
	if r, _ := store.Give(ctx, a.ID, now, now.Add(CodeMinLife)); r != GiveGiven {
		t.Fatal("no code")
	}
	if code, _, _ := store.Reveal(ctx, householdHex(1), a.ID, now); code != "OLD000000001" {
		t.Errorf("gave %q; the new batch isn't redeemable yet", code)
	}
	b, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: householdHex(2), ReferralID: "b", Role: RoleReferred, EarnedAt: now})
	if r, _ := store.Give(ctx, b.ID, now.Add(30*time.Minute), now.Add(30*time.Minute+CodeMinLife)); r != GiveEmpty {
		t.Errorf("at 12:30 = %v, want empty", r)
	}
	later := now.Add(51 * time.Minute)
	if r, _ := store.Give(ctx, b.ID, later, later.Add(CodeMinLife)); r != GiveGiven {
		t.Fatal("no code after an hour")
	}
	if st, _ := store.Stock(ctx, later); st.Ready != 1 || st.NotYetReady != 0 || st.Given != 2 {
		t.Errorf("stock later = %+v", st)
	}
}

// Two months of one household racing for codes of one offer: one gets a
// code, the other is held, and no code is left marked given to nobody.
func TestIntegrationOneCodePerHouseholdPerOfferUnderRace(t *testing.T) {
	store, client := mongoOfferCodes(t)
	ctx := t.Context()
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	var codes []string
	for i := range 10 {
		codes = append(codes, fmt.Sprintf("SAME%08d", i))
	}
	_, _ = store.Import(ctx, codes, OfferBatch{Offer: "Invite free month", Batch: "b", ExpiresAt: now.Add(150 * 24 * time.Hour)}, now)
	for round := range 5 {
		household := householdHex(100 + round)
		var months []FreeMonth
		for i := range 2 {
			m, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: household, ReferralID: fmt.Sprintf("r%d-%d", round, i), Role: RoleReferrer, EarnedAt: now})
			months = append(months, m)
		}
		var wg sync.WaitGroup
		results := make([]GiveResult, 2)
		for i, m := range months {
			wg.Add(1)
			go func() {
				defer wg.Done()
				r, err := store.Give(ctx, m.ID, now, now.Add(CodeMinLife))
				if err != nil {
					t.Error(err)
				}
				results[i] = r
			}()
		}
		wg.Wait()
		ms, _ := store.Months(ctx, household)
		ready, held := 0, 0
		for _, m := range ms {
			switch m.State {
			case MonthReady:
				ready++
			case MonthHeld:
				held++
			}
		}
		if ready != 1 || held != 1 {
			t.Errorf("round %d: results %v, months %+v", round, results, ms)
		}
	}
	coll := client.Database().Collection(OfferCodesCollection)
	if n, _ := coll.CountDocuments(ctx, bson.D{{Key: "state", Value: codeGiven}}); n != 5 {
		t.Errorf("given codes = %d, want 5", n)
	}
	if n, _ := coll.CountDocuments(ctx, bson.D{{Key: "state", Value: codeGiven}, {Key: "monthId", Value: bson.D{{Key: "$exists", Value: false}}}}); n != 0 {
		t.Errorf("%d codes given to no month", n)
	}
	if st, _ := store.Stock(ctx, now); st.Held != 5 || st.Available != 5 {
		t.Errorf("stock = %+v", st)
	}
	// A code from another offer goes to a held month.
	_, _ = store.Import(ctx, []string{"OTHER0000001"}, OfferBatch{Offer: "Invite thank-you month", Batch: "t", ExpiresAt: now.Add(150 * 24 * time.Hour)}, now)
	held, _ := store.Held(ctx, 10)
	if r, _ := store.Give(ctx, held[0].ID, now, now.Add(CodeMinLife)); r != GiveGiven {
		t.Errorf("held month with another offer = %v", r)
	}
	// A code that ran out unused frees the offer for that household.
	_, _ = store.Import(ctx, []string{"SHORT0000001"}, OfferBatch{Offer: "short", Batch: "s", ExpiresAt: now.Add(20 * 24 * time.Hour)}, now)
	m, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: householdHex(200), ReferralID: "short", Role: RoleReferred, EarnedAt: now})
	_, _ = store.Give(ctx, m.ID, now, now.Add(CodeMinLife))
	later := now.Add(21 * 24 * time.Hour)
	if err := store.Requeue(ctx, m.ID, later); err != nil {
		t.Fatal(err)
	}
	_, _ = store.Import(ctx, []string{"SHORT0000002"}, OfferBatch{Offer: "short", Batch: "s2", ExpiresAt: later.Add(90 * 24 * time.Hour)}, later)
	if r, _ := store.Give(ctx, m.ID, later, later.Add(CodeMinLife)); r != GiveGiven {
		t.Errorf("after an unused code ran out = %v, want a new code from the same offer", r)
	}
}

// Alerts of one kind go out once a day; batches are recorded once and stay
// imported; notified months leave the delivery list.
func TestIntegrationAlertsBatchesAndDelivery(t *testing.T) {
	store, _ := mongoOfferCodes(t)
	ctx := t.Context()
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	for i, c := range []struct {
		at   time.Time
		kind string
		want bool
	}{
		{now, AlertPoolLow, true}, {now.Add(time.Hour), AlertPoolLow, false}, {now.Add(time.Hour), AlertLate, true},
		{now.Add(23 * time.Hour), AlertPoolLow, false}, {now.Add(24 * time.Hour), AlertPoolLow, true},
	} {
		if got, err := store.ClaimAlert(ctx, c.kind, c.at, 24*time.Hour); err != nil || got != c.want {
			t.Errorf("claim %d (%s) = %v, %v; want %v", i, c.kind, got, err, c.want)
		}
	}
	// Two racing claims: one wins.
	var wg sync.WaitGroup
	var mu sync.Mutex
	wins := 0
	for range 5 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if ok, _ := store.ClaimAlert(ctx, AlertRefillFailed, now, 24*time.Hour); ok {
				mu.Lock()
				wins++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if wins != 1 {
		t.Errorf("racing claims won %d, want 1", wins)
	}

	b := BatchRecord{ID: "apple-1", Offer: "o", Codes: 2000, CreatedAt: now, ExpiresAt: now.Add(180 * 24 * time.Hour), RedeemableAt: now.Add(time.Hour), MadeByAPI: true}
	if err := store.RecordBatch(ctx, b); err != nil {
		t.Fatal(err)
	}
	b.MadeByAPI, b.ImportedAt, b.Added = false, now.Add(10*time.Minute), 2000
	_ = store.RecordBatch(ctx, b)
	b.ImportedAt, b.Added = time.Time{}, 0
	_ = store.RecordBatch(ctx, b) // a later record without import keeps it imported
	got, err := store.Batches(ctx)
	if err != nil || len(got) != 1 || !got[0].MadeByAPI || got[0].ImportedAt.IsZero() || got[0].Added != 2000 {
		t.Errorf("batches = %+v, %v", got, err)
	}

	_, _ = store.Import(ctx, []string{"TELL00000001"}, OfferBatch{Offer: "o", Batch: "b", ExpiresAt: now.Add(90 * 24 * time.Hour)}, now)
	m, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: hh, ReferralID: "r", Role: RoleReferred, EarnedAt: now})
	_, _ = store.Give(ctx, m.ID, now, now.Add(CodeMinLife))
	if list, _ := store.Unnotified(ctx, now, 10); len(list) != 0 {
		t.Errorf("unnotified before grace = %+v", list)
	}
	if list, _ := store.Unnotified(ctx, now.Add(time.Hour), 10); len(list) != 1 {
		t.Fatalf("unnotified = %+v", list)
	}
	_ = store.MarkNotified(ctx, m.ID, now)
	if list, _ := store.Unnotified(ctx, now.Add(time.Hour), 10); len(list) != 0 {
		t.Errorf("still unnotified = %+v", list)
	}
}

// The report counts months by referrals that qualified since the day:
// with a code, without, and never recorded.
func TestIntegrationFreeMonthReport(t *testing.T) {
	store, client := mongoOfferCodes(t)
	ctx := t.Context()
	since := time.Date(2026, 11, 30, 0, 0, 0, 0, time.UTC)
	refs := client.Database().Collection(ReferralsCollection)
	mk := func(i int, qualified time.Time, rewarded bool, state ReferralState) string {
		id := bson.NewObjectID()
		hid, _ := bson.ObjectIDFromHex(householdHex(300 + i))
		rid, _ := bson.ObjectIDFromHex(householdHex(400 + i))
		if _, err := refs.InsertOne(ctx, bson.D{
			{Key: "_id", Value: id}, {Key: "householdId", Value: hid}, {Key: "referrerId", Value: rid},
			{Key: "at", Value: qualified}, {Key: "state", Value: string(state)}, {Key: "qualifiedAt", Value: qualified},
			{Key: "referrerRewarded", Value: rewarded},
		}); err != nil {
			t.Fatal(err)
		}
		return id.Hex()
	}
	before := mk(0, since.Add(-time.Hour), true, StateQualified)
	a := mk(1, since.Add(time.Hour), true, StateQualified)    // both months
	b := mk(2, since.Add(2*time.Hour), false, StateQualified) // new household only
	_ = mk(3, since.Add(3*time.Hour), true, StatePending)     // not qualified
	_, _ = store.Import(ctx, []string{"REPORT000001"}, OfferBatch{Offer: "o", Batch: "b", ExpiresAt: since.Add(90 * 24 * time.Hour)}, since)
	for _, m := range []FreeMonth{
		{HouseholdID: householdHex(300), ReferralID: before, Role: RoleReferred},
		{HouseholdID: householdHex(301), ReferralID: a, Role: RoleReferred},
		{HouseholdID: householdHex(401), ReferralID: a, Role: RoleReferrer},
	} {
		m.EarnedAt = since.Add(time.Hour)
		got, _ := store.AddMonth(ctx, m)
		if m.ReferralID == a && m.Role == RoleReferred {
			_, _ = store.Give(ctx, got.ID, since.Add(time.Hour), since.Add(time.Hour+CodeMinLife))
		}
	}
	_ = b // its month was never recorded: missing
	rep, err := store.Report(ctx, since)
	if err != nil {
		t.Fatal(err)
	}
	if rep.Referrals != 2 || rep.Months != 3 || rep.Ready != 1 || rep.Owed != 1 || rep.Missing != 1 || rep.GotNothing != 2 ||
		rep.OldestWaiting == nil || !rep.OldestWaiting.Equal(since.Add(time.Hour)) {
		t.Errorf("report = %+v", rep)
	}
}

// Two dynos refilling at once against MongoDB: the lease in plus_locks
// lets one make a batch; the import is then given out, and a second import
// of the same batch adds nothing.
func TestIntegrationRefillLeaseAndImport(t *testing.T) {
	store, client := mongoOfferCodes(t)
	ctx := t.Context()
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	clock := func() time.Time { return now }
	maker := newFakeMaker(clock)
	maker.hold = make(chan struct{})
	dyno := func() *Service {
		s := NewService(newMemoryStore(), true)
		s.WithOfferCodes(OfferCodeOptions{Store: store})
		s.WithRefill(RefillOptions{Maker: maker, Offer: DefaultOfferName, Locks: NewMongoLocks(client.Database())})
		s.now = clock
		return s
	}
	a, b := dyno(), dyno()
	var wg sync.WaitGroup
	for _, s := range []*Service{a, b} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _ = s.RefillOfferCodes(ctx, true)
		}()
	}
	time.Sleep(100 * time.Millisecond)
	close(maker.hold)
	wg.Wait()
	if maker.made() != 1 {
		t.Fatalf("batches made = %d, want 1", maker.made())
	}
	maker.handOver("apple-batch-1")
	month, _ := store.AddMonth(ctx, FreeMonth{HouseholdID: hh, ReferralID: "r", Role: RoleReferred, EarnedAt: now})
	now = now.Add(2 * time.Hour)
	res, err := a.RefillOfferCodes(ctx, true)
	if err != nil || res.Imported != RefillBatch || res.Filled != 1 {
		t.Fatalf("import = %+v, %v", res, err)
	}
	if ms, _ := store.Months(ctx, hh); ms[0].ID != month.ID || ms[0].State != MonthReady {
		t.Errorf("month = %+v", ms)
	}
	// Re-importing the same batch adds nothing.
	got, _ := store.Import(ctx, maker.codes["apple-batch-1"], OfferBatch{Offer: DefaultOfferName, Batch: "apple-batch-1", ExpiresAt: now.Add(100 * 24 * time.Hour)}, now)
	if got.Added != 0 || got.Duplicates != RefillBatch {
		t.Errorf("re-import = %+v", got)
	}
	if res, _ := a.RefillOfferCodes(ctx, true); res.Imported != 0 || res.Created != 0 {
		t.Errorf("a third run = %+v", res)
	}
}
