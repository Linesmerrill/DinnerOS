// Package plus is DinnerOS Plus: whether a household has it, and the
// RevenueCat webhook that keeps that true (decision 673).
//
// A household subscribes in the app through the App Store; RevenueCat
// validates the purchase and calls the webhook here with each change. The
// app user ID RevenueCat knows the purchase by is the household's ID, so Plus
// belongs to the household, not to the member who paid. Nothing here talks to
// RevenueCat or Apple: the webhook is the only way in, and it is checked with
// a shared secret.
package plus

import (
	"context"
	"errors"
	"log/slog"
	"slices"
	"strings"
	"time"
)

// EntitlementID is the RevenueCat entitlement that is DinnerOS Plus.
const EntitlementID = "plus"

// ErrNotFound means the household has never had Plus.
var ErrNotFound = errors.New("plus: not found")

// Entitlement is a household's Plus subscription as RevenueCat last told us.
type Entitlement struct {
	HouseholdID string
	ProductID   string
	// Trial is true while the household is in its free trial.
	Trial bool
	// ExpiresAt is when Plus ends unless it renews; zero for a purchase
	// that doesn't expire.
	ExpiresAt time.Time
	// WillRenew is false once the member turned off renewal.
	WillRenew bool
	// BillingIssue is true while Apple can't charge the renewal; Plus stays
	// on through Apple's grace period.
	BillingIssue bool
	// Ended is set by an EXPIRATION event, whatever ExpiresAt says.
	Ended bool
	// Environment is SANDBOX for TestFlight and test purchases, PRODUCTION
	// for the App Store.
	Environment string
	// LastEventID and LastEventAt order events: an older one never undoes a
	// newer one, and a repeated one changes nothing.
	LastEventID string
	LastEventAt time.Time
	UpdatedAt   time.Time
	// Since is when the household first bought Plus; StartedBy is the
	// member who did, when the app told RevenueCat (attribute
	// StartedByAttribute).
	Since     time.Time
	StartedBy string
}

// Active reports whether the household has Plus at now.
func (e Entitlement) Active(now time.Time) bool {
	if e.Ended {
		return false
	}
	return e.ExpiresAt.IsZero() || now.Before(e.ExpiresAt)
}

// Status is what the app is told about a household's Plus.
type Status struct {
	// Enabled is false while Plus is switched off (PLUS_ENABLED): the app
	// then shows no paywall and every feature is open.
	Enabled      bool
	Active       bool
	Trial        bool
	ExpiresAt    time.Time
	WillRenew    bool
	BillingIssue bool
	// FreeUntil is when a free month from a referral ends; zero if none.
	// Only months granted before decision 755 are dates; they count as Plus
	// until they end, and no new ones are written.
	FreeUntil time.Time
	// Comp is set while DinnerOS gives the household Plus (decision 682).
	Comp *Comp
}

// Store keeps entitlements, one per household.
type Store interface {
	Get(ctx context.Context, householdID string) (Entitlement, error)
	// Put stores e unless the stored one has a later LastEventAt; applied
	// reports whether it was stored.
	Put(ctx context.Context, e Entitlement) (applied bool, err error)
	Delete(ctx context.Context, householdID string) error
}

// Service answers Plus questions and applies RevenueCat events.
type Service struct {
	store     Store
	enabled   bool
	now       func() time.Time
	free      FreeTimeStore
	referrals ReferralStore
	billing   BillingStore
	comps     CompStore
	stats     StatsSource
	// Qualifying referrals (qualify.go, decision 698); set by WithQualify.
	rules             ReferralRules
	setup             SetupStore
	history           HistoryStore
	devices           DeviceTieStore
	locks             LockStore
	households        HouseholdReader
	identities        IdentityLister
	notifier          Notifier
	deviceCheck       DeviceChecker
	allowWithoutToken bool
	logger            *slog.Logger
	// testers are households Plus is on for while it's off for everyone
	// else (PLUS_TEST_HOUSEHOLDS), so a TestFlight purchase can be tried.
	testers map[string]bool
	// Offer code free months (offer_codes.go, decision 755); set by
	// WithOfferCodes.
	offerCodes OfferCodeStore
	alerts     Alerter
	alertTo    string
	appStoreID string
	// refill makes and imports code batches (offer_refill.go, decision
	// 772); set by WithRefill.
	refill *refiller
}

// Enabled reports whether Plus is switched on (PLUS_ENABLED).
func (s *Service) Enabled() bool { return s.enabled }

// EnabledFor reports whether Plus is on for the household: for everyone with
// PLUS_ENABLED, or for a test household.
func (s *Service) EnabledFor(householdID string) bool {
	return s.enabled || s.testers[householdID]
}

// WithTestHouseholds turns Plus on for these households only. It returns s.
func (s *Service) WithTestHouseholds(ids []string) *Service {
	s.testers = make(map[string]bool, len(ids))
	for _, id := range ids {
		s.testers[id] = true
	}
	return s
}

// NewService returns the service. enabled is PLUS_ENABLED.
func NewService(store Store, enabled bool) *Service {
	return &Service{store: store, enabled: enabled, now: time.Now, rules: DefaultReferralRules(), logger: slog.New(slog.DiscardHandler)}
}

// Status returns a household's Plus.
func (s *Service) Status(ctx context.Context, householdID string) (Status, error) {
	out := Status{Enabled: s.EnabledFor(householdID)}
	now := s.now()
	if s.free != nil {
		until, err := s.free.FreeUntil(ctx, householdID)
		if err != nil {
			return Status{}, err
		}
		if now.Before(until) {
			out.Active, out.FreeUntil = true, until
		}
	}
	if s.comps != nil {
		c, ok, err := s.comps.Get(ctx, householdID)
		if err != nil {
			return Status{}, err
		}
		if ok && c.Active(now) {
			out.Active, out.Comp = true, &c
		}
	}
	e, err := s.store.Get(ctx, householdID)
	if errors.Is(err, ErrNotFound) {
		return out, nil
	}
	if err != nil {
		return Status{}, err
	}
	if e.Active(now) {
		out.Active = true
		out.Trial, out.ExpiresAt, out.WillRenew, out.BillingIssue = e.Trial, e.ExpiresAt, e.WillRenew, e.BillingIssue
	}
	return out, nil
}

// HasPlus reports whether a feature behind Plus is open to the household:
// always while Plus is switched off.
func (s *Service) HasPlus(ctx context.Context, householdID string) (bool, error) {
	st, err := s.Status(ctx, householdID)
	if err != nil {
		return false, err
	}
	return !st.Enabled || st.Active, nil
}

// Event is the part of a RevenueCat webhook event this package reads
// (https://www.revenuecat.com/docs/integrations/webhooks/event-types-and-fields).
type Event struct {
	ID                string   `json:"id"`
	Type              string   `json:"type"`
	AppUserID         string   `json:"app_user_id"`
	OriginalAppUserID string   `json:"original_app_user_id"`
	Aliases           []string `json:"aliases"`
	ProductID         string   `json:"product_id"`
	PeriodType        string   `json:"period_type"`
	EntitlementIDs    []string `json:"entitlement_ids"`
	ExpirationAtMs    *int64   `json:"expiration_at_ms"`
	EventTimestampMs  int64    `json:"event_timestamp_ms"`
	Environment       string   `json:"environment"`
	// CancelReason is CUSTOMER_SUPPORT when Apple refunded the purchase.
	CancelReason string `json:"cancel_reason"`
	// OfferCode is set when the purchase came from redeeming an Apple offer
	// code (decision 755). Never logged.
	OfferCode     string   `json:"offer_code"`
	Price         *float64 `json:"price_in_purchased_currency"`
	Currency      string   `json:"currency"`
	PurchasedAtMs *int64   `json:"purchased_at_ms"`
	// SubscriberAttributes are what the app set on the customer.
	SubscriberAttributes map[string]struct {
		Value string `json:"value"`
	} `json:"subscriber_attributes"`
}

// StartedByAttribute is the RevenueCat subscriber attribute the app sets to
// the buying member's user ID before a purchase.
const StartedByAttribute = "dinneros_user_id"

// Outcome says what an event did, for the log.
type Outcome string

// Outcomes.
const (
	OutcomeApplied     Outcome = "applied"
	OutcomeStale       Outcome = "stale"
	OutcomeIgnored     Outcome = "ignored"
	OutcomeNoHousehold Outcome = "no_household"
)

// householdIDs are the IDs an event may name the household by: RevenueCat
// moves a purchase between aliases, so any of them can be the one we know.
func (ev Event) householdIDs() []string {
	var out []string
	for _, id := range append([]string{ev.AppUserID, ev.OriginalAppUserID}, ev.Aliases...) {
		id = strings.TrimSpace(id)
		if isHouseholdID(id) && !slices.Contains(out, id) {
			out = append(out, id)
		}
	}
	return out
}

// isHouseholdID reports whether id looks like one of ours: a 24-character
// hex ObjectID. RevenueCat's anonymous IDs ($RCAnonymousID:…) never are.
func isHouseholdID(id string) bool {
	if len(id) != 24 {
		return false
	}
	for _, r := range id {
		if !strings.ContainsRune("0123456789abcdef", r) {
			return false
		}
	}
	return true
}

// Apply applies one RevenueCat event. Events about other entitlements, test
// events, and events naming no household are ignored, not errors, so
// RevenueCat doesn't retry them.
func (s *Service) Apply(ctx context.Context, ev Event) (Outcome, error) {
	if ev.Type == "TEST" {
		return OutcomeIgnored, nil
	}
	if len(ev.EntitlementIDs) > 0 && !slices.Contains(ev.EntitlementIDs, EntitlementID) {
		return OutcomeIgnored, nil
	}
	ids := ev.householdIDs()
	if len(ids) == 0 {
		return OutcomeNoHousehold, nil
	}
	householdID := ids[0]
	at := time.UnixMilli(ev.EventTimestampMs).UTC()
	if err := s.recordBilling(ctx, householdID, ev); err != nil {
		return "", err
	}

	current, err := s.store.Get(ctx, householdID)
	if err != nil && !errors.Is(err, ErrNotFound) {
		return "", err
	}
	if err == nil && (current.LastEventID == ev.ID || at.Before(current.LastEventAt)) {
		return OutcomeStale, nil
	}
	next := current
	next.HouseholdID = householdID
	if ev.ProductID != "" {
		next.ProductID = ev.ProductID
	}
	if ev.ExpirationAtMs != nil {
		next.ExpiresAt = time.UnixMilli(*ev.ExpirationAtMs).UTC()
	}
	if ev.Environment != "" {
		next.Environment = ev.Environment
	}

	if ev.Type == "INITIAL_PURCHASE" || ev.Type == "NON_RENEWING_PURCHASE" {
		if next.Since.IsZero() {
			next.Since = at
		}
		if by := strings.TrimSpace(ev.SubscriberAttributes[StartedByAttribute].Value); by != "" {
			next.StartedBy = by
		}
	}
	switch ev.Type {
	case "INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION", "PRODUCT_CHANGE":
		next.Ended, next.WillRenew, next.BillingIssue = false, true, false
		next.Trial = ev.PeriodType == "TRIAL"
	case "NON_RENEWING_PURCHASE":
		next.Ended, next.WillRenew, next.BillingIssue, next.Trial = false, false, false, false
	case "CANCELLATION":
		// Renewal is off; Plus lasts until it expires.
		next.WillRenew = false
	case "BILLING_ISSUE":
		next.BillingIssue = true
	case "EXPIRATION":
		next.Ended, next.WillRenew, next.Trial = true, false, false
	case "SUBSCRIPTION_EXTENDED", "REFUND_REVERSED":
		next.Ended = false
	default:
		return OutcomeIgnored, nil
	}
	next.LastEventID, next.LastEventAt, next.UpdatedAt = ev.ID, at, s.now().UTC()
	applied, err := s.store.Put(ctx, next)
	if err != nil {
		return "", err
	}
	if !applied {
		return OutcomeStale, nil
	}
	// A purchase from an offer code is a free month redeemed: the oldest
	// one the household revealed (decision 755).
	if strings.TrimSpace(ev.OfferCode) != "" {
		switch ev.Type {
		case "INITIAL_PURCHASE", "RENEWAL", "PRODUCT_CHANGE", "UNCANCELLATION":
			// The event is stored, so a retry would be stale: log, don't fail.
			if err := s.markOfferRedeemed(ctx, householdID, at); err != nil {
				s.logger.ErrorContext(ctx, "mark free month redeemed", "householdId", householdID, "error", err)
			}
		}
	}
	return OutcomeApplied, nil
}
