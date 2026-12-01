package shopping

import "testing"

// A pack put away on the week's checklist was plainly ordered and is already
// in the pantry. "Did you order these?" must neither add it again ("all")
// nor mark it not ordered ("skip the rest"), which would also take its card
// off the checklist (Hark's build 123 review, round 12).
func TestIntegrationConfirmLeavesPutAwayLinesAlone(t *testing.T) {
	f, h := prepFixture(t)
	ctx := f.ctx
	session, err := f.svc.PrepSession(ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	card := prepCard(t, session, "Ground Beef")
	if _, _, err := f.svc.CompletePrepCard(ctx, f.actor, testWeek, card.ID, PrepInput{}); err != nil {
		t.Fatalf("CompletePrepCard: %v", err)
	}
	// "Skip the rest" with nothing named leaves the put-away beef pending (any
	// other line is marked not ordered).
	res, err := f.svc.Confirm(ctx, f.actor, h.ID, ConfirmInput{SkipRest: true})
	if err != nil {
		t.Fatalf("Confirm skipRest: %v", err)
	}
	for _, l := range res.Handoff.Lines {
		want := LineSkipped
		if l.ID == card.LineID {
			want = LinePending
		}
		if l.Status != want {
			t.Errorf("line %s (%s) = %s, want %s", l.ID, l.Name, l.Status, want)
		}
	}
	after, err := f.svc.PrepSession(ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	if again := prepCard(t, after, "Ground Beef"); again.Status != PrepDone {
		t.Errorf("the beef card after skip-the-rest = %s, want still done", again.Status)
	}
}

// "All" confirms every line but the put-away one, so the beef isn't added to
// the pantry a second time.
func TestIntegrationConfirmAllLeavesOutPutAwayLines(t *testing.T) {
	f, h := prepFixture(t)
	ctx := f.ctx
	session, err := f.svc.PrepSession(ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	card := prepCard(t, session, "Ground Beef")
	if _, _, err := f.svc.CompletePrepCard(ctx, f.actor, testWeek, card.ID, PrepInput{}); err != nil {
		t.Fatalf("CompletePrepCard: %v", err)
	}
	res, err := f.svc.Confirm(ctx, f.actor, h.ID, ConfirmInput{All: true})
	if err != nil {
		t.Fatalf("Confirm all: %v", err)
	}
	for _, p := range res.Purchases {
		if p.LineID == card.LineID {
			t.Errorf("the put-away beef was confirmed again: %+v", p)
		}
	}
	for _, l := range res.Handoff.Lines {
		if l.ID == card.LineID && l.Status != LinePending {
			t.Errorf("beef line = %s, want left pending", l.Status)
		}
		if l.ID != card.LineID && l.Status != LineConfirmed {
			t.Errorf("line %s (%s) = %s, want confirmed", l.ID, l.Name, l.Status)
		}
	}
}

// A skipped checklist card isn't put away: "all" still confirms its line.
func TestIntegrationConfirmAllIncludesASkippedPrepCard(t *testing.T) {
	f, h := prepFixture(t)
	ctx := f.ctx
	session, err := f.svc.PrepSession(ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	card := prepCard(t, session, "Ground Beef")
	if _, _, err := f.svc.SkipPrepCard(ctx, f.actor, testWeek, card.ID); err != nil {
		t.Fatalf("SkipPrepCard: %v", err)
	}
	res, err := f.svc.Confirm(ctx, f.actor, h.ID, ConfirmInput{All: true})
	if err != nil {
		t.Fatalf("Confirm all: %v", err)
	}
	for _, l := range res.Handoff.Lines {
		if l.ID == card.LineID && l.Status != LineConfirmed {
			t.Errorf("skipped-card beef line = %s, want confirmed", l.Status)
		}
	}
}
