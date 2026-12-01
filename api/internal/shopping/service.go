package shopping

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// GrocerySource builds a week's grocery list with the pantry and specialty
// choices applied. *planning.Service implements it.
type GrocerySource interface {
	GroceryList(ctx context.Context, householdID, week string) (planning.GroceryList, error)
}

// Catalog resolves catalog ingredients. *recipes.Service implements it.
type Catalog interface {
	IngredientsByID(ctx context.Context, ids []string) ([]recipes.Ingredient, error)
	// IngredientsByKey finds them by normalized name (Add Item).
	IngredientsByKey(ctx context.Context, keys []string) ([]recipes.Ingredient, error)
}

// Pantry records confirmed orders and reads what weekly cost needs from them.
// *pantry.Service implements it.
type Pantry interface {
	RecordProviderPurchase(ctx context.Context, actor households.Membership, in pantry.ProviderPurchaseInput) (pantry.PurchaseResult, error)
	FindProviderPurchase(ctx context.Context, householdID, handoffID, lineID string) (pantry.PurchaseResult, bool, error)
	SetPurchasePrice(ctx context.Context, actor households.Membership, purchaseID string, priceCents *int64) (pantry.Purchase, error)
	PurchasesByIDs(ctx context.Context, householdID string, ids []string) ([]pantry.Purchase, error)
	CookUsageForEntries(ctx context.Context, householdID string, entryIDs []string) ([]pantry.CookUsage, error)
	PurchaseStock(ctx context.Context, p pantry.Purchase) (pantry.StockValue, error)
}

// Planner reads a week's plan, for the meals a week's cost is divided by.
// *planning.Service implements it.
type Planner interface {
	Get(ctx context.Context, householdID, week string) (planning.Plan, error)
}

// ServiceOptions configures a Service.
type ServiceOptions struct {
	Store     Store
	Providers *providers.Registry
	Grocery   GrocerySource
	// Catalog, when set, checks catalog IDs and names saved products.
	Catalog Catalog
	// Recipes, when set, turns on Add to List: a recipe's ingredients put on
	// a week's list without planning it (listed_recipes.go).
	Recipes RecipeReader
	Pantry  Pantry
	// Frozen, when set, reads the household's freezer, so a bulk pack whose
	// remainder is already sealed says so (bulkpack.go).
	Frozen FrozenStockReader
	// Leftovers, when set, ranks second meals for a bulk pack's surplus.
	// Without it a bulk pack comes back with no suggestions.
	Leftovers LeftoverPlanner
	// Freezer, when set, seals a prep card's surplus (prep.go). Without it a
	// card is still shown and answerable and simply records nothing.
	Freezer Freezer
	// Plans, when set, counts a week's meals for its cost per meal.
	Plans Planner
	// Households, when set, reads the household's order day and time zone for
	// the weekly order reminder. Without it the reminder is simply off.
	Households HouseholdSource
	// Notifier, when set, receives the weekly order reminder and is told when
	// a week is marked ordered.
	Notifier Notifier
	// Events, when set, records shopping.handoff_created and
	// shopping.order_confirmed (best effort).
	Events events.Recorder
	// Members and TokenSecret turn on providers a member signs in to
	// (accounts.go): Members checks who finished a sign-in, and TokenSecret
	// (the server's signing key) derives the keys that encrypt the tokens.
	Members     MembershipSource
	TokenSecret []byte
	Logger      *slog.Logger
}

// MembershipSource reads a member's role. *households.Service implements it.
type MembershipSource interface {
	GetMembership(ctx context.Context, householdID, userID string) (households.Membership, error)
}

// Service implements shopping handoffs. Reads take a household ID (routes
// authorize household.view); writes take the actor: settings, saved
// products, and handoffs check shopping.edit, and confirming an order checks
// pantry.edit, because it writes pantry purchases.
type Service struct {
	store      Store
	providers  *providers.Registry
	grocery    GrocerySource
	catalog    Catalog
	recipes    RecipeReader
	pantry     Pantry
	frozen     FrozenStockReader
	freezer    Freezer
	leftovers  LeftoverPlanner
	plans      Planner
	households HouseholdSource
	notifier   Notifier
	events     events.Recorder
	members    MembershipSource
	tokens     *tokenBox
	// suggestions caches pre-picked products (suggestions.go).
	suggestions suggestionCache
	logger      *slog.Logger
	now         func() time.Time
}

// NewService returns a Service.
func NewService(o ServiceOptions) *Service {
	logger := o.Logger
	if logger == nil {
		logger = slog.New(slog.DiscardHandler)
	}
	svc := &Service{
		store: o.Store, providers: o.Providers, grocery: o.Grocery, catalog: o.Catalog, recipes: o.Recipes, pantry: o.Pantry,
		frozen: o.Frozen, freezer: o.Freezer, leftovers: o.Leftovers, plans: o.Plans,
		households: o.Households, notifier: o.Notifier, events: o.Events, members: o.Members, logger: logger, now: time.Now,
	}
	if o.Members != nil {
		box, err := newTokenBox(o.TokenSecret)
		if err != nil {
			logger.Error("provider sign-ins are off: token keys", "error", err)
		}
		svc.tokens = box
	}
	return svc
}

func (s *Service) timestamp() time.Time { return s.now().UTC().Truncate(time.Millisecond) }

func authorize(actor households.Membership, perm households.Permission) error {
	if actor.HouseholdID == "" || actor.UserID == "" {
		return errHouseholdRequired
	}
	if !actor.Role.Can(perm) {
		return ErrForbidden
	}
	return nil
}

// Providers returns the enabled providers.
func (s *Service) Providers() []providers.GroceryProvider { return s.providers.Enabled() }

// Provider returns the enabled provider named key: ErrUnknownProvider for a
// key DinnerOS doesn't plan to support, ErrProviderUnavailable for one that
// isn't enabled.
func (s *Service) Provider(key string) (providers.GroceryProvider, error) {
	k := providers.Key(key)
	if p, ok := s.providers.Get(k); ok {
		return p, nil
	}
	if k.Known() {
		return nil, ErrProviderUnavailable
	}
	return nil, ErrUnknownProvider
}

// ProviderFor returns the enabled provider named key as the household sees
// it: for a Bannered provider (Kroger), the banner of the store the household
// picked, so its name, product pages, and cart are that store's.
func (s *Service) ProviderFor(ctx context.Context, householdID, key string) (providers.GroceryProvider, error) {
	p, err := s.Provider(key)
	if err != nil {
		return nil, err
	}
	b, ok := p.(providers.Bannered)
	if !ok || householdID == "" {
		return p, nil
	}
	settings, err := s.store.GetSettings(ctx, householdID)
	if errors.Is(err, ErrNotFound) {
		return p, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get shopping settings: %w", err)
	}
	store, ok := settings.Store(p.Key())
	if !ok || store.Banner == "" {
		return p, nil
	}
	return b.ForBanner(store.Banner), nil
}

// --- Settings -----------------------------------------------------------------

// Settings returns the household's settings; unset settings have no
// provider.
func (s *Service) Settings(ctx context.Context, householdID string) (Settings, error) {
	if householdID == "" {
		return Settings{}, errHouseholdRequired
	}
	settings, err := s.store.GetSettings(ctx, householdID)
	if errors.Is(err, ErrNotFound) {
		return Settings{HouseholdID: householdID}, nil
	}
	if err != nil {
		return Settings{}, fmt.Errorf("get shopping settings: %w", err)
	}
	return settings, nil
}

// UpdateSettings sets the household's provider and optional store.
func (s *Service) UpdateSettings(ctx context.Context, actor households.Membership, provider, storeID string) (Settings, error) {
	return s.UpdateStore(ctx, actor, provider, storeID, "", true)
}

// UpdateStore sets up one of the household's stores: a provider, its
// optional store, and the store's display name. Other stores, and every
// store's saved products, stay. makeDefault also makes it the default, as
// picking a store did when a household had only one.
func (s *Service) UpdateStore(ctx context.Context, actor households.Membership, provider, storeID, storeName string, makeDefault bool) (Settings, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Settings{}, err
	}
	if strings.TrimSpace(provider) == "" {
		return Settings{}, invalid("provider is required")
	}
	p, err := s.Provider(provider)
	if err != nil {
		return Settings{}, err
	}
	choice := StoreChoice{Provider: p.Key()}
	if strings.TrimSpace(storeID) != "" {
		if choice.StoreID, err = p.NormalizeStoreID(storeID); err != nil {
			return Settings{}, err
		}
		choice.StoreName = strings.Join(strings.Fields(storeName), " ")
		if len(choice.StoreName) > MaxStoreNameLength {
			return Settings{}, invalid("Store names can be up to %d characters.", MaxStoreNameLength)
		}
		// The household shops at the picked store's banner: asked of the
		// provider, never taken from the app.
		if lookup, ok := p.(providers.StoreBannerLookup); ok {
			if choice.Banner, err = lookup.StoreBanner(ctx, choice.StoreID); err != nil {
				return Settings{}, storeBannerError(err)
			}
		}
	}
	return s.changeSettings(ctx, actor, func(next *Settings) error {
		replaced := false
		for i, c := range next.Stores {
			if c.Provider == choice.Provider {
				next.Stores[i], replaced = choice, true
			}
		}
		if !replaced {
			next.Stores = append(next.Stores, choice)
		}
		if makeDefault || next.Provider == "" || next.Provider == choice.Provider {
			*next = next.withDefault(choice.Provider)
		}
		return nil
	})
}

// SetDefaultStore makes one of the household's stores the one weeks shop at
// unless a week picks another.
func (s *Service) SetDefaultStore(ctx context.Context, actor households.Membership, provider string) (Settings, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Settings{}, err
	}
	return s.changeSettings(ctx, actor, func(next *Settings) error {
		if _, ok := next.Store(providers.Key(provider)); !ok {
			return errStoreNotSetUp
		}
		*next = next.withDefault(providers.Key(provider))
		return nil
	})
}

// RemoveStore takes a store off the household's list. Its saved products and
// sign-in stay, so setting it up again brings them back. Removing the
// default makes the first remaining store the default.
func (s *Service) RemoveStore(ctx context.Context, actor households.Membership, provider string) (Settings, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Settings{}, err
	}
	key := providers.Key(provider)
	return s.changeSettings(ctx, actor, func(next *Settings) error {
		if _, ok := next.Store(key); !ok {
			return errStoreNotSetUp
		}
		stores := make([]StoreChoice, 0, len(next.Stores))
		for _, c := range next.Stores {
			if c.Provider != key {
				stores = append(stores, c)
			}
		}
		next.Stores = stores
		trips := make([]TripStore, 0, len(next.Trips))
		for _, t := range next.Trips {
			if t.Provider != key {
				trips = append(trips, t)
			}
		}
		next.Trips = trips
		if next.Provider == key {
			first := providers.Key("")
			if len(stores) > 0 {
				first = stores[0].Provider
			}
			*next = next.withDefault(first)
		}
		return nil
	})
}

// SetTripStore picks the store one week's trip shops at; "" or the default
// goes back to the default. Weeks keep their own handoffs per store, so
// switching back and forth loses nothing.
func (s *Service) SetTripStore(ctx context.Context, actor households.Membership, week, provider string) (Settings, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Settings{}, err
	}
	w, err := planning.ParseWeek(week)
	if err != nil {
		return Settings{}, invalid("week must be an ISO week like 2026-W05")
	}
	key := providers.Key(provider)
	return s.changeSettings(ctx, actor, func(next *Settings) error {
		if key != "" {
			if _, ok := next.Store(key); !ok {
				return errStoreNotSetUp
			}
		}
		trips := make([]TripStore, 0, len(next.Trips)+1)
		for _, t := range next.Trips {
			if t.Week != w.String() {
				trips = append(trips, t)
			}
		}
		if key != "" && key != next.Provider {
			trips = append(trips, TripStore{Week: w.String(), Provider: key})
		}
		slices.SortFunc(trips, func(a, b TripStore) int { return strings.Compare(a.Week, b.Week) })
		if len(trips) > MaxTrips {
			trips = trips[len(trips)-MaxTrips:]
		}
		next.Trips = trips
		return nil
	})
}

// errStoreNotSetUp is a store the household hasn't set up.
var errStoreNotSetUp = invalid("Set up that store first.")

// changeSettings applies change to the household's settings and saves them.
func (s *Service) changeSettings(ctx context.Context, actor households.Membership, change func(*Settings) error) (Settings, error) {
	next, err := s.Settings(ctx, actor.HouseholdID)
	if err != nil {
		return Settings{}, err
	}
	next.Stores = append([]StoreChoice(nil), next.Stores...)
	next.Trips = append([]TripStore(nil), next.Trips...)
	if err := change(&next); err != nil {
		return Settings{}, err
	}
	next.UpdatedBy, next.UpdatedAt = actor.UserID, s.timestamp()
	saved, err := s.store.PutSettings(ctx, next)
	if err != nil {
		return Settings{}, fmt.Errorf("put shopping settings: %w", err)
	}
	return saved, nil
}

// storeBannerError explains a failed StoreBanner lookup: a store of a banner
// that isn't offered yet is the member's to fix; anything else is the store
// not answering.
func storeBannerError(err error) error {
	if errors.Is(err, providers.ErrStoreNotOffered) {
		return invalid("That store isn’t available in DinnerOS yet. Pick another store.")
	}
	return fmt.Errorf("%w: %w", ErrSearchUnavailable, err)
}

// --- Saved products -----------------------------------------------------------

// ListPreferences returns the household's saved products for a provider.
func (s *Service) ListPreferences(ctx context.Context, householdID, provider string) ([]Preference, error) {
	if householdID == "" {
		return nil, errHouseholdRequired
	}
	p, err := s.Provider(provider)
	if err != nil {
		return nil, err
	}
	return s.store.ListPreferences(ctx, householdID, p.Key())
}

// GetPreference returns the product saved for one ingredient.
func (s *Service) GetPreference(ctx context.Context, householdID, provider, ingredientKey string) (Preference, error) {
	if householdID == "" {
		return Preference{}, errHouseholdRequired
	}
	p, err := s.ProviderFor(ctx, householdID, provider)
	if err != nil {
		return Preference{}, err
	}
	key, err := normalizeIngredientKey(ingredientKey)
	if err != nil {
		return Preference{}, err
	}
	return s.store.GetPreference(ctx, householdID, p.Key(), key)
}

// PutPreference saves the product a household buys for an ingredient from a
// pasted product link or product ID, read without fetching anything. It
// reports whether the preference was created.
func (s *Service) PutPreference(ctx context.Context, actor households.Membership, provider, ingredientKey string, in PreferenceInput) (Preference, bool, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Preference{}, false, err
	}
	p, err := s.ProviderFor(ctx, actor.HouseholdID, provider)
	if err != nil {
		return Preference{}, false, err
	}
	key, err := normalizeIngredientKey(ingredientKey)
	if err != nil {
		return Preference{}, false, err
	}
	pref := Preference{HouseholdID: actor.HouseholdID, Provider: p.Key(), IngredientKey: key, UpdatedBy: actor.UserID, UpdatedAt: s.timestamp()}

	productURL, productID := strings.TrimSpace(in.ProductURL), strings.TrimSpace(in.ProductID)
	switch {
	case (productURL == "") == (productID == ""):
		return Preference{}, false, invalid("send productUrl or productId, not both")
	case productID != "" && strings.Trim(productID, "0123456789") != "":
		return Preference{}, false, invalid("productId must be the product’s numeric ID; send a link as productUrl")
	}
	ref, err := p.ParseProduct(productURL + productID)
	if err != nil {
		return Preference{}, false, err
	}
	pref.ProductID = ref.ProductID

	// A pasted link carries the product's name in its slug, and often its
	// size, so a member who pastes a link types nothing. Both are defaults
	// read from the link's own text, never from fetching the page: anything
	// sent explicitly wins, and the app shows them for editing before saving.
	displayName := in.DisplayName
	if strings.TrimSpace(displayName) == "" {
		// A derived name is trimmed rather than rejected: the member typed
		// nothing, so an error would have nothing to tell them to fix.
		displayName = ref.Name
		if r := []rune(displayName); len(r) > MaxDisplayNameLength {
			displayName = string(r[:MaxDisplayNameLength])
		}
	}
	if pref.DisplayName, err = cleanName(displayName, "displayName", true); err != nil {
		return Preference{}, false, err
	}
	size := in.PackageSize
	if size == nil && ref.Size != nil {
		size = &PackageSize{Quantity: ref.Size.Quantity.String(), Unit: ref.Size.Unit.Code}
	}
	if pref.PackageSize, err = normalizePackageSize(size); err != nil {
		return Preference{}, false, err
	}
	if pref.Coverage, err = normalizeCoverage(in.Coverage); err != nil {
		return Preference{}, false, err
	}
	if pref.IngredientName, err = cleanName(in.IngredientName, "ingredientName", false); err != nil {
		return Preference{}, false, err
	}
	if in.SetPrice {
		if err := validatePrice(in.PriceCents); err != nil {
			return Preference{}, false, err
		}
		pref.setPrice, pref.PriceCents = true, in.PriceCents
	}
	if id := catalogID(key); id != "" && s.catalog != nil {
		found, err := s.catalog.IngredientsByID(ctx, []string{id})
		if err != nil {
			return Preference{}, false, fmt.Errorf("look up catalog ingredient: %w", err)
		}
		if len(found) == 0 {
			return Preference{}, false, invalid("ingredientKey doesn’t match a catalog ingredient")
		}
		if pref.IngredientName == "" {
			pref.IngredientName = found[0].Name
		}
	}
	if pref.IngredientName == "" {
		pref.IngredientName = strings.TrimPrefix(baseIngredientKey(key), unnamedKeyPrefix)
	}
	_, recipeID := splitRecipeKey(key)
	switch {
	case in.EveryRecipe && recipeID != "":
		return Preference{}, false, invalid("A product chosen for one recipe can’t also be for every recipe.")
	case recipeID != "":
		if pref.RecipeName, err = cleanName(in.RecipeName, "recipeName", false); err != nil {
			return Preference{}, false, err
		}
	}

	if _, err := s.store.GetPreference(ctx, actor.HouseholdID, p.Key(), key); errors.Is(err, ErrNotFound) {
		n, err := s.store.CountPreferences(ctx, actor.HouseholdID, p.Key())
		if err != nil {
			return Preference{}, false, fmt.Errorf("count saved products: %w", err)
		}
		if n >= MaxPreferencesPerProvider {
			return Preference{}, false, invalid("You can save up to %d products for each store.", MaxPreferencesPerProvider)
		}
	} else if err != nil {
		return Preference{}, false, fmt.Errorf("get saved product: %w", err)
	}
	saved, created, err := s.store.UpsertPreference(ctx, pref)
	if err != nil || !in.EveryRecipe {
		return saved, created, err
	}
	// Every recipe uses it now: the products chosen for one recipe go.
	if err := s.store.DeleteRecipePreferences(ctx, actor.HouseholdID, p.Key(), key); err != nil {
		return Preference{}, false, fmt.Errorf("remove products chosen for one recipe: %w", err)
	}
	return saved, created, nil
}

// DeletePreference removes the product saved for one ingredient.
// SetChangeRequest flags the saved product for an ingredient to replace next
// time, or clears the flag. Flagging is how a member says "not these again"
// while cooking; choosing another product answers it. ErrNotFound when the
// ingredient has no saved product. note is what the member wants instead,
// kept with the flag so whoever picks the next product knows why.
func (s *Service) SetChangeRequest(
	ctx context.Context, actor households.Membership, provider, ingredientKey string, flagged bool, note string,
) (Preference, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Preference{}, err
	}
	note = strings.TrimSpace(note)
	if !utf8.ValidString(note) || utf8.RuneCountInString(note) > MaxChangeNoteLength {
		return Preference{}, invalid("A note can be up to %d characters.", MaxChangeNoteLength)
	}
	key := providers.Key(provider)
	pref, err := s.store.GetPreference(ctx, actor.HouseholdID, key, ingredientKey)
	if err != nil {
		return Preference{}, err
	}
	var req *ChangeRequest
	if flagged {
		req = &ChangeRequest{ProductID: pref.ProductID, Note: note, By: actor.UserID, At: s.timestamp()}
	}
	if err := s.store.SetChangeRequest(ctx, actor.HouseholdID, key, ingredientKey, req); err != nil {
		return Preference{}, err
	}
	pref.ChangeRequest = req
	return pref, nil
}

func (s *Service) DeletePreference(ctx context.Context, actor households.Membership, provider, ingredientKey string) error {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return err
	}
	p, err := s.Provider(provider)
	if err != nil {
		return err
	}
	key, err := normalizeIngredientKey(ingredientKey)
	if err != nil {
		return err
	}
	return s.store.DeletePreference(ctx, actor.HouseholdID, p.Key(), key)
}

func cleanName(name, field string, required bool) (string, error) {
	name = strings.TrimSpace(name)
	switch {
	case name == "" && required:
		return "", invalid("%s is required", field)
	case utf8.RuneCountInString(name) > MaxDisplayNameLength:
		return "", invalid("%s must be at most %d characters", field, MaxDisplayNameLength)
	}
	return name, nil
}

func normalizePackageSize(size *PackageSize) (*PackageSize, error) {
	if size == nil {
		return nil, nil
	}
	const msg = "packageSize needs a positive quantity (such as 16, 1.5, or 1/2) and a DinnerOS unit code (such as oz, floz, lb, g, count, or can)"
	quantity := strings.TrimSpace(size.Quantity)
	q, err := ingredients.ParseQuantity(quantity)
	if err != nil || q.IsZero() || len(quantity) > maxQuantityLength {
		return nil, invalid(msg)
	}
	if _, err := ingredients.LookupUnit(strings.TrimSpace(size.Unit)); err != nil {
		return nil, invalid(msg)
	}
	return &PackageSize{Quantity: q.String(), Unit: strings.TrimSpace(size.Unit)}, nil
}

// --- Match and handoff --------------------------------------------------------

// Match matches the week's grocery list to the household's saved products
// for a provider, without storing anything. When the week has a current
// handoff, every line carries what it already put in the cart, the match
// lists sent products that aren't lines, and the links add only what isn't
// in the cart yet.
func (s *Service) Match(ctx context.Context, householdID, week, provider string, in MatchInput) (Proposal, error) {
	proposal, _, _, err := s.match(ctx, householdID, week, provider, in)
	return proposal, err
}

func (s *Service) match(ctx context.Context, householdID, week, provider string, in MatchInput) (Proposal, providers.GroceryProvider, *Handoff, error) {
	if householdID == "" {
		return Proposal{}, nil, nil, errHouseholdRequired
	}
	p, err := s.ProviderFor(ctx, householdID, provider)
	if err != nil {
		return Proposal{}, nil, nil, err
	}
	if in, err = validateMatchInput(in); err != nil {
		return Proposal{}, nil, nil, err
	}
	if in.checks, err = validateChecks(in.Checks, s.now()); err != nil {
		return Proposal{}, nil, nil, err
	}
	settings, err := s.Settings(ctx, householdID)
	if err != nil {
		return Proposal{}, nil, nil, err
	}
	g, err := s.grocery.GroceryList(ctx, householdID, week)
	if err != nil {
		return Proposal{}, nil, nil, err
	}
	prefs, err := s.store.ListPreferences(ctx, householdID, p.Key())
	if err != nil {
		return Proposal{}, nil, nil, fmt.Errorf("list saved products: %w", err)
	}
	if in.Lines == nil {
		if in.ordered, err = s.orderedKeys(ctx, householdID, g.Week.String(), p.Key()); err != nil {
			return Proposal{}, nil, nil, err
		}
	}
	proposal, err := buildProposal(p, settings, g, prefs, in)
	if err != nil {
		return Proposal{}, nil, nil, err
	}
	current, err := s.currentHandoff(ctx, householdID, proposal.Week, p.Key())
	if err != nil {
		return Proposal{}, nil, nil, err
	}
	if current != nil {
		if err := applyCart(p, &proposal, *current); err != nil {
			return Proposal{}, nil, nil, err
		}
	}
	return proposal, p, current, nil
}

// currentHandoff returns the week's handoff still collecting sends for a
// provider, or nil. That is the active one; failing that, the newest open
// handoff stored before handoffs were kept per week, so a cart filled just
// before this change isn't filled again.
func (s *Service) currentHandoff(ctx context.Context, householdID, week string, provider providers.Key) (*Handoff, error) {
	h, err := s.store.ActiveHandoff(ctx, householdID, week, provider)
	if err == nil {
		return &h, nil
	}
	if !errors.Is(err, ErrNotFound) {
		return nil, fmt.Errorf("get active handoff: %w", err)
	}
	open, err := s.store.ListHandoffs(ctx, householdID, HandoffFilter{Week: week, Status: HandoffOpen, Limit: MaxHandoffList})
	if err != nil {
		return nil, fmt.Errorf("list open handoffs: %w", err)
	}
	for _, h := range open {
		if h.Provider == provider && h.ClosedAt.IsZero() && h.Revision == 0 {
			return &h, nil
		}
	}
	return nil, nil
}

// maxSendAttempts bounds retries when another member changes the handoff
// between reading and writing it.
const maxSendAttempts = 3

// CreateHandoff sends the week's list to the provider's cart and returns the
// week's current handoff with links for what this send adds.
//
// The first send of a week stores a new handoff with every matched line.
// Later sends add to it only what isn't in the cart yet: new lines, and the
// extra packages of a line whose count went up (see Handoff). When nothing
// is new, the handoff comes back unchanged with no links. created reports
// whether a handoff was stored. It needs at least one line with a saved
// product.
//
// The app's product checks (in.Checks) are recorded on the saved products
// first, whatever happens next. A line whose product is gone, or couldn't be
// checked, and that the member hasn't decided about is a
// *DecisionNeededError: nothing is stored or sent.
func (s *Service) CreateHandoff(ctx context.Context, actor households.Membership, week, provider string, in MatchInput) (h Handoff, created bool, err error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return Handoff{}, false, err
	}
	if len(in.Checks) > 0 {
		if err := s.recordReportedChecks(ctx, actor.HouseholdID, provider, in.Checks); err != nil {
			return Handoff{}, false, err
		}
	}
	for range maxSendAttempts {
		proposal, p, current, err := s.match(ctx, actor.HouseholdID, week, provider, in)
		if err != nil {
			return Handoff{}, false, err
		}
		if lines := proposal.NeedsDecision(); len(lines) > 0 {
			return Handoff{}, false, &DecisionNeededError{Lines: lines}
		}
		if len(proposal.Lines) == 0 && slices.ContainsFunc(proposal.Excluded, func(e Excluded) bool { return e.Reason.ForProductCheck() }) {
			return Handoff{}, false, ErrEverythingLeftOut
		}
		if len(proposal.Lines) == 0 && p.HandoffKind() == providers.HandoffListPage {
			return Handoff{}, false, invalid("There’s nothing left on your list to send.")
		}
		if len(proposal.Lines) == 0 {
			return Handoff{}, false, invalid("Nothing on your list has a saved product to add to the cart.")
		}
		// A provider that writes the cart itself needs the household's
		// sign-in before anything is recorded as sent.
		writer, writes := p.(providers.CartWriter)
		var customer string
		if writes {
			if customer, err = s.customerToken(ctx, actor.HouseholdID, p); err != nil {
				return Handoff{}, false, err
			}
		}
		pages, makesPages := p.(providers.ListPageMaker)
		now := s.timestamp()
		if current == nil {
			if makesPages {
				if err := s.makeListPages(ctx, pages, p, proposal.Lines, proposal.Links); err != nil {
					return Handoff{}, false, err
				}
			}
			h, err := s.store.InsertHandoff(ctx, Handoff{Proposal: proposal, CreatedBy: actor.UserID, CreatedAt: now, UpdatedAt: now})
			if errors.Is(err, ErrDuplicate) {
				continue // another member started the week's handoff first
			}
			if err != nil {
				return Handoff{}, false, fmt.Errorf("insert handoff: %w", err)
			}
			if writes {
				if err := s.writeCart(ctx, writer, actor.HouseholdID, p, customer, proposal.Links); err != nil {
					if cerr := s.store.CloseHandoff(ctx, actor.HouseholdID, h.ID, ClosedCartFailed, now); cerr != nil {
						s.logger.ErrorContext(ctx, "close handoff after a failed cart write", "householdId", actor.HouseholdID, "handoffId", h.ID, "error", cerr)
					}
					return Handoff{}, false, err
				}
			}
			packages := 0
			for _, l := range h.Lines {
				packages += l.Packages
			}
			s.recordSend(ctx, actor, h, h.Lines, packages, now)
			return h, true, nil
		}
		next, lineIDs, packages, err := mergeSend(p, *current, proposal, now)
		if err != nil {
			return Handoff{}, false, err
		}
		if len(lineIDs) == 0 {
			unchanged := *current
			unchanged.Links = []CartLink{}
			s.logger.InfoContext(ctx, "shopping handoff already in cart", "householdId", actor.HouseholdID, "handoffId", current.ID)
			return unchanged, false, nil
		}
		if makesPages {
			if err := s.makeListPages(ctx, pages, p, next.Lines, next.Links); err != nil {
				return Handoff{}, false, err
			}
		}
		saved, err := s.store.UpdateHandoffSend(ctx, next, current.Revision)
		if errors.Is(err, ErrConflict) || errors.Is(err, ErrDuplicate) {
			continue
		}
		if err != nil {
			return Handoff{}, false, fmt.Errorf("update handoff: %w", err)
		}
		if writes {
			if err := s.writeCart(ctx, writer, actor.HouseholdID, p, customer, next.Links); err != nil {
				// Nothing was added: put the handoff back as it was.
				if _, rerr := s.store.UpdateHandoffSend(ctx, *current, saved.Revision); rerr != nil {
					s.logger.ErrorContext(ctx, "restore handoff after a failed cart write", "householdId", actor.HouseholdID, "handoffId", current.ID, "error", rerr)
				}
				return Handoff{}, false, err
			}
		}
		var sent []HandoffLine
		for _, id := range lineIDs {
			if l, ok := saved.Line(id); ok {
				sent = append(sent, l)
			}
		}
		s.recordSend(ctx, actor, saved, sent, packages, now)
		return saved, false, nil
	}
	return Handoff{}, false, ErrConflict
}

// writeCart adds a send's items to the signed-in cart. A refused sign-in
// forgets the account, so the member is asked to sign in again.
func (s *Service) writeCart(ctx context.Context, writer providers.CartWriter, householdID string, p providers.GroceryProvider, customer string, links []CartLink) error {
	var items []providers.CartItem
	for _, l := range links {
		for _, it := range l.Items {
			items = append(items, providers.CartItem{ProductID: it.ProductID, Quantity: it.Quantity})
		}
	}
	if len(items) == 0 {
		return nil
	}
	err := writer.AddToCart(ctx, customer, items)
	switch {
	case err == nil:
		return nil
	case errors.Is(err, providers.ErrCustomerSignedOut):
		_ = s.store.DeleteProviderAccount(ctx, householdID, p.Key())
		return ErrNotConnected
	default:
		return fmt.Errorf("%w: add to %s cart: %w", ErrCartUnavailable, p.Name(), err)
	}
}

// makeListPages has a list-page provider (Instacart) make a page for each
// link from the lines it carries, and puts each page's URL on its link.
func (s *Service) makeListPages(ctx context.Context, maker providers.ListPageMaker, p providers.GroceryProvider, lines []HandoffLine, links []CartLink) error {
	byID := make(map[string]HandoffLine, len(lines))
	for _, l := range lines {
		byID[l.ID] = l
	}
	// No date: the household's week may start on another day than the
	// ISO Monday, and a wrong date reads worse than none.
	const title = "Dinners for the week"
	for i := range links {
		items := make([]providers.ListItem, 0, len(links[i].LineIDs))
		for _, id := range links[i].LineIDs {
			l, ok := byID[id]
			if !ok {
				continue
			}
			items = append(items, providers.ListItem{Name: providers.InstacartItemName(l.Name), Measurements: providers.InstacartMeasurements(listAmounts(l))})
		}
		if len(items) == 0 {
			continue
		}
		url, err := maker.MakeListPage(ctx, title, items)
		if err != nil {
			return fmt.Errorf("%w: make %s list: %w", ErrCartUnavailable, p.Name(), err)
		}
		links[i].URL = url
	}
	return nil
}

// listAmounts is what a line asks a list page to buy: what's still needed
// after what's on hand, else its amounts.
func listAmounts(l HandoffLine) []ingredients.Amount {
	if l.Needed != nil {
		if needed := needsOf([]Amount{*l.Needed}); len(needed) > 0 {
			return needed
		}
	}
	return needsOf(l.Amounts)
}

// estimateSend prices a send's lines at the household's saved package prices:
// the cart value analytics reads (decision 674). Lines without a saved price
// are left out and counted as unpriced; a failed lookup estimates nothing.
func (s *Service) estimateSend(ctx context.Context, h Handoff, lines []HandoffLine) (int64, int) {
	prefs, err := s.store.ListPreferences(ctx, h.HouseholdID, h.Provider)
	if err != nil {
		return 0, 0
	}
	price := make(map[string]int64, len(prefs))
	for _, p := range prefs {
		if p.PriceCents != nil && *p.PriceCents > 0 {
			price[p.ProductID] = *p.PriceCents
		}
	}
	var total int64
	priced := 0
	for _, l := range lines {
		if cents, ok := price[l.ProductID]; ok && l.ProductID != "" && l.Packages > 0 {
			total += cents * int64(l.Packages)
			priced++
		}
	}
	return total, priced
}

// recordReportedChecks validates the app's checks and records them on the
// household's saved products.
func (s *Service) recordReportedChecks(ctx context.Context, householdID, provider string, reports []ProductCheckReport) error {
	p, err := s.Provider(provider)
	if err != nil {
		return err
	}
	checks, err := validateChecks(reports, s.now())
	if err != nil {
		return err
	}
	prefs, err := s.store.ListPreferences(ctx, householdID, p.Key())
	if err != nil {
		return fmt.Errorf("list saved products: %w", err)
	}
	return s.recordChecks(ctx, prefs, checks)
}

// recordSend records shopping.handoff_created for one send: the lines its
// links touch, and the packages they add.
func (s *Service) recordSend(ctx context.Context, actor households.Membership, h Handoff, lines []HandoffLine, packages int, at time.Time) {
	payload := events.ShoppingHandoffCreated{
		HandoffID: h.ID, Provider: string(h.Provider), Lines: len(lines), Packages: packages, Excluded: len(h.Excluded), Links: len(h.Links),
	}
	payload.EstimatedCents, payload.PricedLines = s.estimateSend(ctx, h, lines)
	for _, l := range lines {
		if l.Reason != "" {
			payload.CheckAmount++
		}
	}
	events.RecordOrLog(ctx, s.events, s.logger, events.Event{
		HouseholdID: h.HouseholdID, UserID: actor.UserID, Type: events.TypeShoppingHandoffCreated, Week: h.Week, OccurredAt: at, Payload: payload,
	})
	s.logger.InfoContext(ctx, "shopping handoff sent", "householdId", h.HouseholdID, "handoffId", h.ID, "provider", h.Provider,
		"lines", len(lines), "links", len(h.Links))
}

// sendTarget checks a start-over or send-again request and returns the
// week's current handoff, or nil when there is none.
func (s *Service) sendTarget(ctx context.Context, actor households.Membership, week, provider string) (*Handoff, error) {
	if err := authorize(actor, households.PermShoppingEdit); err != nil {
		return nil, err
	}
	p, err := s.ProviderFor(ctx, actor.HouseholdID, provider)
	if err != nil {
		return nil, err
	}
	w, err := planning.ParseWeek(week)
	if err != nil {
		return nil, err
	}
	return s.currentHandoff(ctx, actor.HouseholdID, w.String(), p.Key())
}

// StartOver closes the week's current handoff so the next send adds every
// line again, for when a member emptied the cart or wants to rebuild it. Its
// pending lines are marked not ordered, so "Did you order these?" asks about
// the new handoff instead. Without a current handoff it does nothing.
func (s *Service) StartOver(ctx context.Context, actor households.Membership, week, provider string) error {
	current, err := s.sendTarget(ctx, actor, week, provider)
	if err != nil || current == nil {
		return err
	}
	now := s.timestamp()
	for _, l := range current.Lines {
		if l.Status != LinePending {
			continue
		}
		if _, err := s.store.SkipLine(ctx, current.HouseholdID, current.ID, l.ID, actor.UserID, now); err != nil {
			return fmt.Errorf("skip handoff line: %w", err)
		}
	}
	if err := s.store.CloseHandoff(ctx, current.HouseholdID, current.ID, ClosedStartedOver, now); err != nil {
		return fmt.Errorf("close handoff: %w", err)
	}
	s.logger.InfoContext(ctx, "shopping handoff started over", "householdId", current.HouseholdID, "handoffId", current.ID)
	return nil
}

// SendAgain forgets that one ingredient's pending lines were sent, so the
// next send adds them in full, for when a member removed the product from
// the cart. A confirmed line stays: its purchase is recorded. Without a
// current handoff, or nothing pending for the ingredient, it does nothing.
func (s *Service) SendAgain(ctx context.Context, actor households.Membership, week, provider, ingredientKey string) error {
	key, err := normalizeIngredientKey(ingredientKey)
	if err != nil {
		return err
	}
	current, err := s.sendTarget(ctx, actor, week, provider)
	if err != nil || current == nil {
		return err
	}
	if !current.Active {
		// A handoff stored before handoffs were kept per week becomes the
		// active one first, so the removal below applies to it.
		next := *current
		next.UpdatedAt = s.timestamp()
		if _, err := s.store.UpdateHandoffSend(ctx, next, current.Revision); err != nil && !errors.Is(err, ErrConflict) && !errors.Is(err, ErrDuplicate) {
			return fmt.Errorf("activate handoff: %w", err)
		}
	}
	removed, err := s.store.RemovePendingLines(ctx, current.HouseholdID, current.ID, key, s.timestamp())
	if err != nil {
		return fmt.Errorf("remove handoff lines: %w", err)
	}
	s.logger.InfoContext(ctx, "shopping handoff line sent again", "householdId", current.HouseholdID, "handoffId", current.ID, "removed", removed)
	return nil
}

// closeWeek closes the week's handoffs once it is marked ordered: the cart
// was checked out, so the next send starts a new handoff.
func (s *Service) closeWeek(ctx context.Context, householdID, week string) error {
	n, err := s.store.CloseWeekHandoffs(ctx, householdID, week, ClosedOrdered, s.timestamp())
	if err != nil {
		return fmt.Errorf("close week handoffs: %w", err)
	}
	if n > 0 {
		s.logger.InfoContext(ctx, "shopping handoffs closed", "householdId", householdID, "week", week, "count", n)
	}
	return nil
}

// reopenWeek undoes closeWeek when the ordered mark is taken back: for each
// provider, the newest handoff becomes current again if marking the week
// closed it and it still has pending lines, so the cart it filled isn't
// filled again.
func (s *Service) reopenWeek(ctx context.Context, householdID, week string) error {
	list, err := s.store.ListHandoffs(ctx, householdID, HandoffFilter{Week: week, Limit: MaxHandoffList})
	if err != nil {
		return fmt.Errorf("list week handoffs: %w", err)
	}
	seen := map[providers.Key]bool{}
	for _, h := range list {
		if seen[h.Provider] {
			continue
		}
		seen[h.Provider] = true
		if h.Active || h.ClosedReason != ClosedOrdered || h.Status() != HandoffOpen {
			continue
		}
		if err := s.store.ReopenHandoff(ctx, householdID, h.ID, s.timestamp()); err != nil && !errors.Is(err, ErrDuplicate) {
			return fmt.Errorf("reopen handoff: %w", err)
		}
	}
	return nil
}

var isoWeek = regexp.MustCompile(`^\d{4}-W(0[1-9]|[1-4]\d|5[0-3])$`)

// ListHandoffs returns the household's handoffs, newest first.
func (s *Service) ListHandoffs(ctx context.Context, householdID string, f HandoffFilter) ([]Handoff, error) {
	if householdID == "" {
		return nil, errHouseholdRequired
	}
	switch {
	case f.Week != "" && !isoWeek.MatchString(f.Week):
		return nil, invalid("week must be an ISO week such as 2026-W38")
	case f.Status != "" && f.Status != HandoffOpen && f.Status != HandoffDone:
		return nil, invalid("status must be open or done")
	case f.Limit < 0 || f.Limit > MaxHandoffList:
		return nil, invalid("limit must be between 1 and %d", MaxHandoffList)
	}
	return s.store.ListHandoffs(ctx, householdID, f)
}

// GetHandoff returns one of the household's handoffs.
func (s *Service) GetHandoff(ctx context.Context, householdID, id string) (Handoff, error) {
	if householdID == "" {
		return Handoff{}, errHouseholdRequired
	}
	return s.store.GetHandoff(ctx, householdID, id)
}

// --- Confirm ------------------------------------------------------------------

// ConfirmedPurchase is the pantry purchase for one confirmed line. Created
// is false when the line was already confirmed.
type ConfirmedPurchase struct {
	LineID string
	pantry.PurchaseResult
}

// ConfirmResult is returned by Service.Confirm.
type ConfirmResult struct {
	Handoff   Handoff
	Purchases []ConfirmedPurchase
}

// Confirm records what a member says was ordered from a handoff. Each
// confirmed line becomes one pantry purchase with source provider, written
// from the stored line: a package count with the product's size, or an
// exact count when the size is itself a count. Confirming is idempotent per
// line: a confirmed line keeps its first purchase, which is returned again.
// SkipRest marks the other pending lines as not ordered.
func (s *Service) Confirm(ctx context.Context, actor households.Membership, handoffID string, in ConfirmInput) (ConfirmResult, error) {
	if err := authorize(actor, households.PermPantryEdit); err != nil {
		return ConfirmResult{}, err
	}
	h, err := s.store.GetHandoff(ctx, actor.HouseholdID, handoffID)
	if err != nil {
		return ConfirmResult{}, err
	}
	targets, err := confirmTargets(h, in)
	if err != nil {
		return ConfirmResult{}, err
	}
	// A pack put away on the week's checklist was plainly ordered and is already in the
	// pantry: "all" doesn't add it again, and "skip the rest" doesn't mark it not ordered,
	// which would also take it off the checklist (Hark's build 123 review, round 12).
	putAway, err := s.putAwayLines(ctx, actor.HouseholdID, h)
	if err != nil {
		return ConfirmResult{}, err
	}
	if in.All {
		kept := targets[:0]
		for _, t := range targets {
			if !putAway[t.LineID] {
				kept = append(kept, t)
			}
		}
		targets = kept
	}

	var res ConfirmResult
	payload := events.ShoppingOrderConfirmed{HandoffID: h.ID, Provider: string(h.Provider)}
	for _, t := range targets {
		purchase, created, err := s.confirmLine(ctx, actor, h, t)
		if err != nil {
			return ConfirmResult{}, err
		}
		if purchase != nil {
			res.Purchases = append(res.Purchases, ConfirmedPurchase{LineID: t.LineID, PurchaseResult: *purchase})
		}
		if created {
			payload.Confirmed++
			payload.Packages += t.Packages
		}
	}
	if in.SkipRest {
		chosen := map[string]bool{}
		for _, t := range targets {
			chosen[t.LineID] = true
		}
		for _, l := range h.Lines {
			if l.Status != LinePending || chosen[l.ID] || putAway[l.ID] {
				continue
			}
			skipped, err := s.store.SkipLine(ctx, h.HouseholdID, h.ID, l.ID, actor.UserID, s.timestamp())
			if err != nil {
				return ConfirmResult{}, fmt.Errorf("skip handoff line: %w", err)
			}
			if skipped {
				payload.Skipped++
			}
		}
	}
	if res.Handoff, err = s.store.GetHandoff(ctx, h.HouseholdID, h.ID); err != nil {
		return ConfirmResult{}, err
	}
	// Every line answered means the order was placed, so the week's next
	// send starts a new handoff rather than adding to this one.
	if res.Handoff.Status() == HandoffDone && res.Handoff.ClosedAt.IsZero() {
		if err := s.store.CloseHandoff(ctx, h.HouseholdID, h.ID, ClosedConfirmed, s.timestamp()); err != nil {
			return ConfirmResult{}, fmt.Errorf("close handoff: %w", err)
		}
		if res.Handoff, err = s.store.GetHandoff(ctx, h.HouseholdID, h.ID); err != nil {
			return ConfirmResult{}, err
		}
	}
	if payload.Confirmed > 0 || payload.Skipped > 0 {
		events.RecordOrLog(ctx, s.events, s.logger, events.Event{
			HouseholdID: h.HouseholdID, UserID: actor.UserID, Type: events.TypeShoppingOrderConfirmed, Week: h.Week,
			OccurredAt: s.timestamp(), Payload: payload,
		})
		s.logger.InfoContext(ctx, "shopping order confirmed", "householdId", h.HouseholdID, "handoffId", h.ID,
			"confirmed", payload.Confirmed, "skipped", payload.Skipped)
	}
	return res, nil
}

// confirmTargets resolves what to confirm, in handoff line order, with
// package counts filled in.
func confirmTargets(h Handoff, in ConfirmInput) ([]ConfirmLine, error) {
	switch {
	case in.All && len(in.Lines) > 0:
		return nil, invalid("send all or lines, not both")
	case !in.All && len(in.Lines) == 0 && !in.SkipRest:
		return nil, invalid("send all: true, the lines that were ordered, or skipRest: true when nothing was")
	case len(in.Lines) > len(h.Lines):
		return nil, invalid("lines lists more lines than the handoff has")
	}
	requested := map[string]int{}
	prices := map[string]*int64{}
	for _, l := range in.Lines {
		if _, dup := requested[l.LineID]; dup {
			return nil, invalid("lines lists %s more than once", l.LineID)
		}
		if _, ok := h.Line(l.LineID); !ok {
			return nil, invalid("line %q isn’t in this handoff", l.LineID)
		}
		if l.Packages < 0 || l.Packages > providers.MaxPackages {
			return nil, invalid("packages must be between 1 and %d", providers.MaxPackages)
		}
		if err := validatePrice(l.PriceCents); err != nil {
			return nil, err
		}
		requested[l.LineID] = l.Packages
		if l.PriceCents != nil {
			prices[l.LineID] = l.PriceCents
		}
	}
	var out []ConfirmLine
	for _, l := range h.Lines {
		packages, ok := requested[l.ID]
		if in.All {
			ok = l.Status != LineSkipped
		}
		if !ok {
			continue
		}
		if packages == 0 {
			packages = l.Packages
		}
		out = append(out, ConfirmLine{LineID: l.ID, Packages: packages, PriceCents: prices[l.ID]})
	}
	return out, nil
}

// confirmLine records one line's purchase. It returns the purchase (nil
// only when a confirmed line's purchase is missing) and whether this call
// confirmed the line.
func (s *Service) confirmLine(ctx context.Context, actor households.Membership, h Handoff, t ConfirmLine) (*pantry.PurchaseResult, bool, error) {
	line, _ := h.Line(t.LineID)
	existing := func() (*pantry.PurchaseResult, bool, error) {
		found, ok, err := s.pantry.FindProviderPurchase(ctx, h.HouseholdID, h.ID, line.ID)
		if err != nil || !ok {
			return nil, false, err
		}
		return &found, false, nil
	}
	if line.Status == LineConfirmed {
		return existing()
	}
	now := s.timestamp()
	claimed, err := s.store.ClaimLine(ctx, h.HouseholdID, h.ID, line.ID, now, now.Add(-claimTimeout))
	if err != nil {
		return nil, false, fmt.Errorf("claim handoff line: %w", err)
	}
	if !claimed {
		current, err := s.store.GetHandoff(ctx, h.HouseholdID, h.ID)
		if err != nil {
			return nil, false, err
		}
		if l, ok := current.Line(line.ID); ok && l.Status == LineConfirmed {
			return existing()
		}
		return nil, false, ErrConflict
	}
	price := line.PriceCents
	if t.PriceCents != nil {
		price = t.PriceCents
	}
	line.Pantry = pantryTrackingFor(line, t.Packages)
	if line.Pantry == PantryTracked && s.dontKeep(ctx, h.HouseholdID, line.Name) {
		// The household doesn't keep what's left of it: it's bought for the
		// week, not stocked (pantry/leftovers.go).
		line.Pantry = PantryNotTracked
	}
	var recorded *pantry.PurchaseResult
	if line.Pantry == PantryTracked {
		in := providerPurchase(h, line, t.Packages)
		in.PriceCents = price
		res, err := s.pantry.RecordProviderPurchase(ctx, actor, in)
		if err != nil {
			if releaseErr := s.store.ReleaseLine(context.WithoutCancel(ctx), h.HouseholdID, h.ID, line.ID); releaseErr != nil {
				s.logger.WarnContext(ctx, "release handoff line failed", "handoffId", h.ID, "lineId", line.ID, "error", releaseErr)
			}
			return nil, false, err
		}
		recorded, line.PurchaseID = &res, res.Purchase.ID
	}
	line.ConfirmedPackages, line.ConfirmedBy, line.ConfirmedAt = t.Packages, actor.UserID, now
	if err := s.store.ConfirmLine(ctx, h.HouseholdID, h.ID, line, now); err != nil {
		return nil, false, fmt.Errorf("confirm handoff line: %w", err)
	}
	if t.PriceCents != nil {
		if _, err := s.store.SetLinePrices(ctx, h.HouseholdID, h.ID, map[string]*int64{line.ID: t.PriceCents}, now); err != nil {
			return nil, false, fmt.Errorf("price handoff line: %w", err)
		}
		s.rememberPackagePrice(ctx, h, line, t.Packages, t.PriceCents)
	}
	return recorded, true, nil
}

// providerPurchase maps a confirmed line to the pantry purchase: packages
// with the product's measured size ("2 package, 1 package = 16 oz"), an
// exact amount when the size is a discrete unit (2 × 12 count = 24 count),
// or a bare package count without a size.
func providerPurchase(h Handoff, line HandoffLine, packages int) pantry.ProviderPurchaseInput {
	in := pantry.ProviderPurchaseInput{
		Quantity: strconv.Itoa(packages), Unit: "package", Week: h.Week,
		Provider: pantry.ProviderRef{Key: string(h.Provider), HandoffID: h.ID, LineID: line.ID, ProductID: line.ProductID},
	}
	if id := line.IngredientID(); id != "" {
		in.IngredientID = id
	} else {
		name := strings.TrimPrefix(baseIngredientKey(line.IngredientKey), unnamedKeyPrefix)
		in.Name = line.Name
		if ingredients.NormalizeName(line.Name) != name {
			in.Name = name
		}
	}
	if h.Provider == providers.KeyInstacart {
		// A list-page line (Instacart) bought what the list asked for, not
		// a package of a saved product.
		if amounts := listAmounts(line); len(amounts) == 1 {
			in.Quantity, in.Unit = amounts[0].Quantity.String(), amounts[0].Unit.Code
		}
		return in
	}
	if size := amountFromSize(line.PackageSize); size != nil {
		if size.Unit.Discrete() {
			in.Quantity = size.Quantity.Mul(ingredients.NewQuantity(int64(packages), 1)).String()
			in.Unit = size.Unit.Code
		} else {
			in.UnitSize = &pantry.UnitSize{Unit: "package", Quantity: size.Quantity.String(), SizeUnit: size.Unit.Code}
		}
	}
	return in
}
