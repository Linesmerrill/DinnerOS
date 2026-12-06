package plus

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// The free month code pool refills itself (decision 772). When fewer than
// RefillBelow codes with more than RefillMinLife left are in the pool or on
// their way from Apple, the API makes a batch of RefillBatch one-time-use
// codes on the "Invite free month" offer through the App Store Connect API,
// and imports the codes once Apple hands them over. A run starts the moment
// a code is given (kickRefill), with every hourly sweep, and from the daily
// GitHub workflow; a lease in plus_locks keeps two runs (on two dynos, or a
// dyno and the workflow) from making two batches. Nothing here ever logs or
// returns a code.

// Refill numbers.
const (
	// RefillBelow is the pool size that starts a refill.
	RefillBelow = 1000
	// RefillBatch is how many codes a refill asks Apple for: the pool keeps
	// at least this many after it.
	RefillBatch = 2000
	// RefillMinLife: codes ending sooner don't count toward RefillBelow, so
	// a new batch is made a month before the old one runs out.
	RefillMinLife = 30 * 24 * time.Hour
	// RedeemableDelay is how long Apple may take to make new codes work.
	// No code is given before its batch is this old.
	RedeemableDelay = time.Hour
	// LowPoolAlert: fewer ready codes than this emails staff (once a day).
	LowPoolAlert = 50
	// MaxBatchesPerDay stops a broken import from making batch after batch
	// against Apple's quarterly limit.
	MaxBatchesPerDay = 2
	// Apple's batch size limits for one-time-use codes.
	appleMinBatch = 500
	appleMaxBatch = 25000
	// valuesLateAfter: a batch whose codes Apple still won't hand over this
	// long after it was made is a failure staff hear about.
	valuesLateAfter = 2 * time.Hour
	refillLockKey   = "offercodes:refill"
	refillLease     = 15 * time.Minute
	refillTimeout   = 10 * time.Minute
	// refillGap is the least time between two runs that call Apple when the
	// trigger is a code being given.
	refillGap = 2 * time.Minute
	// alertEvery is the least time between two alerts of one kind.
	alertEvery = 24 * time.Hour
)

// Alert kinds (ClaimAlert).
const (
	AlertRefillFailed = "refill-failed"
	AlertPoolLow      = "pool-low"
	AlertLate         = "late"
)

// AppleBatch is one batch of one-time-use codes in App Store Connect.
type AppleBatch struct {
	ID        string
	Codes     int
	CreatedAt time.Time
	// ExpiresAt is the start (UTC) of the day Apple's batch expires.
	ExpiresAt  time.Time
	Active     bool
	Production bool
}

// OfferCodeMaker makes and reads batches of one-time-use codes on the
// invite offer. *AppStoreOfferCodes implements it.
type OfferCodeMaker interface {
	// Batches lists the offer's batches.
	Batches(ctx context.Context) ([]AppleBatch, error)
	// CreateBatch asks Apple for n codes that expire on expires' day.
	CreateBatch(ctx context.Context, n int, expires time.Time) (AppleBatch, error)
	// Values returns a batch's codes as Apple's CSV. A secret: never log it.
	Values(ctx context.Context, batchID string) (string, error)
}

// RejectedError marks an error Apple gave for the request itself (a 4xx),
// as opposed to the network or Apple being down.
type RejectedError interface {
	error
	Rejected() bool
}

// RefillOptions turns on the automatic refill.
type RefillOptions struct {
	Maker OfferCodeMaker
	// Offer is the offer's reference name, filed on each imported code.
	Offer string
	// Locks holds the lease; required.
	Locks LockStore
}

type refiller struct {
	opts RefillOptions
	// busy is one run at a time in this process; the lease covers others.
	busy atomic.Bool
	// wg waits for kicked runs (tests).
	wg        sync.WaitGroup
	mu        sync.Mutex
	lastApple time.Time
}

// ErrRefillOff is returned when the automatic refill isn't configured.
var ErrRefillOff = errors.New("plus: automatic free month code refill is off")

// WithRefill turns on the automatic refill. It returns s.
func (s *Service) WithRefill(o RefillOptions) *Service {
	if o.Maker == nil || o.Locks == nil {
		s.refill = nil
		return s
	}
	if strings.TrimSpace(o.Offer) == "" {
		o.Offer = DefaultOfferName
	}
	s.refill = &refiller{opts: o}
	return s
}

// DefaultOfferName is the invite offer's reference name in App Store Connect.
const DefaultOfferName = "Invite free month"

// RefillEnabled reports whether the pool refills itself.
func (s *Service) RefillEnabled() bool { return s.refill != nil }

// RefillPlan says whether the pool needs a new batch.
type RefillPlan struct {
	Needed bool `json:"needed"`
	// Count is how many codes to ask for.
	Count int `json:"count"`
	// Have is codes in the pool with more than RefillMinLife left; Coming,
	// codes in batches Apple hasn't handed over yet.
	Have   int `json:"have"`
	Coming int `json:"coming"`
}

// PlanRefill decides from the pool's lasting codes and the codes on their
// way: below RefillBelow, ask for enough to reach RefillBatch more, within
// Apple's batch limits.
func PlanRefill(have, coming int) RefillPlan {
	p := RefillPlan{Have: have, Coming: coming}
	if have+coming >= RefillBelow {
		return p
	}
	p.Needed = true
	p.Count = min(max(RefillBatch, appleMinBatch), appleMaxBatch)
	return p
}

// BatchExpiry is the furthest expiry Apple allows for a batch made at now:
// six months out, less a day so it is strictly inside the limit.
func BatchExpiry(now time.Time) time.Time { return monthsAhead(now, 6).AddDate(0, 0, -1) }

// fallbackExpiry is used if Apple turns BatchExpiry down.
func fallbackExpiry(now time.Time) time.Time { return monthsAhead(now, 5) }

// monthsAhead is the start (UTC) of the same day n months after now, or
// that month's last day when it is shorter (Aug 31 + 6 is Feb 28).
func monthsAhead(now time.Time, n int) time.Time {
	now = now.UTC()
	first := time.Date(now.Year(), now.Month()+time.Month(n), 1, 0, 0, 0, 0, time.UTC)
	last := first.AddDate(0, 1, -1).Day()
	return first.AddDate(0, 0, min(now.Day(), last)-1)
}

// RefillResult says what one refill run did. Never a code.
type RefillResult struct {
	// Ran is false when the pool was full enough to skip, or Busy.
	Ran bool `json:"ran"`
	// Busy is set when another run held the lease.
	Busy bool `json:"busy"`
	// Imported codes added from BatchesImported batches.
	Imported        int `json:"imported"`
	BatchesImported int `json:"batchesImported"`
	// Created is the size of the batch made (CreatedBatch is Apple's ID).
	Created      int    `json:"created"`
	CreatedBatch string `json:"createdBatch,omitempty"`
	// Waiting counts batches whose codes Apple hasn't handed over yet.
	Waiting int        `json:"waiting"`
	Filled  int        `json:"filled"`
	Plan    RefillPlan `json:"plan"`
	Stock   OfferStock `json:"stock"`
}

// RefillOfferCodes runs one refill now. force calls Apple even when the
// pool is full (to pick up batches made by hand, and as the daily
// backstop); it still only makes a batch when PlanRefill says so.
func (s *Service) RefillOfferCodes(ctx context.Context, force bool) (RefillResult, error) {
	r := s.refill
	if r == nil || s.offerCodes == nil {
		return RefillResult{}, ErrRefillOff
	}
	if !r.busy.CompareAndSwap(false, true) {
		return RefillResult{Busy: true}, nil
	}
	defer r.busy.Store(false)
	return s.refillOnce(ctx, force)
}

// kickRefill starts a refill in the background unless one is running in
// this process. It returns at once; the run checks the pool first, so a
// kick with a full pool costs one count.
func (s *Service) kickRefill() {
	r := s.refill
	if r == nil || !r.busy.CompareAndSwap(false, true) {
		return
	}
	r.wg.Add(1)
	go func() {
		defer r.wg.Done()
		defer r.busy.Store(false)
		ctx, cancel := context.WithTimeout(context.Background(), refillTimeout)
		defer cancel()
		if _, err := s.refillOnce(ctx, false); err != nil {
			s.logger.ErrorContext(ctx, "free month code refill failed", "error", err)
		}
	}()
}

// waitRefill waits for kicked runs to finish (tests).
func (s *Service) waitRefill() {
	if s.refill != nil {
		s.refill.wg.Wait()
	}
}

func (s *Service) refillOnce(ctx context.Context, force bool) (RefillResult, error) {
	r := s.refill
	now := s.now().UTC()
	var res RefillResult
	st, err := s.offerCodes.Stock(ctx, now)
	if err != nil {
		return res, s.refillFailed(ctx, now, "count the pool", err)
	}
	res.Stock, res.Plan = st, PlanRefill(st.Lasting, 0)
	if !force {
		if !res.Plan.Needed {
			s.checkPool(ctx, st, now)
			return res, nil
		}
		r.mu.Lock()
		recent := !r.lastApple.IsZero() && now.Sub(r.lastApple) < refillGap
		if !recent {
			r.lastApple = now
		}
		r.mu.Unlock()
		if recent {
			return res, nil
		}
	}
	got, err := r.opts.Locks.Acquire(ctx, refillLockKey, now, now.Add(refillLease))
	if err != nil {
		return res, s.refillFailed(ctx, now, "take the refill lease", err)
	}
	if !got {
		res.Busy = true
		return res, nil
	}
	defer func() {
		if err := r.opts.Locks.Release(context.WithoutCancel(ctx), refillLockKey); err != nil {
			s.logger.WarnContext(ctx, "release refill lease", "error", err)
		}
	}()
	res.Ran = true

	coming, late, err := s.importAppleBatches(ctx, now, &res)
	if err != nil {
		return res, s.refillFailed(ctx, now, "import batches from App Store Connect", err)
	}
	if st, err = s.offerCodes.Stock(ctx, now); err != nil {
		return res, s.refillFailed(ctx, now, "count the pool", err)
	}
	res.Plan = PlanRefill(st.Lasting, coming)
	if res.Plan.Needed {
		b, err := s.makeBatch(ctx, now, res.Plan.Count)
		if err != nil {
			return res, s.refillFailed(ctx, now, "make a batch in App Store Connect", err)
		}
		res.Created, res.CreatedBatch = b.Codes, b.ID
		s.logger.InfoContext(ctx, "free month code batch made", "batch", b.ID, "codes", b.Codes, "expires", b.ExpiresAt.Format(time.DateOnly))
		// Apple usually needs a while before it hands the codes over; the
		// next run picks them up if not now.
		if waiting, err := s.importBatch(ctx, now, b, &res); err != nil {
			return res, s.refillFailed(ctx, now, "import the new batch", err)
		} else if waiting {
			res.Waiting++
		}
	}
	if res.Imported > 0 {
		if res.Filled, err = s.FillOwed(ctx); err != nil {
			s.logger.ErrorContext(ctx, "give refilled codes to waiting months", "error", err)
		}
	}
	if st, err = s.offerCodes.Stock(ctx, now); err == nil {
		res.Stock = st
		s.checkPool(ctx, st, now)
	}
	s.logger.InfoContext(ctx, "free month code refill", "imported", res.Imported, "batchesImported", res.BatchesImported,
		"created", res.Created, "waiting", res.Waiting, "filled", res.Filled, "ready", res.Stock.Ready, "lasting", res.Stock.Lasting)
	if late > 0 {
		return res, s.refillFailed(ctx, now, "import batches from App Store Connect",
			fmt.Errorf("%d batch(es) still have no codes from Apple more than %s after they were made", late, valuesLateAfter))
	}
	return res, nil
}

// importAppleBatches imports every live production batch on the offer not
// yet in the pool. It returns how many codes are still on their way, and
// how many batches have been on their way too long.
func (s *Service) importAppleBatches(ctx context.Context, now time.Time, res *RefillResult) (coming, late int, err error) {
	apple, err := s.refill.opts.Maker.Batches(ctx)
	if err != nil {
		return 0, 0, err
	}
	recorded, err := s.offerCodes.Batches(ctx)
	if err != nil {
		return 0, 0, err
	}
	done := map[string]bool{}
	for _, b := range recorded {
		if !b.ImportedAt.IsZero() {
			done[b.ID] = true
		}
	}
	for _, b := range apple {
		if !b.Active || !b.Production || done[b.ID] || !b.ExpiresAt.After(now.Add(CodeMinLife)) {
			continue
		}
		waiting, err := s.importBatch(ctx, now, b, res)
		if err != nil {
			return coming, late, err
		}
		if waiting {
			coming += b.Codes
			res.Waiting++
			if !b.CreatedAt.IsZero() && now.Sub(b.CreatedAt) > valuesLateAfter {
				late++
			}
		}
	}
	return coming, late, nil
}

// importBatch reads one batch's codes from Apple and adds them to the pool.
// waiting is true when Apple hasn't handed them over yet.
func (s *Service) importBatch(ctx context.Context, now time.Time, b AppleBatch, res *RefillResult) (waiting bool, err error) {
	csv, err := s.refill.opts.Maker.Values(ctx, b.ID)
	if err != nil {
		// Not ready yet, or Apple is down: either way, next run.
		s.logger.WarnContext(ctx, "free month code batch not ready", "batch", b.ID, "error", err)
		return true, nil
	}
	codes, _ := ParseOfferCodes(csv)
	if len(codes) == 0 {
		return true, nil
	}
	created := b.CreatedAt
	if created.IsZero() {
		created = now
	}
	batch := OfferBatch{Offer: s.refill.opts.Offer, Batch: b.ID, ExpiresAt: b.ExpiresAt, RedeemableAt: created.Add(RedeemableDelay)}
	got, err := s.offerCodes.Import(ctx, codes, batch, now)
	if err != nil {
		return false, err
	}
	rec := BatchRecord{
		ID: b.ID, Offer: batch.Offer, Codes: b.Codes, CreatedAt: created, ExpiresAt: b.ExpiresAt,
		RedeemableAt: batch.RedeemableAt, ImportedAt: now, Added: got.Added,
	}
	if err := s.offerCodes.RecordBatch(ctx, rec); err != nil {
		return false, err
	}
	res.Imported += got.Added
	res.BatchesImported++
	s.logger.InfoContext(ctx, "free month code batch imported", "batch", b.ID, "added", got.Added, "duplicates", got.Duplicates)
	return false, nil
}

// makeBatch asks Apple for n codes, at most MaxBatchesPerDay a day, and
// records the batch before anything else can fail.
func (s *Service) makeBatch(ctx context.Context, now time.Time, n int) (AppleBatch, error) {
	recorded, err := s.offerCodes.Batches(ctx)
	if err != nil {
		return AppleBatch{}, err
	}
	today := 0
	for _, b := range recorded {
		if b.MadeByAPI && now.Sub(b.CreatedAt) < 24*time.Hour {
			today++
		}
	}
	if today >= MaxBatchesPerDay {
		return AppleBatch{}, fmt.Errorf("already made %d batches in the last day; not making another", today)
	}
	maker := s.refill.opts.Maker
	b, err := maker.CreateBatch(ctx, n, BatchExpiry(now))
	var rejected RejectedError
	if err != nil && errors.As(err, &rejected) && rejected.Rejected() {
		s.logger.WarnContext(ctx, "App Store Connect refused the longest expiry; trying five months", "error", err)
		b, err = maker.CreateBatch(ctx, n, fallbackExpiry(now))
	}
	if err != nil {
		return AppleBatch{}, err
	}
	if b.CreatedAt.IsZero() {
		b.CreatedAt = now
	}
	if b.Codes == 0 {
		b.Codes = n
	}
	rec := BatchRecord{
		ID: b.ID, Offer: s.refill.opts.Offer, Codes: b.Codes, CreatedAt: b.CreatedAt, ExpiresAt: b.ExpiresAt,
		RedeemableAt: b.CreatedAt.Add(RedeemableDelay), MadeByAPI: true,
	}
	if err := s.offerCodes.RecordBatch(ctx, rec); err != nil {
		return b, fmt.Errorf("record batch %s: %w", b.ID, err)
	}
	return b, nil
}

// refillFailed emails staff (once a day) and returns err with the step.
func (s *Service) refillFailed(ctx context.Context, now time.Time, step string, err error) error {
	err = fmt.Errorf("refill: %s: %w", step, err)
	s.logger.ErrorContext(ctx, "free month code refill failed", "step", step, "error", err)
	if ok, cerr := s.offerCodes.ClaimAlert(ctx, AlertRefillFailed, now, alertEvery); cerr == nil && ok {
		s.sendAlert(ctx, "DinnerOS: free month code refill failed",
			"The automatic refill of free month codes failed while trying to "+step+".\n\n"+
				"Error: "+err.Error()+"\n\n"+
				"Months that earned a code keep waiting and get one as soon as a refill works. "+
				"Run it again from GitHub (Actions, Free month codes, Run workflow) once it's fixed. "+
				"See docs/deployment.md, Free month codes.")
	}
	return err
}

// checkPool emails staff when few codes are ready, or months wait too long.
// Each at most once a day.
func (s *Service) checkPool(ctx context.Context, st OfferStock, now time.Time) {
	if s.alerts == nil || s.alertTo == "" {
		return
	}
	stocked := len(st.Batches) > 0 || st.Owed > 0
	if stocked && st.Ready < LowPoolAlert {
		if ok, err := s.offerCodes.ClaimAlert(ctx, AlertPoolLow, now, alertEvery); err == nil && ok {
			refill := "The automatic refill is off: make a batch by hand (docs/deployment.md, Free month codes)."
			if s.refill != nil {
				refill = "The automatic refill is on; if this keeps coming, check the refill (GitHub Actions, Free month codes)."
			}
			s.sendAlert(ctx, "DinnerOS: free month codes are running low",
				fmt.Sprintf("Free month codes ready to give: %d. On their way (less than an hour old): %d. Months waiting: %d.\n\n%s",
					st.Ready, st.NotYetReady, st.Owed, refill))
		}
	}
	if st.Late > 0 {
		if ok, err := s.offerCodes.ClaimAlert(ctx, AlertLate, now, alertEvery); err == nil && ok {
			s.sendAlert(ctx, "DinnerOS: free months waiting for a code",
				fmt.Sprintf("%d free month(s) have waited more than %s for a code. Codes ready: %d.\n\n"+
					"They get one as soon as codes are in the pool. See docs/deployment.md, Free month codes.",
					st.Late, LateAfter, st.Ready))
		}
	}
}

// SweepOfferCodes is the hourly check: a refill run when the refill is on,
// and the low-pool and waiting alerts either way.
func (s *Service) SweepOfferCodes(ctx context.Context) {
	if s.offerCodes == nil {
		return
	}
	if s.refill != nil {
		if _, err := s.RefillOfferCodes(ctx, false); err != nil && ctx.Err() == nil {
			s.logger.ErrorContext(ctx, "free month code refill failed", "error", err)
		}
		return
	}
	now := s.now().UTC()
	st, err := s.offerCodes.Stock(ctx, now)
	if err != nil {
		s.logger.ErrorContext(ctx, "count free month codes", "error", err)
		return
	}
	s.checkPool(ctx, st, now)
}

// OfferBatches lists the Apple batches the API recorded, newest first.
func (s *Service) OfferBatches(ctx context.Context) ([]BatchRecord, error) {
	if s.offerCodes == nil {
		return nil, ErrReferralsOff
	}
	return s.offerCodes.Batches(ctx)
}

// FreeMonthReport counts the months paid by referrals that qualified since.
func (s *Service) FreeMonthReport(ctx context.Context, since time.Time) (FreeMonthReport, error) {
	if s.offerCodes == nil {
		return FreeMonthReport{}, ErrReferralsOff
	}
	return s.offerCodes.Report(ctx, since)
}
