// Package shopping hands a household's week grocery list to a shopping
// provider (docs/shopping-providers.md). It owns the household's store
// settings, the product saved for each ingredient per provider, and stored
// handoffs: the cart links built from a week's list and what members confirm
// they ordered, which are recorded as pantry purchases with source provider.
//
// Provider specifics (link formats, product IDs, package math) live in
// internal/providers. Nothing here fetches provider pages or calls provider
// APIs: saved products are checked on the member's phone, which reports what
// it found with the hand-off (productcheck.go).
package shopping

import (
	"errors"
	"fmt"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
)

// Errors returned by stores and the service.
var (
	ErrNotFound  = errors.New("shopping: not found")
	ErrDuplicate = errors.New("shopping: duplicate")
	// ErrForbidden means the actor's role lacks the permission.
	ErrForbidden = errors.New("shopping: forbidden")
	// ErrConflict means another request is confirming the same handoff line,
	// or changed the handoff while it was being sent again.
	ErrConflict = errors.New("shopping: concurrent change")
	// ErrUnknownProvider is a provider key DinnerOS doesn't know.
	ErrUnknownProvider = errors.New("shopping: unknown provider")
	// ErrProviderUnavailable is a known provider that isn't enabled.
	ErrProviderUnavailable = errors.New("shopping: provider unavailable")

	errHouseholdRequired = errors.New("shopping: household id is required")
)

// ValidationError describes invalid input. Its message is safe to return to
// API clients.
type ValidationError struct{ Message string }

func (e *ValidationError) Error() string { return e.Message }

func invalid(format string, args ...any) error {
	return &ValidationError{Message: fmt.Sprintf(format, args...)}
}

// Limits.
const (
	// MaxPreferencesPerProvider bounds a household's saved products for one
	// provider, so lists stay unpaginated.
	MaxPreferencesPerProvider = 1000
	MaxDisplayNameLength      = 100
	maxIngredientKeyLength    = 128
	maxQuantityLength         = 32
	// MaxSelectionKeys bounds each key list in a match or handoff request.
	MaxSelectionKeys = 300
	// MaxHandoffList is the most handoffs one list request returns.
	MaxHandoffList     = 50
	defaultHandoffList = 20
	// claimTimeout is how long a line being confirmed is reserved for the
	// request confirming it. A later request may take over a stale claim; the
	// pantry's unique handoff line keeps the purchase single.
	claimTimeout = time.Minute
)

// Settings are a household's shopping settings.
type Settings struct {
	HouseholdID string
	// Provider is the household's default store, or "" when unset. It and
	// StoreID, StoreName, and Banner repeat the default's entry in Stores,
	// which older apps read as the household's only store.
	Provider providers.Key
	// StoreID is the provider's store number, or "".
	StoreID string
	// StoreName is the store's name as the provider's store finder gave it
	// ("Fry's Food Store, 1 Main St"), or "".
	StoreName string
	// Banner is the store's brand in a Bannered provider ("ralphs"), set
	// from the store; "" uses the provider's default (decision 652).
	Banner string
	// Stores are every store the household set up, one per provider, in
	// the order they were added (decision 653).
	Stores []StoreChoice
	// Trips are the weeks shopped at a store other than the default.
	Trips []TripStore
	// UpdatedBy and UpdatedAt are empty until someone sets them.
	UpdatedBy string
	UpdatedAt time.Time
}

// StoreChoice is one store a household set up: a provider and, optionally,
// which of its stores.
type StoreChoice struct {
	Provider  providers.Key
	StoreID   string
	StoreName string
	Banner    string
}

// TripStore is the store one week's trip shops at, when not the default.
type TripStore struct {
	Week     string
	Provider providers.Key
}

// MaxTrips is how many weeks' store choices a household keeps; the oldest
// go first.
const MaxTrips = 12

// Store returns the household's entry for provider. Settings with no
// Stores have their default as the only store.
func (s Settings) Store(provider providers.Key) (StoreChoice, bool) {
	if len(s.Stores) == 0 && s.Provider != "" && s.Provider == provider {
		return StoreChoice{Provider: s.Provider, StoreID: s.StoreID, StoreName: s.StoreName, Banner: s.Banner}, true
	}
	for _, c := range s.Stores {
		if c.Provider == provider {
			return c, true
		}
	}
	return StoreChoice{}, false
}

// TripProvider is the store week shops at: the week's choice while that
// store is still set up, else the default ("" when there is none).
func (s Settings) TripProvider(week string) providers.Key {
	for _, t := range s.Trips {
		if t.Week == week {
			if _, ok := s.Store(t.Provider); ok {
				return t.Provider
			}
		}
	}
	return s.Provider
}

// withDefault returns s with provider as its default store, repeated in the
// default fields; "" clears them.
func (s Settings) withDefault(provider providers.Key) Settings {
	c, _ := s.Store(provider)
	s.Provider, s.StoreID, s.StoreName, s.Banner = c.Provider, c.StoreID, c.StoreName, c.Banner
	return s
}

// PackageSize is how much one package of a product holds, exactly.
type PackageSize struct {
	// Quantity is exact: "n" or "n/d".
	Quantity string
	// Unit is a DinnerOS unit code: a measure (oz, fl oz) or a discrete unit
	// (count, can).
	Unit string
}

// Preference is the product a household buys for an ingredient from one
// provider.
type Preference struct {
	ID          string
	HouseholdID string
	Provider    providers.Key
	// IngredientKey is a grocery line key: a catalog ingredient ID or
	// "name:" + a normalized name. Unique per household and provider.
	IngredientKey string
	// IngredientName is for display.
	IngredientName string
	// RecipeName is the recipe a product was chosen for, on a key made with
	// RecipeProductKey ("Just for Tacos"); "" on the household's usual.
	RecipeName string
	// ProductID is the provider's product (a Walmart item ID).
	ProductID string
	// DisplayName is what a member called the product.
	DisplayName string
	// PackageSize is nil when the member didn't give one.
	PackageSize *PackageSize
	// Coverage overrides how a package maps to a week's need. Empty follows
	// the ingredient's grocery category (coverage.go).
	Coverage providers.Coverage
	// PriceCents is what one package costs, in US cents, or nil when nobody
	// entered a price; PriceUpdatedAt is when it was set.
	PriceCents     *int64
	PriceUpdatedAt time.Time
	// PriceSource says who set PriceCents: the member, or a product check.
	PriceSource PriceSource
	// Check is the product's latest check reported by a phone, or nil. Use
	// CurrentCheck, which ignores a check of a previous product.
	Check *ProductCheckState
	// ChangeRequest is set when a member flagged this product to replace,
	// usually while cooking with it. Use WantsChange, which ignores a flag
	// on a product that has since been replaced.
	ChangeRequest *ChangeRequest
	CreatedBy     string
	CreatedAt     time.Time
	UpdatedBy     string
	UpdatedAt     time.Time

	// setPrice tells UpsertPreference to write PriceCents (nil clears it);
	// otherwise the stored price is kept.
	setPrice bool
}

// ChangeRequest is a member's "pick a different product next time".
type ChangeRequest struct {
	// ProductID is the product that was flagged; choosing another one
	// answers the flag without anyone clearing it.
	ProductID string
	// Note is what the member wants instead, in their words ("Get lo mein
	// noodles"); "" when they didn't say.
	Note string
	By   string
	At   time.Time
}

// MaxChangeNoteLength bounds a change request's note.
const MaxChangeNoteLength = 200

// ChangeNote is the member's note on a flag for the saved product itself.
func (p Preference) ChangeNote() string {
	if !p.WantsChange() {
		return ""
	}
	return p.ChangeRequest.Note
}

// WantsChange reports whether a member flagged the saved product itself.
func (p Preference) WantsChange() bool {
	return p.ChangeRequest != nil && p.ChangeRequest.ProductID == p.ProductID
}

// PreferenceInput saves a product for an ingredient. Exactly one of
// ProductURL and ProductID is required.
type PreferenceInput struct {
	ProductURL string
	ProductID  string
	// DisplayName is optional when the link's slug names the product; it is
	// required when it doesn't (a bare item ID, or a link with no slug).
	DisplayName string
	// PackageSize is optional: the link's slug supplies one when it carries
	// an unambiguous size.
	PackageSize    *PackageSize
	IngredientName string
	// RecipeName names the recipe on a per-recipe key (RecipeProductKey);
	// empty keeps the stored name.
	RecipeName string
	// EveryRecipe makes the product the one every recipe uses: the
	// ingredient's per-recipe products are removed. Only for a plain key.
	EveryRecipe bool
	// Coverage is the member's override, or empty to follow the category.
	Coverage providers.Coverage
	// SetPrice changes the package price to PriceCents (nil clears it).
	// Without it the saved price is kept.
	SetPrice   bool
	PriceCents *int64
}

// PantryTracking says what confirming a handoff line did in the pantry.
type PantryTracking string

// Pantry tracking values (leftovers.go).
const (
	// PantryTracked: the line became a pantry purchase whose leftovers count
	// down as meals are cooked.
	PantryTracked PantryTracking = "tracked"
	// PantryNotTracked: a fresh item bought for this week's meals and assumed
	// used up by them, so no pantry purchase was recorded.
	PantryNotTracked PantryTracking = "not_tracked"
)

// ExclusionReason says why a grocery line isn't in a handoff.
type ExclusionReason string

// Exclusion reasons.
const (
	// ExcludedInPantry: the pantry has it (status inPantry), and the member
	// didn't select it.
	ExcludedInPantry ExclusionReason = "in_pantry"
	// ExcludedPantryHint: recipes flag it as a staple the household probably
	// has, and the member didn't select it.
	ExcludedPantryHint ExclusionReason = "pantry_hint"
	// ExcludedInFreezer: a frozen pantry item covers it (grocery status
	// fromFreezer), so the week grabs it instead of buying it again.
	ExcludedInFreezer ExclusionReason = "in_freezer"
	// ExcludedHouseMade: a house-made specialty batch in the pantry; it
	// isn't bought.
	ExcludedHouseMade ExclusionReason = "house_made"
	// ExcludedCheckedOff: the app says the member already checked it off.
	ExcludedCheckedOff ExclusionReason = "checked_off"
	// ExcludedByMember: the member left it out.
	ExcludedByMember ExclusionReason = "excluded"
	// ExcludedNotSelected: the request selected lines and not this one.
	ExcludedNotSelected ExclusionReason = "not_selected"
	// ExcludedNoProduct: no product is saved for the ingredient.
	ExcludedNoProduct ExclusionReason = "no_product"
	// ExcludedNotOnList: a selected key isn't on the week's list (anymore).
	ExcludedNotOnList ExclusionReason = "not_on_list"
	// ExcludedOrdered: a confirmed handoff line already bought it fresh for
	// this week, and it isn't tracked in the pantry (leftovers.go), and the
	// member didn't select it.
	ExcludedOrdered ExclusionReason = "ordered"
	// ExcludedSkipped: the household left the ingredient out (a grocery
	// skip): for this week, always, or out of the meals the line names
	// (LineSource.SkipScope). It is reported so the Shop tab can show it
	// struck through under its meal, and it is never sent.
	ExcludedSkipped ExclusionReason = "skipped"
	// ExcludedProductGone: the phone's check (or the saved product's last
	// one) found the product gone from the provider. It is never sent; no
	// hand-off is made until the member re-chooses it or leaves it out.
	ExcludedProductGone ExclusionReason = "product_gone"
	// ExcludedProductUnverified: the phone couldn't check the product and the
	// member hasn't chosen Send Anyway or Leave Out. No hand-off until then.
	ExcludedProductUnverified ExclusionReason = "product_unverified"
	// ExcludedLeftOutGone and ExcludedLeftOutUnverified: the member knowingly
	// left out a line whose product is gone or couldn't be checked.
	ExcludedLeftOutGone       ExclusionReason = "left_out_gone"
	ExcludedLeftOutUnverified ExclusionReason = "left_out_unverified"
)

// NeedsDecision reports whether a line excluded for r blocks a hand-off
// until the member decides about it.
func (r ExclusionReason) NeedsDecision() bool {
	return r == ExcludedProductGone || r == ExcludedProductUnverified
}

// ForProductCheck reports whether the line is excluded because of its
// product's check.
func (r ExclusionReason) ForProductCheck() bool {
	return r.NeedsDecision() || r == ExcludedLeftOutGone || r == ExcludedLeftOutUnverified
}

// LineStatus is a handoff line's confirmation state.
type LineStatus string

// Line statuses.
const (
	LinePending   LineStatus = "pending"
	LineConfirmed LineStatus = "confirmed"
	// LineSkipped: a member said it wasn't ordered. It can still be
	// confirmed later.
	LineSkipped LineStatus = "skipped"
)

// HandoffStatus summarizes a handoff's lines.
type HandoffStatus string

// Handoff statuses.
const (
	// HandoffOpen: some line is still pending.
	HandoffOpen HandoffStatus = "open"
	// HandoffDone: every line is confirmed or skipped.
	HandoffDone HandoffStatus = "done"
)

// Amount is an exact grocery amount.
type Amount struct {
	Quantity string
	Unit     string
}

// LineSource is the grocery line a handoff line or exclusion came from.
type LineSource struct {
	IngredientKey string
	Name          string
	Category      string
	Amounts       []Amount
	Unquantified  bool
	// GroceryStatus is empty for ExcludedNotOnList.
	GroceryStatus grocery.Status
	// Recipes are the planned recipes the grocery item is for, from the
	// grocery engine's sources; empty for an item only an extra added, and
	// on handoffs stored before recipes were recorded.
	Recipes []RecipeRef
	// Shares split the line by meal (grocery.Item.Shares): each meal's own
	// amount, and whether it is for a component of that meal. The line is
	// still one purchase. Not stored.
	Shares []grocery.Share
	// AlsoCalled are the other names the household said are this item
	// (grocery.Item.AlsoCalled). Not stored.
	AlsoCalled []grocery.AlsoCalled
	// SkipScope is set on an ExcludedSkipped line. Not stored.
	SkipScope grocery.SkipScope
	// SkipHave is set with a week skip the household made because it
	// already has the ingredient (grocery.Item.SkipHave). Not stored.
	SkipHave bool
	// OnHand and Needed are set when the pantry has some but not enough
	// (grocery.Item.OnHand): Amounts are then the rest to buy, which sizes
	// the packages, while the line says "you have 12 oz of the 20 oz needed".
	OnHand *Amount
	Needed *Amount
	// Unsure is grocery.Item.Unsure: at home in an amount the pantry can't
	// measure, so bought.
	Unsure bool
	// ExpiredNote says why a line the pantry had is bought after all: its
	// item expired or is past its best-by date (planning.ExpiredText, from
	// grocery.Item.Expired). Empty otherwise.
	ExpiredNote string
	// Added is true for an item a member added by hand and no meal needs:
	// its amount is a count of packages (usuals.go).
	Added bool
	// ProductRecipes are the planned meals this line's product can be
	// changed for alone ("Just for Tacos"), in plan order: on a meal's own
	// line that meal, and on the usual line every recipe with its own share
	// of the item that has no line of its own (recipeproducts.go). Not
	// stored.
	ProductRecipes []RecipeRef
	// OthersHaveOwn is set on the usual line when another meal has a line
	// of its own for the ingredient, so it says it's the usual product
	// (Hark's build 123 review). Not stored.
	OthersHaveOwn bool
}

// RecipeRef names a recipe a line is for.
type RecipeRef struct {
	ID   string
	Name string
}

// IngredientID returns the catalog ingredient ID the key names, or "".
func (l LineSource) IngredientID() string { return catalogID(l.IngredientKey) }

// ForRecipe is the meal a line's product was chosen for, when the line is
// that meal's part of an ingredient bought as a different product than the
// household's usual (recipeproducts.go); nil otherwise.
func (l LineSource) ForRecipe() *RecipeRef {
	_, recipeID := splitRecipeKey(l.IngredientKey)
	if recipeID == "" {
		return nil
	}
	ref := RecipeRef{ID: recipeID}
	for _, r := range l.Recipes {
		if r.ID == recipeID {
			ref.Name = r.Name
		}
	}
	return &ref
}

// HandoffLine is a grocery line with its product and package count.
type HandoffLine struct {
	ID string
	LineSource
	ProductID   string
	ProductName string
	// ChangeRequested is true on a match when a member flagged the saved
	// product to replace. Not stored.
	ChangeRequested bool
	// ChangeNote is the member's note on that flag. Not stored.
	ChangeNote  string
	PackageSize *PackageSize
	// Coverage is the rule the count was computed under, already resolved
	// from the saved product and the line's category, so a stored handoff
	// recomputes the same count later.
	Coverage providers.Coverage
	// ComputedPackages is providers.CountPackagesFor; Packages is what the
	// link asks for (the member's override when given).
	ComputedPackages int
	Packages         int
	// Reason is set when the computed count needs checking.
	Reason providers.Reason
	// CoversWeek is true when the count rests on the weekly coverage rule
	// rather than on measured package math.
	CoversWeek bool

	Status LineStatus
	// ConfirmedPackages, PurchaseID, ConfirmedBy, and ConfirmedAt are set
	// once confirmed.
	ConfirmedPackages int
	PurchaseID        string
	ConfirmedBy       string
	ConfirmedAt       time.Time
	// SkippedBy and SkippedAt are set when a member said it wasn't ordered.
	SkippedBy string
	SkippedAt time.Time
	// PriceCents is what the line cost in all (every package), or nil.
	PriceCents *int64
	// Pantry is set once confirmed: whether it became a pantry purchase.
	Pantry PantryTracking

	// Cart is set on a match line when the week has a current handoff: what
	// that handoff already put in the provider's cart for this product. It is
	// derived on read and never stored.
	Cart *LineCart
	// Check is the product check the line was sent with, or nil when the
	// app reported none.
	Check *LineCheck
}

// LineCart compares a match line with what the week's current handoff
// already sent to the provider's cart for the same ingredient and product.
type LineCart struct {
	// SentPackages is what the handoff's links already added.
	SentPackages int
	// AddPackages is what the next send adds: Packages less SentPackages, or
	// 0 when the cart already holds enough.
	AddPackages int
	// RemovePackages is SentPackages less Packages when the count went down.
	// A cart link can only add, so the member removes these in the provider's
	// app.
	RemovePackages int
}

// SentReason says why a product in the cart isn't one of a match's lines.
type SentReason string

// Sent reasons.
const (
	// SentNotOnList: the ingredient is no longer on the week's list.
	SentNotOnList SentReason = "not_on_list"
	// SentProductChanged: the household saved another product for the
	// ingredient since this one was sent.
	SentProductChanged SentReason = "product_changed"
	// SentNotIncluded: the line is on the list but left out of this match
	// (checked off, in the pantry, not selected, and so on).
	SentNotIncluded SentReason = "not_included"
)

// SentLine is a product the week's current handoff put in the cart that
// isn't one of the match's lines.
type SentLine struct {
	LineSource
	ProductID    string
	ProductName  string
	PackageSize  *PackageSize
	SentPackages int
	// RemovePackages is SentPackages when the product is no longer wanted
	// (not on the list, or replaced by another product), else 0.
	RemovePackages int
	Reason         SentReason
}

// CartState is what the week's current handoff already put in the cart, set
// on a match when there is one.
type CartState struct {
	HandoffID string
	// SentAt is when the handoff last changed.
	SentAt time.Time
	// Other lists sent products that aren't among the match's lines.
	Other []SentLine
}

// Excluded is a grocery line left out of a handoff.
type Excluded struct {
	LineSource
	Reason ExclusionReason
	// ProductID, ProductName, and Check are set on a line excluded because
	// of its product's check (ExclusionReason.ForProductCheck).
	ProductID   string
	ProductName string
	Check       *LineCheck
}

// CartLink is one handoff URL.
type CartLink struct {
	URL string
	// LineIDs are the handoff lines whose products the link adds.
	LineIDs []string
	// ItemCount is the number of distinct products in the link.
	ItemCount int
	// Items are the products and packages the link adds. A cart-writing
	// provider sends them itself; they aren't stored.
	Items []providers.CartItem
}

// Proposal is a week's grocery list matched to a provider's products.
type Proposal struct {
	HouseholdID      string
	Week             string
	Provider         providers.Key
	StoreID          string
	Lines            []HandoffLine
	Excluded         []Excluded
	Links            []CartLink
	AffiliateTracked bool
	// Cart is set on a match when the week has a current handoff (see
	// Service.Match). It is never stored.
	Cart *CartState
	// Meals are the week's planned recipes in plan order, which every line's
	// Shares name, so the Shop tab can list lines meal by meal. Not stored.
	Meals []planning.GroceryMeal
}

// NeedsDecision returns the excluded lines that block a hand-off: their
// product is gone or couldn't be checked, and the member hasn't decided.
func (p Proposal) NeedsDecision() []Excluded {
	var out []Excluded
	for _, e := range p.Excluded {
		if e.Reason.NeedsDecision() {
			out = append(out, e)
		}
	}
	return out
}

// CloseReason says why a handoff stopped collecting sends.
type CloseReason string

// Close reasons.
const (
	// ClosedOrdered: a member marked the week ordered.
	ClosedOrdered CloseReason = "ordered"
	// ClosedStartedOver: a member chose to send everything again.
	ClosedStartedOver CloseReason = "started_over"
	// ClosedConfirmed: every line was confirmed or skipped, so the order was
	// placed.
	ClosedConfirmed CloseReason = "confirmed"
	// ClosedCartFailed: the provider refused to add the first send to the
	// cart, so nothing was sent (cart-writing providers).
	ClosedCartFailed CloseReason = "cart_failed"
)

// Handoff is what a week's list sent to a provider's cart, with what was
// confirmed.
//
// A household has at most one current handoff per week and provider
// (Active). Opening the provider again adds to it: new lines, and for a line
// whose package count went up, only the extra packages. Each line's Packages
// is what its links have put in the cart so far, and Links are the latest
// send's. Marking the week ordered, starting over, or answering every line
// closes it, and the next send starts a new handoff.
type Handoff struct {
	ID string
	Proposal
	// Active is true while the handoff is the week's current one.
	Active bool
	// ClosedAt and ClosedReason are set once it isn't.
	ClosedAt     time.Time
	ClosedReason CloseReason
	// Revision increases with every change to the lines, so two concurrent
	// sends can't both add the same packages.
	Revision  int64
	CreatedBy string
	CreatedAt time.Time
	UpdatedAt time.Time
}

// Status reports whether any line is still pending.
func (h Handoff) Status() HandoffStatus {
	for _, l := range h.Lines {
		if l.Status == LinePending {
			return HandoffOpen
		}
	}
	return HandoffDone
}

// Line returns the line with id.
func (h Handoff) Line(id string) (HandoffLine, bool) {
	for _, l := range h.Lines {
		if l.ID == id {
			return l, true
		}
	}
	return HandoffLine{}, false
}

// LineSelection selects a grocery line for a handoff, optionally with a
// package count.
type LineSelection struct {
	IngredientKey string
	// Packages overrides the computed count when positive.
	Packages int
}

// MatchInput shapes a proposal. With Lines nil, every toBuy line is a
// candidate; with Lines set, exactly those lines are, whatever their
// status.
type MatchInput struct {
	Lines          []LineSelection
	CheckedOffKeys []string
	ExcludeKeys    []string
	// Checks are the app's checks of saved products on the provider's site,
	// with the member's decisions (productcheck.go).
	Checks []ProductCheckReport

	// checks is Checks validated, by ingredient key.
	checks map[string]ProductCheckReport
	// ordered holds the keys this week's confirmed handoffs bought fresh and
	// didn't track (ExcludedOrdered). The service fills it.
	ordered map[string]bool
}

// HandoffFilter filters a handoff list. Empty fields don't filter.
type HandoffFilter struct {
	Week   string
	Status HandoffStatus
	Limit  int
}

// ConfirmLine is one handoff line a member says was ordered.
type ConfirmLine struct {
	LineID string
	// Packages is what was ordered; 0 means the line's Packages.
	Packages int
	// PriceCents, when set, is what the line cost in all.
	PriceCents *int64
}

// ConfirmInput says what was ordered from a handoff: All lines that aren't
// skipped, at their package counts, or the listed Lines (skipped lines
// included). Lines already confirmed return their first purchase. SkipRest
// marks the other pending lines as not ordered.
type ConfirmInput struct {
	All      bool
	Lines    []ConfirmLine
	SkipRest bool
}
