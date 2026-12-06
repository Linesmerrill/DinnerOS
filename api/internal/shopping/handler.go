package shopping

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/auth"
	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
)

// PantryRenderer renders pantry items for confirm responses.
// *pantry.Service implements it.
type PantryRenderer interface {
	ItemResponse(ctx context.Context, item pantry.Item) pantry.PantryItemResponse
}

// HouseholdLister lists the households a user belongs to. *households.Service
// implements it. The store catalog uses it to mark what the caller's own
// household already asked for; it is optional, and without it every
// requestedByHousehold is false.
type HouseholdLister interface {
	ListForUser(ctx context.Context, userID string) ([]households.UserHousehold, error)
}

// HandlerOptions configures the shopping HTTP handlers.
type HandlerOptions struct {
	Service    *Service
	Pantry     PantryRenderer
	Authorizer households.Authorizer
	// Households is optional; see HouseholdLister.
	Households HouseholdLister
	Tokens     auth.AccessTokenValidator
	// AppURLScheme is the app's URL scheme, where a provider sign-in ends.
	AppURLScheme string
	// Operators are the user IDs who may read store request totals across
	// households (OPERATOR_USER_IDS).
	Operators []string
	Logger    *slog.Logger
	// RequirePlus guards the routes behind DinnerOS Plus; nil lets every
	// request through.
	RequirePlus func(http.Handler) http.Handler
}

// Handler serves the shopping endpoints.
type Handler struct {
	opts   HandlerOptions
	logger *slog.Logger
}

// NewHandler returns a Handler.
func NewHandler(opts HandlerOptions) *Handler {
	if opts.RequirePlus == nil {
		opts.RequirePlus = func(next http.Handler) http.Handler { return next }
	}
	logger := opts.Logger
	if logger == nil {
		logger = slog.New(slog.DiscardHandler)
	}
	return &Handler{opts: opts, logger: logger}
}

// Mount registers the routes on r, which is expected to be the /api/v1 router.
func (h *Handler) Mount(r chi.Router) {
	// The provider's sign-in page returns here, outside the app: the signed
	// state stands in for a DinnerOS token.
	r.Get("/shopping/{provider}/callback", h.connectCallback)
	r.Group(func(r chi.Router) {
		r.Use(auth.RequireAuth(h.opts.Tokens))
		view := households.RequirePermission(h.opts.Authorizer, households.PermHouseholdView, h.logger)
		edit := households.RequirePermission(h.opts.Authorizer, households.PermShoppingEdit, h.logger)
		pantryEdit := households.RequirePermission(h.opts.Authorizer, households.PermPantryEdit, h.logger)
		planEdit := households.RequirePermission(h.opts.Authorizer, households.PermPlanEdit, h.logger)
		h.mountUsuals(r, view, planEdit)
		const base = "/households/{householdId}/shopping"
		r.Get("/shopping/providers", h.listProviders)
		r.Get("/shopping/catalog", h.storeCatalog)
		r.Get("/shopping/requests/summary", h.storeRequestSummary)
		r.With(view).Get(base+"/settings", h.getSettings)
		r.With(edit).Put(base+"/settings", h.putSettings)
		r.With(edit).Put(base+"/settings/default", h.putDefaultStore)
		r.With(edit).Delete(base+"/settings/stores/{provider}", h.deleteStore)
		r.With(edit).Put(base+"/weeks/{week}/store", h.putTripStore)
		r.With(view).Get(base+"/handoffs", h.listHandoffs)
		r.With(view).Get(base+"/handoffs/{handoffId}", h.getHandoff)
		r.With(view).Get(base+"/handoffs/{handoffId}/bulk-packs", h.bulkPacks)
		r.With(pantryEdit).Post(base+"/handoffs/{handoffId}/confirm", h.confirm)
		r.With(pantryEdit).Post(base+"/handoffs/{handoffId}/prices", h.setPrices)
		r.With(view, h.opts.RequirePlus).Get(base+"/weeks/{week}/cost", h.getWeekCost)
		r.With(edit).Put(base+"/weeks/{week}/spend", h.setWeekSpend)
		r.With(view, h.opts.RequirePlus).Get(base+"/savings", h.getSavings)
		r.With(view).Get(base+"/requests", h.listStoreRequests)
		r.With(view).Post(base+"/requests", h.requestStore)
		r.With(view).Delete(base+"/requests/{requestId}", h.deleteStoreRequest)
		const prep = "/households/{householdId}/prep/weeks/{week}"
		r.With(view).Get(prep, h.prepSession)
		r.With(pantryEdit).Post(prep+"/cards/{cardId}/done", h.completePrepCard)
		r.With(pantryEdit).Post(prep+"/cards/{cardId}/skip", h.skipPrepCard)
		r.With(view).Get(base+"/weeks/{week}/order", h.getOrderReminder)
		r.With(edit).Put(base+"/weeks/{week}/order", h.setWeekOrdered)
		r.With(view).Get(base+"/{provider}/connection", h.getConnection)
		r.With(edit).Post(base+"/{provider}/connection", h.connect)
		r.With(edit).Delete(base+"/{provider}/connection", h.disconnect)
		r.With(view).Get(base+"/{provider}/stores", h.findStores)
		r.With(view).Get(base+"/{provider}/products", h.searchProducts)
		r.With(view).Get(base+"/{provider}/suggestions", h.matchSuggestions)
		r.With(view).Get(base+"/{provider}/preferences", h.listPreferences)
		r.With(view).Get(base+"/{provider}/preferences/{ingredientKey}", h.getPreference)
		r.With(edit).Put(base+"/{provider}/preferences/{ingredientKey}", h.putPreference)
		r.With(edit).Delete(base+"/{provider}/preferences/{ingredientKey}", h.deletePreference)
		r.With(edit).Put(base+"/{provider}/preferences/{ingredientKey}/change-request", h.flagPreference(true))
		r.With(edit).Delete(base+"/{provider}/preferences/{ingredientKey}/change-request", h.flagPreference(false))
		const plan = "/households/{householdId}/plans/{week}/shopping/{provider}"
		r.With(view).Post(plan+"/match", h.match)
		r.With(edit).Post(plan+"/handoffs", h.createHandoff)
		r.With(edit).Post(plan+"/handoffs/start-over", h.startOver)
		r.With(edit).Post(plan+"/handoffs/send-again", h.sendAgain)
	})
}

// --- Wire types ---------------------------------------------------------------

// CapabilitiesResponse says what a provider can do.
type CapabilitiesResponse struct {
	Handoff          providers.HandoffKind `json:"handoff"`
	PasteProductLink bool                  `json:"pasteProductLink"`
	StoreID          bool                  `json:"storeId"`
	ProductSearch    bool                  `json:"productSearch"`
	ProductLookup    bool                  `json:"productLookup"`
	StoreFinder      bool                  `json:"storeFinder"`
	CartWrite        bool                  `json:"cartWrite"`
	OrderImport      bool                  `json:"orderImport"`
	// CustomerAccount is true when a member signs in to the provider before
	// the cart can be filled.
	CustomerAccount bool `json:"customerAccount"`
}

// ProviderResponse is an enabled shopping provider.
type ProviderResponse struct {
	Key  providers.Key `json:"key"`
	Name string        `json:"name"`
	// AffiliateTracked is true when handoff links carry affiliate tracking,
	// which the app must disclose next to the button.
	AffiliateTracked bool `json:"affiliateTracked"`
	// AffiliateDisclosure is the sentence the app shows next to the store's
	// button when its links are tracked, and empty when they aren't.
	AffiliateDisclosure string               `json:"affiliateDisclosure,omitempty"`
	Capabilities        CapabilitiesResponse `json:"capabilities"`
	// Banners name the store brands a provider serves when it serves more
	// than one ("Fry's", "Ralphs"); Name is then the family's ("Kroger"), and
	// a household's own brand is its settings' providerName.
	Banners []string `json:"banners,omitempty"`
}

// bannerLister is a provider serving several Kroger banners.
type bannerLister interface {
	Banners() []providers.KrogerBanner
}

// ProviderListResponse is returned by GET /shopping/providers.
type ProviderListResponse struct {
	Items []ProviderResponse `json:"items"`
}

// SettingsResponse is the household's shopping settings.
type SettingsResponse struct {
	Provider  *providers.Key `json:"provider"`
	StoreID   *string        `json:"storeId"`
	StoreName *string        `json:"storeName"`
	// Banner is the household's Kroger banner ("ralphs"), set from its
	// store, or null; ProviderName is the store brand it shops at ("Ralphs"),
	// which is what the app calls the store (decision 652).
	Banner       *string `json:"banner"`
	ProviderName *string `json:"providerName"`
	// Stores are every store the household set up, the default among them
	// (decision 653); the fields above repeat the default's, for older apps.
	Stores []StoreChoiceResponse `json:"stores"`
	// Trips are the weeks that shop at a store other than the default.
	Trips     []TripStoreResponse `json:"trips"`
	UpdatedBy *string             `json:"updatedBy"`
	UpdatedAt *time.Time          `json:"updatedAt"`
}

// StoreChoiceResponse is one store a household set up.
type StoreChoiceResponse struct {
	Provider providers.Key `json:"provider"`
	// ProviderName is what the app calls the store ("Walmart", "Ralphs").
	ProviderName string  `json:"providerName"`
	StoreID      *string `json:"storeId"`
	StoreName    *string `json:"storeName"`
	Banner       *string `json:"banner"`
	IsDefault    bool    `json:"isDefault"`
}

// TripStoreResponse is the store one week shops at.
type TripStoreResponse struct {
	Week     string        `json:"week"`
	Provider providers.Key `json:"provider"`
}

// UpdateSettingsRequest is the body of PUT .../shopping/settings: sets up
// one store, keeping the others.
type UpdateSettingsRequest struct {
	Provider string  `json:"provider"`
	StoreID  *string `json:"storeId"`
	// StoreName is the picked store's name, kept for display.
	StoreName string `json:"storeName,omitempty"`
	// MakeDefault makes the store the default; absent is true, as picking
	// a store did when a household had one.
	MakeDefault *bool `json:"makeDefault,omitempty"`
}

// StoreProviderRequest names a store: the body of PUT .../settings/default
// and PUT .../weeks/{week}/store, where null goes back to the default.
type StoreProviderRequest struct {
	Provider *string `json:"provider"`
}

// PackageSizeRequest is a package size in a request.
type PackageSizeRequest struct {
	Quantity string `json:"quantity"`
	Unit     string `json:"unit"`
}

// PackageSizeResponse is how much one package holds.
type PackageSizeResponse struct {
	Quantity      string  `json:"quantity"`
	QuantityValue float64 `json:"quantityValue"`
	Unit          string  `json:"unit"`
	Text          string  `json:"text"`
}

// PreferenceRequest is the body of PUT .../preferences/{ingredientKey}.
type PreferenceRequest struct {
	ProductURL string `json:"productUrl"`
	ProductID  string `json:"productId"`
	// DisplayName is optional when productUrl's slug names the product.
	DisplayName    string              `json:"displayName"`
	PackageSize    *PackageSizeRequest `json:"packageSize"`
	IngredientName string              `json:"ingredientName"`
	// RecipeName names the recipe on a per-recipe key
	// ({ingredientKey}@{recipeId}): "Just for Tacos".
	RecipeName string `json:"recipeName"`
	// EveryRecipe makes this the product every recipe uses, removing the
	// ingredient's per-recipe products.
	EveryRecipe bool `json:"everyRecipe"`
	// Coverage overrides how a package covers a week's need; omitted or ""
	// follows the ingredient's grocery category.
	Coverage providers.Coverage `json:"coverage"`
	// PriceCents is one package's price: omitted keeps the saved price,
	// null clears it.
	PriceCents httpx.Optional[int64] `json:"priceCents"`
}

// PreferenceResponse is a saved product for an ingredient.
type PreferenceResponse struct {
	ID             string        `json:"id"`
	Provider       providers.Key `json:"provider"`
	IngredientKey  string        `json:"ingredientKey"`
	IngredientID   *string       `json:"ingredientId"`
	IngredientName string        `json:"ingredientName"`
	// RecipeID and RecipeName are set on a product chosen for one recipe
	// only, and null on the household's usual one.
	RecipeID   *string `json:"recipeId"`
	RecipeName *string `json:"recipeName"`
	// Note says so in words: "Just for Tacos", or null.
	Note        *string              `json:"note"`
	ProductID   string               `json:"productId"`
	ProductURL  string               `json:"productUrl"`
	DisplayName string               `json:"displayName"`
	PackageSize *PackageSizeResponse `json:"packageSize"`
	// Coverage is the household's override, or "" to follow the category.
	Coverage providers.Coverage `json:"coverage"`
	// PriceCents is one package's price, or null when none was entered.
	PriceCents     *int64     `json:"priceCents"`
	PriceUpdatedAt *time.Time `json:"priceUpdatedAt"`
	// PriceSource is member (typed, confirmed, or imported) or provider (the
	// price Walmart's page showed at a check), or null without a price.
	PriceSource *PriceSource `json:"priceSource"`
	// Check is the latest check a phone reported for this product, or null.
	Check *ProductCheckResponse `json:"check"`
	// NeedsRechoosing is true when that check found the product gone.
	NeedsRechoosing bool `json:"needsRechoosing"`
	// ChangeRequested is true when a member flagged this product to replace
	// next time.
	ChangeRequested bool `json:"changeRequested"`
	// ChangeNote is the member's note on that flag ("Get lo mein noodles"),
	// omitted when there is none.
	ChangeNote string    `json:"changeNote,omitempty"`
	CreatedBy  string    `json:"createdBy"`
	CreatedAt  time.Time `json:"createdAt"`
	UpdatedBy  string    `json:"updatedBy"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

// ProductCheckResponse is a saved product's latest check on the provider's
// site, as a phone reported it.
type ProductCheckResponse struct {
	Status    ProductStatus `json:"status"`
	CheckedAt time.Time     `json:"checkedAt"`
	// Name and PriceCents are what the provider's page showed, or null.
	Name       *string `json:"name"`
	PriceCents *int64  `json:"priceCents"`
}

// LineCheckResponse is the product check a line or exclusion went with.
type LineCheckResponse struct {
	Status    ProductStatus `json:"status"`
	CheckedAt time.Time     `json:"checkedAt"`
	// Decision is send_anyway or leave_out, or null.
	Decision *CheckDecision `json:"decision"`
	// Saved is true when the app reported no check and the status is the
	// saved product's last recorded one.
	Saved bool `json:"saved"`
}

// ProductCheckRequest is one line's product check in a match or hand-off
// request: what the phone found on the provider's page, and the member's
// decision about a gone or unchecked product.
type ProductCheckRequest struct {
	IngredientKey string        `json:"ingredientKey"`
	ProductID     string        `json:"productId"`
	Status        ProductStatus `json:"status"`
	CheckedAt     time.Time     `json:"checkedAt"`
	Name          string        `json:"name"`
	PriceCents    *int64        `json:"priceCents"`
	Decision      CheckDecision `json:"decision"`
}

// PreferenceListResponse is returned by GET .../preferences.
type PreferenceListResponse struct {
	Items []PreferenceResponse `json:"items"`
}

// LineSelectionRequest selects a grocery line.
type LineSelectionRequest struct {
	IngredientKey string `json:"ingredientKey"`
	Packages      int    `json:"packages"`
}

// MatchRequest is the body of POST .../match and .../handoffs.
type MatchRequest struct {
	Lines          []LineSelectionRequest `json:"lines"`
	CheckedOffKeys []string               `json:"checkedOffKeys"`
	ExcludeKeys    []string               `json:"excludeKeys"`
	// ProductChecks are the app's checks of the saved products this send
	// adds, with the member's decisions.
	ProductChecks []ProductCheckRequest `json:"productChecks"`
}

// AmountResponse is a grocery amount.
type AmountResponse struct {
	Quantity      string  `json:"quantity"`
	QuantityValue float64 `json:"quantityValue"`
	Unit          string  `json:"unit"`
	Text          string  `json:"text"`
}

// ProductResponse is the product a line hands off.
type ProductResponse struct {
	// ChangeRequested is true when a member flagged this product to replace.
	ChangeRequested bool `json:"changeRequested,omitempty"`
	// ChangeNote is the member's note on that flag, omitted when none.
	ChangeNote  string               `json:"changeNote,omitempty"`
	ProductID   string               `json:"productId"`
	DisplayName string               `json:"displayName"`
	ProductURL  string               `json:"productUrl"`
	PackageSize *PackageSizeResponse `json:"packageSize"`
}

// ConfirmationResponse is a handoff line's confirmation state.
type ConfirmationResponse struct {
	Status      LineStatus `json:"status"`
	Packages    *int       `json:"packages"`
	PurchaseID  *string    `json:"purchaseId"`
	ConfirmedBy *string    `json:"confirmedBy"`
	ConfirmedAt *time.Time `json:"confirmedAt"`
	SkippedBy   *string    `json:"skippedBy"`
	SkippedAt   *time.Time `json:"skippedAt"`
}

// HandoffLineResponse is a grocery line matched to a product.
type HandoffLineResponse struct {
	ID            string           `json:"id"`
	IngredientKey string           `json:"ingredientKey"`
	IngredientID  *string          `json:"ingredientId"`
	Name          string           `json:"name"`
	Category      string           `json:"category"`
	Amounts       []AmountResponse `json:"amounts"`
	QuantityText  string           `json:"quantityText"`
	Unquantified  bool             `json:"unquantified"`
	GroceryStatus grocery.Status   `json:"groceryStatus"`
	Product       ProductResponse  `json:"product"`
	// ComputedPackages is the package math; Packages is what the link asks
	// for.
	ComputedPackages   int               `json:"computedPackages"`
	Packages           int               `json:"packages"`
	PackagesOverridden bool              `json:"packagesOverridden"`
	CheckAmount        bool              `json:"checkAmount"`
	Reason             *providers.Reason `json:"reason"`
	ReasonText         *string           `json:"reasonText"`
	CoverageText       string            `json:"coverageText"`
	// Coverage is the rule the count was computed under.
	Coverage providers.Coverage `json:"coverage"`
	// CoversWeek is true when the count assumes one package covers the
	// week, because the need couldn't be measured against the package.
	CoversWeek bool `json:"coversWeek"`
	// SearchTerms is what to search for to find this product again.
	SearchTerms SearchTermsResponse `json:"searchTerms"`
	// Confirmation is null on a match, which isn't stored.
	Confirmation *ConfirmationResponse `json:"confirmation"`
	// Cart is set on a match when the week has a current handoff, and null
	// otherwise (and on stored handoffs, whose packages are what was sent).
	Cart *LineCartResponse `json:"cart"`
	// Recipes are the planned recipes the line is for, never null.
	Recipes []RecipeRefResponse `json:"recipes"`
	// Shares split the line by meal: each meal's own amount, and whether it
	// is for a component of that meal. The line stays one purchase with one
	// package count. Empty on a stored handoff.
	Shares []planning.GroceryShareResponse `json:"shares"`
	// AlsoCalled are the other names the household said are this item
	// (decision 661), never null. Empty on a stored handoff.
	AlsoCalled []planning.AlsoCalledResponse `json:"alsoCalled"`
	// PriceCents is what the line cost in all, or null.
	PriceCents *int64 `json:"priceCents"`
	// Pantry is null until confirmed; then tracked (a pantry purchase) or
	// not_tracked (fresh for the week, used up).
	Pantry *PantryTracking `json:"pantry"`
	// Check is the product check the line went with, or null when none was
	// reported.
	Check *LineCheckResponse `json:"check"`
	// Added is true for an item a member added by hand that no meal needs
	// (decision 651): its count is its packages, and it can be removed.
	Added bool `json:"added"`
	// ProductChoices are what Change Product offers (recipeproducts.go).
	ProductChoices ProductChoicesResponse `json:"productChoices"`
}

// ProductChoicesResponse is where a line's product can be changed: for one
// of the meals that use the ingredient ("Just for Tacos"), or for every
// recipe. A line under a per-recipe key ({ingredientKey}@{recipeId}) is that
// meal's own product.
type ProductChoicesResponse struct {
	// IngredientKey is the ingredient's own key: saving under it with
	// everyRecipe changes the product every recipe uses.
	IngredientKey string `json:"ingredientKey"`
	// Recipes are the meals this line's product can be changed for alone, in
	// plan order, each with the key to save under; never null. A meal's own
	// line lists that meal only, and the usual line the meals without a line
	// of their own.
	Recipes []RecipeProductChoiceResponse `json:"recipes"`
	// ForRecipe is the meal this line's product was chosen for, or null on
	// the household's usual product.
	ForRecipe *RecipeRefResponse `json:"forRecipe"`
	// Note is "Just for Tacos" on a meal's own product, or null.
	Note *string `json:"note"`
}

// RecipeProductChoiceResponse is a meal a product can be chosen for alone.
type RecipeProductChoiceResponse struct {
	RecipeID   string `json:"recipeId"`
	RecipeName string `json:"recipeName"`
	// Key is the saved-product key for this meal's own product.
	Key string `json:"key"`
}

// RecipeRefResponse names a recipe a line is for.
type RecipeRefResponse struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// LineCartResponse is what a match line already has in the cart.
type LineCartResponse struct {
	SentPackages   int `json:"sentPackages"`
	AddPackages    int `json:"addPackages"`
	RemovePackages int `json:"removePackages"`
}

// SentLineResponse is a product in the cart that isn't one of the match's
// lines.
type SentLineResponse struct {
	IngredientKey  string          `json:"ingredientKey"`
	IngredientID   *string         `json:"ingredientId"`
	Name           string          `json:"name"`
	Category       string          `json:"category"`
	Product        ProductResponse `json:"product"`
	SentPackages   int             `json:"sentPackages"`
	RemovePackages int             `json:"removePackages"`
	Reason         SentReason      `json:"reason"`
	Text           string          `json:"text"`
}

// CartStateResponse is what the week's current handoff put in the cart.
type CartStateResponse struct {
	HandoffID string             `json:"handoffId"`
	SentAt    time.Time          `json:"sentAt"`
	Other     []SentLineResponse `json:"other"`
}

// SendAgainRequest is the body of POST .../handoffs/send-again.
type SendAgainRequest struct {
	IngredientKey string `json:"ingredientKey"`
}

// SearchTermsResponse is the search DinnerOS suggests for a grocery line.
// DinnerOS has no product search API (docs/shopping-providers.md), so these
// are words for the member to search with, not results.
type SearchTermsResponse struct {
	// Query is what to search for.
	Query string `json:"query"`
	// Qualifiers are the words added ahead of the ingredient name.
	Qualifiers []string `json:"qualifiers"`
	// Avoid are wrong-form products to skip. DinnerOS cannot filter them
	// out itself without a search API, so the app shows them as a hint.
	Avoid []string `json:"avoid"`
	// Why explains the bias in one sentence, or "" when none was applied.
	Why string `json:"why"`
}

// ExcludedResponse is a grocery line left out of the cart links.
type ExcludedResponse struct {
	IngredientKey string           `json:"ingredientKey"`
	IngredientID  *string          `json:"ingredientId"`
	Name          string           `json:"name"`
	Category      string           `json:"category"`
	Amounts       []AmountResponse `json:"amounts"`
	QuantityText  string           `json:"quantityText"`
	Unquantified  bool             `json:"unquantified"`
	GroceryStatus *grocery.Status  `json:"groceryStatus"`
	Reason        ExclusionReason  `json:"reason"`
	Text          string           `json:"text"`
	// SearchTerms is what to search for when choosing a product for this
	// line, which is what the "no_product" rows need.
	SearchTerms SearchTermsResponse `json:"searchTerms"`
	// Recipes and Shares are the meals the line is for, as on a line.
	Recipes []RecipeRefResponse             `json:"recipes"`
	Shares  []planning.GroceryShareResponse `json:"shares"`
	// AlsoCalled is as on a line.
	AlsoCalled []planning.AlsoCalledResponse `json:"alsoCalled"`
	// SkipScope is week, always, or recipe on a skipped line, and absent
	// otherwise. A recipe-scoped line holds only the left-out meals' part;
	// the same ingredient can also be a line for other meals.
	SkipScope grocery.SkipScope `json:"skipScope,omitempty"`
	// ProductChoices is as on a line.
	ProductChoices ProductChoicesResponse `json:"productChoices"`
	// NeedsDecision is true for product_gone and product_unverified: no
	// hand-off is made until the member re-chooses the product or decides.
	NeedsDecision bool `json:"needsDecision"`
	// Product and Check are the saved product and its check on a line
	// excluded because of that check (product_gone, product_unverified,
	// left_out_gone, left_out_unverified), else absent.
	Product *ProductResponse   `json:"product,omitempty"`
	Check   *LineCheckResponse `json:"check,omitempty"`
	// Added is as on a line.
	Added bool `json:"added"`
}

// CartLinkResponse is one handoff URL.
type CartLinkResponse struct {
	URL       string   `json:"url"`
	LineIDs   []string `json:"lineIds"`
	ItemCount int      `json:"itemCount"`
}

// ProposalResponse is returned by POST .../match.
type ProposalResponse struct {
	Provider         providers.Key         `json:"provider"`
	Week             string                `json:"week"`
	StoreID          *string               `json:"storeId"`
	Lines            []HandoffLineResponse `json:"lines"`
	Excluded         []ExcludedResponse    `json:"excluded"`
	CartLinks        []CartLinkResponse    `json:"cartLinks"`
	AffiliateTracked bool                  `json:"affiliateTracked"`
	// AffiliateDisclosure is shown next to the button when the links are
	// tracked; empty when they aren't.
	AffiliateDisclosure string `json:"affiliateDisclosure,omitempty"`
	// Cart is set on a match when the week has a current handoff; null
	// otherwise, and always on a stored handoff.
	Cart *CartStateResponse `json:"cart"`
	// Meals are the week's planned recipes in plan order; every line's and
	// excluded line's shares name one of them. Empty on a stored handoff.
	Meals []planning.GroceryMealResponse `json:"meals"`
	// NeedsDecision counts the excluded lines that block a hand-off.
	NeedsDecision int `json:"needsDecision"`
}

// HandoffResponse is a stored handoff.
type HandoffResponse struct {
	ID string `json:"id"`
	ProposalResponse
	Status HandoffStatus `json:"status"`
	// Active is true while it is the week's current handoff.
	Active       bool         `json:"active"`
	ClosedAt     *time.Time   `json:"closedAt"`
	ClosedReason *CloseReason `json:"closedReason"`
	CreatedBy    string       `json:"createdBy"`
	CreatedAt    time.Time    `json:"createdAt"`
	UpdatedAt    time.Time    `json:"updatedAt"`
}

// HandoffListResponse is returned by GET .../shopping/handoffs.
type HandoffListResponse struct {
	Items []HandoffResponse `json:"items"`
}

// ConfirmLineRequest is one ordered line.
type ConfirmLineRequest struct {
	LineID   string `json:"lineId"`
	Packages int    `json:"packages"`
	// PriceCents is optional: what the line cost in all, in US cents.
	PriceCents *int64 `json:"priceCents"`
}

// LinePriceRequest is one line of POST .../handoffs/{handoffId}/prices.
type LinePriceRequest struct {
	LineID string `json:"lineId"`
	// PriceCents is required; null clears the line's price.
	PriceCents httpx.Optional[int64] `json:"priceCents"`
}

// SetPricesRequest is the body of POST .../handoffs/{handoffId}/prices.
type SetPricesRequest struct {
	Lines []LinePriceRequest `json:"lines"`
}

// SetWeekSpendRequest is the body of PUT .../shopping/weeks/{week}/spend.
type SetWeekSpendRequest struct {
	// OrderTotalCents is required; null clears it.
	OrderTotalCents httpx.Optional[int64] `json:"orderTotalCents"`
}

// MealKitResponse is the household's meal kit baseline.
type MealKitResponse struct {
	WeeklyCents  int64 `json:"weeklyCents"`
	Meals        int   `json:"meals"`
	PerMealCents int64 `json:"perMealCents"`
}

// CostItemResponse is one bought item in a week's cost.
type CostItemResponse struct {
	HandoffID     string         `json:"handoffId"`
	LineID        string         `json:"lineId"`
	IngredientKey string         `json:"ingredientKey"`
	Name          string         `json:"name"`
	PriceCents    *int64         `json:"priceCents"`
	UsedCents     *int64         `json:"usedCents"`
	StockedCents  *int64         `json:"stockedCents"`
	Pantry        PantryTracking `json:"pantry"`
	Usage         ItemUsage      `json:"usage"`
}

// WeekCostResponse is returned by GET .../shopping/weeks/{week}/cost and PUT
// .../spend. Money is integer US cents.
type WeekCostResponse struct {
	Week                  string             `json:"week"`
	Currency              string             `json:"currency"`
	OrderTotalCents       *int64             `json:"orderTotalCents"`
	SpentCents            *int64             `json:"spentCents"`
	SpentSource           *string            `json:"spentSource"`
	ItemsBought           int                `json:"itemsBought"`
	ItemsPriced           int                `json:"itemsPriced"`
	UsedCents             *int64             `json:"usedCents"`
	StockedCents          *int64             `json:"stockedCents"`
	EarlierStockUsedCents int64              `json:"earlierStockUsedCents"`
	FeesAndUnpricedCents  int64              `json:"feesAndUnpricedCents"`
	Meals                 int                `json:"meals"`
	CostPerMealCents      *int64             `json:"costPerMealCents"`
	MealKit               *MealKitResponse   `json:"mealKit"`
	SavedCents            *int64             `json:"savedCents"`
	Partial               bool               `json:"partial"`
	Summary               string             `json:"summary"`
	Items                 []CostItemResponse `json:"items"`
}

// WeekSavingsSummaryResponse is one week in the savings history.
type WeekSavingsSummaryResponse struct {
	Week             string `json:"week"`
	SpentCents       *int64 `json:"spentCents"`
	UsedCents        *int64 `json:"usedCents"`
	StockedCents     *int64 `json:"stockedCents"`
	Meals            int    `json:"meals"`
	CostPerMealCents *int64 `json:"costPerMealCents"`
	SavedCents       *int64 `json:"savedCents"`
	ItemsBought      int    `json:"itemsBought"`
	ItemsPriced      int    `json:"itemsPriced"`
}

// SavingsResponse is returned by GET .../shopping/savings.
type SavingsResponse struct {
	Weeks           []WeekSavingsSummaryResponse `json:"weeks"`
	TotalSavedCents *int64                       `json:"totalSavedCents"`
	WeeksCounted    int                          `json:"weeksCounted"`
	MealKit         *MealKitResponse             `json:"mealKit"`
}

// ConfirmRequest is the body of POST .../handoffs/{handoffId}/confirm.
type ConfirmRequest struct {
	All      bool                 `json:"all"`
	Lines    []ConfirmLineRequest `json:"lines"`
	SkipRest bool                 `json:"skipRest"`
}

// ConfirmedPurchaseResponse is the pantry purchase for one line.
type ConfirmedPurchaseResponse struct {
	LineID        string                    `json:"lineId"`
	IngredientKey string                    `json:"ingredientKey"`
	Created       bool                      `json:"created"`
	Purchase      pantry.PurchaseResponse   `json:"purchase"`
	Item          pantry.PantryItemResponse `json:"item"`
}

// ConfirmResponse is returned by POST .../confirm.
type ConfirmResponse struct {
	Handoff   HandoffResponse             `json:"handoff"`
	Purchases []ConfirmedPurchaseResponse `json:"purchases"`
}

// StoreCatalogItemResponse is one store in the catalog, with the demand
// behind it.
type StoreCatalogItemResponse struct {
	Key  string    `json:"key"`
	Name string    `json:"name"`
	Kind StoreKind `json:"kind"`
	// Status is what docs/shopping-providers.md concluded, not live data.
	Status StoreStatus `json:"status"`
	// Aliases are the other spellings the search matches.
	Aliases []string `json:"aliases"`
	// Note summarizes the research, or is null when there is none.
	Note *string `json:"note"`
	// RequestedByHousehold is whether the caller's household already asked.
	RequestedByHousehold bool `json:"requestedByHousehold"`
	// Requests counts the households that asked, across all of DinnerOS.
	Requests int `json:"requests"`
}

// StoreCatalogResponse is returned by GET /shopping/catalog.
type StoreCatalogResponse struct {
	Items []StoreCatalogItemResponse `json:"items"`
}

// StoreRequestRequest is the body of POST .../shopping/requests. Send key for
// a catalog store, or name for one the catalog doesn't list.
type StoreRequestRequest struct {
	Key  string `json:"key"`
	Name string `json:"name"`
	Note string `json:"note"`
	// Source is how the member found it: catalog, nearby, or typed.
	// Absent reads as catalog with a key and typed with a name.
	Source string `json:"source"`
	// Place is the store location picked from nearby results.
	Place *StorePlaceJSON `json:"place"`
}

// StorePlaceJSON is one store location.
type StorePlaceJSON struct {
	Name    string `json:"name"`
	Address string `json:"address"`
}

// StoreRequestResponse is one household's request for a store.
type StoreRequestResponse struct {
	ID     string      `json:"id"`
	Key    string      `json:"key"`
	Name   string      `json:"name"`
	Status StoreStatus `json:"status"`
	Note   *string     `json:"note"`
	// Custom is true for a typed name that matched no known store.
	Custom bool `json:"custom"`
	// Place is the location picked from nearby stores, or null.
	Place *StorePlaceJSON `json:"place"`
	// RequestedBy and RequestedAt are the first request for this store.
	RequestedBy string    `json:"requestedBy"`
	RequestedAt time.Time `json:"requestedAt"`
}

// StoreRequestEnvelope is returned by POST .../shopping/requests.
type StoreRequestEnvelope struct {
	Request StoreRequestResponse `json:"request"`
}

// StoreRequestListResponse is returned by GET .../shopping/requests.
type StoreRequestListResponse struct {
	Items []StoreRequestResponse `json:"items"`
}

func storeCatalogItemResponse(i CatalogItem) StoreCatalogItemResponse {
	aliases := i.Aliases
	if aliases == nil {
		aliases = []string{}
	}
	return StoreCatalogItemResponse{
		Key: i.Key, Name: i.Name, Kind: i.Kind, Status: i.Status, Aliases: aliases, Note: optionalString(i.Note),
		RequestedByHousehold: i.RequestedByHousehold, Requests: i.Requests,
	}
}

func storeRequestResponse(r StoreRequest) StoreRequestResponse {
	resp := StoreRequestResponse{
		ID: r.ID, Key: r.Key, Name: r.Name, Status: r.Status(), Note: optionalString(r.Note), Custom: r.Custom,
		RequestedBy: r.RequestedBy, RequestedAt: r.RequestedAt,
	}
	if r.Place != nil {
		resp.Place = &StorePlaceJSON{Name: r.Place.Name, Address: r.Place.Address}
	}
	return resp
}

func optionalString(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

func optionalTime(t time.Time) *time.Time {
	if t.IsZero() {
		return nil
	}
	return &t
}

func packageSizeResponse(s *PackageSize) *PackageSizeResponse {
	a := amountFromSize(s)
	if a == nil {
		return nil
	}
	return &PackageSizeResponse{Quantity: s.Quantity, QuantityValue: a.Quantity.Float64(), Unit: s.Unit, Text: providers.AmountText(*a)}
}

func (v *responseView) providerURL(key providers.Key, productID string) string {
	if p, ok := v.provider(key); ok {
		return p.ProductURL(productID)
	}
	return ""
}

func (v *responseView) providerName(key providers.Key) string {
	if p, ok := v.provider(key); ok {
		return p.Name()
	}
	return string(key)
}

// responseView renders responses for one request's household, so a Kroger
// banner's name and links are that household's (decision 652).
type responseView struct {
	h           *Handler
	ctx         context.Context
	householdID string
	resolved    map[providers.Key]providers.GroceryProvider
}

// view returns the response view for r's household.
func (h *Handler) view(r *http.Request) *responseView {
	actor, _ := households.MembershipFromContext(r.Context())
	return &responseView{h: h, ctx: r.Context(), householdID: actor.HouseholdID}
}

// provider is the enabled provider named key as the household sees it,
// resolved once per request.
func (v *responseView) provider(key providers.Key) (providers.GroceryProvider, bool) {
	if p, ok := v.resolved[key]; ok {
		return p, true
	}
	p, err := v.h.opts.Service.ProviderFor(v.ctx, v.householdID, string(key))
	if err != nil {
		return nil, false
	}
	if v.resolved == nil {
		v.resolved = map[providers.Key]providers.GroceryProvider{}
	}
	v.resolved[key] = p
	return p, true
}

func (v *responseView) preferenceResponse(p Preference) PreferenceResponse {
	resp := PreferenceResponse{
		ID: p.ID, Provider: p.Provider, IngredientKey: p.IngredientKey, IngredientID: optionalString(catalogID(p.IngredientKey)),
		IngredientName: p.IngredientName, ProductID: p.ProductID, ProductURL: v.providerURL(p.Provider, p.ProductID),
		DisplayName: p.DisplayName, PackageSize: packageSizeResponse(p.PackageSize), Coverage: p.Coverage,
		PriceCents: p.PriceCents, PriceUpdatedAt: optionalTime(p.PriceUpdatedAt), NeedsRechoosing: p.NeedsRechoosing(), ChangeRequested: p.WantsChange(), ChangeNote: p.ChangeNote(),
		CreatedBy: p.CreatedBy, CreatedAt: p.CreatedAt, UpdatedBy: p.UpdatedBy, UpdatedAt: p.UpdatedAt,
	}
	if p.PriceCents != nil && p.PriceSource != "" {
		source := p.PriceSource
		resp.PriceSource = &source
	}
	if _, recipeID := splitRecipeKey(p.IngredientKey); recipeID != "" {
		resp.RecipeID, resp.RecipeName = &recipeID, optionalString(p.RecipeName)
		if p.RecipeName != "" {
			resp.Note = optionalString("Just for " + p.RecipeName)
		}
	}
	if c := p.CurrentCheck(); c != nil {
		resp.Check = &ProductCheckResponse{Status: c.Status, CheckedAt: c.CheckedAt, Name: optionalString(c.Name), PriceCents: c.PriceCents}
	}
	return resp
}

func lineCheckResponse(c *LineCheck) *LineCheckResponse {
	if c == nil {
		return nil
	}
	resp := &LineCheckResponse{Status: c.Status, CheckedAt: c.CheckedAt, Saved: c.Saved}
	if c.Decision != "" {
		decision := c.Decision
		resp.Decision = &decision
	}
	return resp
}

// amounts renders amounts as the grocery list does: "1 ½ cups", "2 cloves",
// "3" for counts.
func amounts(list []Amount) ([]AmountResponse, string) {
	out := make([]AmountResponse, 0, len(list))
	texts := make([]string, 0, len(list))
	for _, a := range list {
		q, err1 := ingredients.ParseQuantity(a.Quantity)
		u, err2 := ingredients.LookupUnit(a.Unit)
		if err1 != nil || err2 != nil {
			continue
		}
		text := q.Format()
		if label := u.Label(q); label != "" {
			text += " " + label
		}
		// "⅓ cup" of milk, not "16 tsp" (Hark's build 121 review).
		if spoons, ok := ingredients.KitchenSpoons(q, u.Code); ok {
			text = spoons
		}
		texts = append(texts, text)
		out = append(out, AmountResponse{Quantity: a.Quantity, QuantityValue: q.Float64(), Unit: a.Unit, Text: text})
	}
	return out, strings.Join(texts, " + ")
}

// kitchenText is a stored amount as a person says what's at home, or "" when
// it can't be read.
func kitchenText(a Amount) string {
	q, err1 := ingredients.ParseQuantity(a.Quantity)
	u, err2 := ingredients.LookupUnit(a.Unit)
	if err1 != nil || err2 != nil {
		return ""
	}
	return ingredients.KitchenAmountText(q, u)
}

// haveText says what's at home when the pantry has some but not enough:
// "You have 12 oz of the 20 oz needed." Empty otherwise.
func haveText(s LineSource) string {
	if s.Unsure {
		return planning.UnsureText
	}
	if s.OnHand == nil || s.Needed == nil {
		return ""
	}
	have := kitchenText(*s.OnHand)
	_, need := amounts([]Amount{*s.Needed})
	if have == "" || need == "" {
		return ""
	}
	// What's at home reads as a kitchen amount, "6 oz" not "6.08 oz" (Hark's
	// build 123 review), unless rounding makes it read as all that's needed.
	if have == need {
		_, have = amounts([]Amount{*s.OnHand})
	}
	// No-break spaces keep "10 oz" on one line when the row wraps.
	keep := strings.NewReplacer(" ", "\u00a0")
	return "You have " + keep.Replace(have) + " of the " + keep.Replace(need) + " needed."
}

// joinNote puts a note after an amount: "1 cup. Your sour cream expired.",
// or the note alone when there's no amount.
func joinNote(amount, note string) string {
	if amount == "" {
		return note
	}
	return amount + ". " + note
}

// packagesText is the count to buy: "1 × 16 oz", or "2 packages" when the
// size is unknown.
func packagesText(packages int, size *ingredients.Amount) string {
	if size != nil && !size.Quantity.IsZero() {
		return fmt.Sprintf("%d × %s", packages, providers.AmountText(*size))
	}
	if packages == 1 {
		return "1 package"
	}
	return fmt.Sprintf("%d packages", packages)
}

// searchTermsResponse renders the search suggested for a line. The slices
// are never null, so clients can render them without a nil check.
func searchTermsResponse(name, category string) SearchTermsResponse {
	t := SearchTermsFor(name, category)
	return SearchTermsResponse{
		Query:      t.Query,
		Qualifiers: append([]string{}, t.Qualifiers...),
		Avoid:      append([]string{}, t.Avoid...),
		Why:        t.Why,
	}
}

func (v *responseView) lineResponse(provider providers.Key, l HandoffLine, stored bool) HandoffLineResponse {
	resp := HandoffLineResponse{
		ID: l.ID, IngredientKey: l.IngredientKey, IngredientID: optionalString(l.IngredientID()), Name: l.Name, Category: l.Category,
		Unquantified: l.Unquantified, GroceryStatus: l.GroceryStatus,
		Product: ProductResponse{
			ProductID: l.ProductID, DisplayName: l.ProductName, ProductURL: v.providerURL(provider, l.ProductID), PackageSize: packageSizeResponse(l.PackageSize),
			ChangeRequested: l.ChangeRequested, ChangeNote: l.ChangeNote,
		},
		ComputedPackages: l.ComputedPackages, Packages: l.Packages, PackagesOverridden: l.Packages != l.ComputedPackages,
		Check: lineCheckResponse(l.Check), Added: l.Added,
	}
	resp.Amounts, resp.QuantityText = amounts(l.Amounts)
	count, size := l.PackageCount(), amountFromSize(l.PackageSize)
	count.Packages = l.Packages
	resp.CoverageText = providers.CoverageText(count, size)
	if l.ExpiredNote != "" {
		// "1 × 8 oz covers 1 cup. Your sour cream expired."
		resp.CoverageText = strings.TrimSuffix(resp.CoverageText, ".") + ". " + l.ExpiredNote
	} else if have := haveText(l.LineSource); have != "" {
		// "1 × 16 oz covers 8 oz" reads as buying 8 oz; say what's at home.
		resp.CoverageText = packagesText(l.Packages, size) + ". " + have
	}
	resp.Coverage, resp.CoversWeek = l.Coverage, count.CoversWeek
	resp.SearchTerms = searchTermsResponse(l.Name, l.Category)
	resp.PriceCents = l.PriceCents
	if l.Pantry != "" {
		tracking := l.Pantry
		resp.Pantry = &tracking
	}
	resp.Recipes = recipeRefs(l.Recipes)
	resp.Shares = planning.GroceryShares(l.Shares)
	resp.AlsoCalled = planning.AlsoCalled(l.AlsoCalled)
	resp.ProductChoices = productChoicesResponse(l.LineSource)
	if l.Reason != "" {
		reason := l.Reason
		count.Reason = reason
		resp.CheckAmount, resp.Reason, resp.ReasonText = true, &reason, optionalString(providers.ReasonText(count, size))
	}
	if stored {
		c := &ConfirmationResponse{Status: l.Status, PurchaseID: optionalString(l.PurchaseID), ConfirmedBy: optionalString(l.ConfirmedBy),
			ConfirmedAt: optionalTime(l.ConfirmedAt), SkippedBy: optionalString(l.SkippedBy), SkippedAt: optionalTime(l.SkippedAt)}
		if l.Status == LineConfirmed {
			packages := l.ConfirmedPackages
			c.Packages = &packages
		}
		resp.Confirmation = c
	}
	if l.Cart != nil {
		resp.Cart = &LineCartResponse{SentPackages: l.Cart.SentPackages, AddPackages: l.Cart.AddPackages, RemovePackages: l.Cart.RemovePackages}
	}
	return resp
}

func recipeRefs(refs []RecipeRef) []RecipeRefResponse {
	out := make([]RecipeRefResponse, 0, len(refs))
	for _, r := range refs {
		out = append(out, RecipeRefResponse(r))
	}
	return out
}

// skippedText says why a skipped line isn't bought, in the grocery list's
// words.
func skippedText(e Excluded) string {
	switch e.SkipScope {
	case grocery.SkipAlways:
		return "Never buying this"
	case grocery.SkipThisWeek:
		if e.SkipHave {
			return "Already have"
		}
		return "Skipped this week"
	case grocery.SkipRecipe:
		names := make([]string, 0, len(e.Recipes))
		for _, r := range e.Recipes {
			names = append(names, r.Name)
		}
		if len(names) > 0 {
			return "Skipped in " + strings.Join(names, ", ")
		}
	}
	return "Skipped"
}

func (v *responseView) sentText(provider providers.Key, l SentLine) string {
	name := v.providerName(provider)
	switch {
	case l.RemovePackages > 0 && l.Reason == SentProductChanged:
		return fmt.Sprintf("Replaced by another product. Remove %d in the %s app.", l.RemovePackages, name)
	case l.RemovePackages > 0:
		return fmt.Sprintf("No longer on the list. Remove %d in the %s app.", l.RemovePackages, name)
	}
	return fmt.Sprintf("In %s cart · %d", name, l.SentPackages)
}

func (v *responseView) exclusionText(provider providers.Key, reason ExclusionReason) string {
	switch reason {
	case ExcludedInPantry:
		return "In your pantry"
	case ExcludedPantryHint:
		// Not in the pantry at all: the recipe calls it a staple most
		// kitchens keep, which is all this knows.
		return "Usually on hand"
	case ExcludedInFreezer:
		return "Grab from the freezer"
	case ExcludedHouseMade:
		return "House-made batch in pantry"
	case ExcludedCheckedOff:
		return "Already checked off"
	case ExcludedByMember:
		return "Skipped"
	case ExcludedNotSelected:
		return "Not selected"
	case ExcludedNoProduct:
		return "Choose a " + v.providerName(provider) + " product"
	case ExcludedNotOnList:
		return "No longer on this week’s list"
	case ExcludedOrdered:
		return "Ordered this week"
	case ExcludedProductGone:
		return "No longer on " + v.providerName(provider) + ". Choose another or skip it."
	case ExcludedProductUnverified:
		return "Couldn’t check it on " + v.providerName(provider) + "."
	case ExcludedLeftOutGone:
		return "Skipped. No longer on " + v.providerName(provider) + "."
	case ExcludedLeftOutUnverified:
		return "Skipped. Couldn’t check it on " + v.providerName(provider) + "."
	}
	return ""
}

func (v *responseView) proposalResponse(p Proposal, stored bool) ProposalResponse {
	resp := ProposalResponse{
		Provider: p.Provider, Week: p.Week, StoreID: optionalString(p.StoreID), AffiliateTracked: p.AffiliateTracked,
		AffiliateDisclosure: affiliateDisclosure(p.AffiliateTracked),
		Lines:               make([]HandoffLineResponse, 0, len(p.Lines)),
		Excluded:            make([]ExcludedResponse, 0, len(p.Excluded)),
		CartLinks:           make([]CartLinkResponse, 0, len(p.Links)),
		Meals:               planning.GroceryMeals(p.Meals),
		NeedsDecision:       len(p.NeedsDecision()),
	}
	for _, l := range p.Lines {
		resp.Lines = append(resp.Lines, v.lineResponse(p.Provider, l, stored))
	}
	for _, e := range p.Excluded {
		er := ExcludedResponse{
			IngredientKey: e.IngredientKey, IngredientID: optionalString(e.IngredientID()), Name: e.Name, Category: e.Category,
			Unquantified: e.Unquantified, Reason: e.Reason, Text: v.exclusionText(p.Provider, e.Reason),
			SearchTerms: searchTermsResponse(e.Name, e.Category),
			Recipes:     recipeRefs(e.Recipes), Shares: planning.GroceryShares(e.Shares), SkipScope: e.SkipScope,
			AlsoCalled: planning.AlsoCalled(e.AlsoCalled),
			Added:      e.Added,
		}
		if e.Reason == ExcludedSkipped {
			er.Text = skippedText(e)
		}
		er.NeedsDecision = e.Reason.NeedsDecision()
		er.ProductChoices = productChoicesResponse(e.LineSource)
		if e.ProductID != "" {
			er.Product = &ProductResponse{ProductID: e.ProductID, DisplayName: e.ProductName, ProductURL: v.providerURL(p.Provider, e.ProductID)}
			er.Check = lineCheckResponse(e.Check)
		}
		er.Amounts, er.QuantityText = amounts(e.Amounts)
		if e.ExpiredNote != "" {
			// The whole amount is bought; the note says why.
			er.QuantityText = joinNote(er.QuantityText, e.ExpiredNote)
		} else if have := haveText(e.LineSource); have != "" {
			if e.Unsure && er.QuantityText != "" {
				// The amount still matters when nothing's known about what's at home.
				have = er.QuantityText + ". " + have
			}
			er.QuantityText = have
		}
		if e.GroceryStatus != "" {
			status := e.GroceryStatus
			er.GroceryStatus = &status
		}
		resp.Excluded = append(resp.Excluded, er)
	}
	for _, l := range p.Links {
		resp.CartLinks = append(resp.CartLinks, CartLinkResponse{URL: l.URL, LineIDs: append([]string{}, l.LineIDs...), ItemCount: l.ItemCount})
	}
	if p.Cart != nil {
		cart := &CartStateResponse{HandoffID: p.Cart.HandoffID, SentAt: p.Cart.SentAt, Other: make([]SentLineResponse, 0, len(p.Cart.Other))}
		for _, l := range p.Cart.Other {
			cart.Other = append(cart.Other, SentLineResponse{
				IngredientKey: l.IngredientKey, IngredientID: optionalString(l.IngredientID()), Name: l.Name, Category: l.Category,
				Product: ProductResponse{
					ProductID: l.ProductID, DisplayName: l.ProductName, ProductURL: v.providerURL(p.Provider, l.ProductID),
					PackageSize: packageSizeResponse(l.PackageSize),
				},
				SentPackages: l.SentPackages, RemovePackages: l.RemovePackages, Reason: l.Reason, Text: v.sentText(p.Provider, l),
			})
		}
		resp.Cart = cart
	}
	return resp
}

func (v *responseView) handoffResponse(ho Handoff) HandoffResponse {
	resp := HandoffResponse{
		ID: ho.ID, ProposalResponse: v.proposalResponse(ho.Proposal, true), Status: ho.Status(),
		Active: ho.Active, ClosedAt: optionalTime(ho.ClosedAt),
		CreatedBy: ho.CreatedBy, CreatedAt: ho.CreatedAt, UpdatedAt: ho.UpdatedAt,
	}
	if ho.ClosedReason != "" {
		reason := ho.ClosedReason
		resp.ClosedReason = &reason
	}
	return resp
}

func (req MatchRequest) input() MatchInput {
	in := MatchInput{CheckedOffKeys: req.CheckedOffKeys, ExcludeKeys: req.ExcludeKeys}
	for _, c := range req.ProductChecks {
		in.Checks = append(in.Checks, ProductCheckReport(c))
	}
	if req.Lines != nil {
		in.Lines = make([]LineSelection, 0, len(req.Lines))
		for _, l := range req.Lines {
			in.Lines = append(in.Lines, LineSelection(l))
		}
	}
	return in
}

// --- Handlers -----------------------------------------------------------------

// AffiliateDisclosureText tells a member, next to the button, that a store
// link may earn DinnerOS a commission (the FTC's clear-and-close disclosure,
// and Walmart's and Instacart's affiliate terms). It lives here so the words
// can change without an app update.
const AffiliateDisclosureText = "DinnerOS may earn a commission when you buy through this link. Your price stays the same."

func affiliateDisclosure(tracked bool) string {
	if !tracked {
		return ""
	}
	return AffiliateDisclosureText
}

func (h *Handler) listProviders(w http.ResponseWriter, _ *http.Request) {
	resp := ProviderListResponse{Items: []ProviderResponse{}}
	for _, p := range h.opts.Service.Providers() {
		c := providers.CapabilitiesOf(p)
		item := ProviderResponse{
			Key: p.Key(), Name: p.Name(), AffiliateTracked: p.AffiliateTracked(),
			AffiliateDisclosure: affiliateDisclosure(p.AffiliateTracked()),
			Capabilities:        CapabilitiesResponse(c),
		}
		if b, ok := p.(bannerLister); ok && len(b.Banners()) > 1 {
			item.Name = "Kroger"
			for _, banner := range b.Banners() {
				item.Banners = append(item.Banners, banner.Name)
			}
		}
		resp.Items = append(resp.Items, item)
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (v *responseView) settingsResponse(s Settings) SettingsResponse {
	resp := SettingsResponse{
		StoreID: optionalString(s.StoreID), StoreName: optionalString(s.StoreName), Banner: optionalString(s.Banner),
		UpdatedBy: optionalString(s.UpdatedBy), UpdatedAt: optionalTime(s.UpdatedAt),
	}
	if s.Provider != "" {
		p := s.Provider
		resp.Provider = &p
		if provider, ok := v.provider(s.Provider); ok {
			resp.ProviderName = optionalString(provider.Name())
		}
	}
	resp.Stores = make([]StoreChoiceResponse, 0, len(s.Stores))
	for _, c := range s.Stores {
		item := StoreChoiceResponse{
			Provider: c.Provider, ProviderName: string(c.Provider), StoreID: optionalString(c.StoreID),
			StoreName: optionalString(c.StoreName), Banner: optionalString(c.Banner), IsDefault: c.Provider == s.Provider,
		}
		if provider, ok := v.provider(c.Provider); ok {
			item.ProviderName = provider.Name()
		}
		resp.Stores = append(resp.Stores, item)
	}
	resp.Trips = make([]TripStoreResponse, 0, len(s.Trips))
	for _, t := range s.Trips {
		resp.Trips = append(resp.Trips, TripStoreResponse(t))
	}
	return resp
}

func (h *Handler) getSettings(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	s, err := h.opts.Service.Settings(r.Context(), actor.HouseholdID)
	if err != nil {
		h.writeError(w, r, "get shopping settings failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).settingsResponse(s))
}

func (h *Handler) putSettings(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req UpdateSettingsRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	storeID := ""
	if req.StoreID != nil {
		if strings.TrimSpace(*req.StoreID) == "" {
			h.writeError(w, r, "", invalid("storeId must be a store number, or null for none"))
			return
		}
		storeID = *req.StoreID
	}
	makeDefault := req.MakeDefault == nil || *req.MakeDefault
	s, err := h.opts.Service.UpdateStore(r.Context(), actor, req.Provider, storeID, req.StoreName, makeDefault)
	if err != nil {
		h.writeError(w, r, "update shopping settings failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).settingsResponse(s))
}

func (h *Handler) putDefaultStore(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req StoreProviderRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if req.Provider == nil || strings.TrimSpace(*req.Provider) == "" {
		h.writeError(w, r, "", invalid("provider is required"))
		return
	}
	s, err := h.opts.Service.SetDefaultStore(r.Context(), actor, *req.Provider)
	if err != nil {
		h.writeError(w, r, "set default store failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).settingsResponse(s))
}

func (h *Handler) deleteStore(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	s, err := h.opts.Service.RemoveStore(r.Context(), actor, chi.URLParam(r, "provider"))
	if err != nil {
		h.writeError(w, r, "remove store failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).settingsResponse(s))
}

func (h *Handler) putTripStore(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req StoreProviderRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	provider := ""
	if req.Provider != nil {
		provider = strings.TrimSpace(*req.Provider)
	}
	s, err := h.opts.Service.SetTripStore(r.Context(), actor, chi.URLParam(r, "week"), provider)
	if err != nil {
		h.writeError(w, r, "set trip store failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).settingsResponse(s))
}

func (h *Handler) listPreferences(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	prefs, err := h.opts.Service.ListPreferences(r.Context(), actor.HouseholdID, chi.URLParam(r, "provider"))
	if err != nil {
		h.writeError(w, r, "list saved products failed", err)
		return
	}
	resp := PreferenceListResponse{Items: make([]PreferenceResponse, 0, len(prefs))}
	view := h.view(r)
	for _, p := range prefs {
		resp.Items = append(resp.Items, view.preferenceResponse(p))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

// ingredientKeyParam reads the {ingredientKey} path segment, which clients
// percent-encode ("name:red%20onion").
func ingredientKeyParam(r *http.Request) string {
	raw := chi.URLParam(r, "ingredientKey")
	if key, err := url.PathUnescape(raw); err == nil {
		return key
	}
	return raw
}

func (h *Handler) getPreference(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	p, err := h.opts.Service.GetPreference(r.Context(), actor.HouseholdID, chi.URLParam(r, "provider"), ingredientKeyParam(r))
	if err != nil {
		h.writeError(w, r, "get saved product failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).preferenceResponse(p))
}

func (h *Handler) putPreference(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req PreferenceRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	in := PreferenceInput{
		ProductURL: req.ProductURL, ProductID: req.ProductID, DisplayName: req.DisplayName,
		IngredientName: req.IngredientName, RecipeName: req.RecipeName, EveryRecipe: req.EveryRecipe, Coverage: req.Coverage,
		SetPrice: req.PriceCents.Set, PriceCents: req.PriceCents.Value,
	}
	if req.PackageSize != nil {
		in.PackageSize = &PackageSize{Quantity: req.PackageSize.Quantity, Unit: req.PackageSize.Unit}
	}
	p, created, err := h.opts.Service.PutPreference(r.Context(), actor, chi.URLParam(r, "provider"), ingredientKeyParam(r), in)
	if err != nil {
		h.writeError(w, r, "save product failed", err)
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, h.view(r).preferenceResponse(p))
}

func (h *Handler) deletePreference(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	if err := h.opts.Service.DeletePreference(r.Context(), actor, chi.URLParam(r, "provider"), ingredientKeyParam(r)); err != nil {
		h.writeError(w, r, "delete saved product failed", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// ChangeRequestRequest is the optional body of PUT
// .../preferences/{ingredientKey}/change-request.
type ChangeRequestRequest struct {
	// Note is what the member wants instead ("Get lo mein noodles").
	Note string `json:"note"`
}

func (h *Handler) flagPreference(flagged bool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		actor, _ := households.MembershipFromContext(r.Context())
		var req ChangeRequestRequest
		// An app from before notes sends no body.
		if flagged && r.ContentLength != 0 && !httpx.DecodeJSON(w, r, &req) {
			return
		}
		p, err := h.opts.Service.SetChangeRequest(r.Context(), actor, chi.URLParam(r, "provider"), ingredientKeyParam(r), flagged, req.Note)
		if err != nil {
			h.writeError(w, r, "flag saved product failed", err)
			return
		}
		httpx.WriteJSON(w, http.StatusOK, h.view(r).preferenceResponse(p))
	}
}

func (h *Handler) match(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req MatchRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	p, err := h.opts.Service.Match(r.Context(), actor.HouseholdID, chi.URLParam(r, "week"), chi.URLParam(r, "provider"), req.input())
	if err != nil {
		h.writeError(w, r, "match grocery list failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).proposalResponse(p, false))
}

func (h *Handler) createHandoff(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req MatchRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	ho, created, err := h.opts.Service.CreateHandoff(r.Context(), actor, chi.URLParam(r, "week"), chi.URLParam(r, "provider"), req.input())
	if err != nil {
		h.writeError(w, r, "create shopping handoff failed", err)
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, h.view(r).handoffResponse(ho))
}

func (h *Handler) startOver(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	if err := h.opts.Service.StartOver(r.Context(), actor, chi.URLParam(r, "week"), chi.URLParam(r, "provider")); err != nil {
		h.writeError(w, r, "start shopping handoff over failed", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (h *Handler) sendAgain(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req SendAgainRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if err := h.opts.Service.SendAgain(r.Context(), actor, chi.URLParam(r, "week"), chi.URLParam(r, "provider"), req.IngredientKey); err != nil {
		h.writeError(w, r, "send shopping line again failed", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (h *Handler) listHandoffs(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	q := r.URL.Query()
	f := HandoffFilter{Week: q.Get("week"), Status: HandoffStatus(q.Get("status"))}
	if raw := q.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 {
			h.writeError(w, r, "", invalid("limit must be between 1 and %d", MaxHandoffList))
			return
		}
		f.Limit = n
	}
	list, err := h.opts.Service.ListHandoffs(r.Context(), actor.HouseholdID, f)
	if err != nil {
		h.writeError(w, r, "list shopping handoffs failed", err)
		return
	}
	resp := HandoffListResponse{Items: make([]HandoffResponse, 0, len(list))}
	view := h.view(r)
	for _, ho := range list {
		resp.Items = append(resp.Items, view.handoffResponse(ho))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (h *Handler) getHandoff(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	ho, err := h.opts.Service.GetHandoff(r.Context(), actor.HouseholdID, chi.URLParam(r, "handoffId"))
	if err != nil {
		h.writeError(w, r, "get shopping handoff failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).handoffResponse(ho))
}

func (h *Handler) confirm(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req ConfirmRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	in := ConfirmInput{All: req.All, SkipRest: req.SkipRest}
	for _, l := range req.Lines {
		in.Lines = append(in.Lines, ConfirmLine(l))
	}
	res, err := h.opts.Service.Confirm(r.Context(), actor, chi.URLParam(r, "handoffId"), in)
	if err != nil {
		h.writeError(w, r, "confirm shopping order failed", err)
		return
	}
	resp := ConfirmResponse{Handoff: h.view(r).handoffResponse(res.Handoff), Purchases: make([]ConfirmedPurchaseResponse, 0, len(res.Purchases))}
	for _, p := range res.Purchases {
		pr := ConfirmedPurchaseResponse{LineID: p.LineID, Created: p.Created, Purchase: pantry.NewPurchaseResponse(p.Purchase)}
		if l, ok := res.Handoff.Line(p.LineID); ok {
			// The grocery list checks off the ingredient, whichever recipe
			// its product was for.
			pr.IngredientKey = baseIngredientKey(l.IngredientKey)
		}
		if h.opts.Pantry != nil {
			pr.Item = h.opts.Pantry.ItemResponse(r.Context(), p.Item)
		}
		resp.Purchases = append(resp.Purchases, pr)
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (h *Handler) setPrices(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req SetPricesRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	prices := make([]LinePrice, 0, len(req.Lines))
	for _, l := range req.Lines {
		if !l.PriceCents.Set {
			h.writeError(w, r, "", invalid("each line needs priceCents; send null to clear it"))
			return
		}
		prices = append(prices, LinePrice{LineID: l.LineID, PriceCents: l.PriceCents.Value})
	}
	ho, err := h.opts.Service.SetPrices(r.Context(), actor, chi.URLParam(r, "handoffId"), prices)
	if err != nil {
		h.writeError(w, r, "set shopping prices failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, h.view(r).handoffResponse(ho))
}

func mealKitResponse(kit *households.MealKit) *MealKitResponse {
	if kit == nil {
		return nil
	}
	return &MealKitResponse{WeeklyCents: kit.WeeklyCents, Meals: kit.Meals, PerMealCents: kit.PerMealCents()}
}

func weekCostResponse(c WeekCost) WeekCostResponse {
	resp := WeekCostResponse{
		Week: c.Week, Currency: "USD", OrderTotalCents: c.OrderTotalCents, SpentCents: c.SpentCents, SpentSource: optionalString(c.SpentSource),
		ItemsBought: c.ItemsBought, ItemsPriced: c.ItemsPriced, UsedCents: c.UsedCents, StockedCents: c.StockedCents,
		EarlierStockUsedCents: c.EarlierStockUsedCents, FeesAndUnpricedCents: c.FeesAndUnpricedCents, Meals: c.Meals,
		CostPerMealCents: c.CostPerMealCents, MealKit: mealKitResponse(c.MealKit), SavedCents: c.SavedCents,
		Partial: c.Partial(), Summary: c.Summary, Items: make([]CostItemResponse, 0, len(c.Items)),
	}
	for _, it := range c.Items {
		resp.Items = append(resp.Items, CostItemResponse(it))
	}
	return resp
}

func (h *Handler) getWeekCost(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	c, err := h.opts.Service.WeekCost(r.Context(), actor.HouseholdID, chi.URLParam(r, "week"))
	if err != nil {
		h.writeError(w, r, "get week cost failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, weekCostResponse(c))
}

func (h *Handler) setWeekSpend(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req SetWeekSpendRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if !req.OrderTotalCents.Set {
		h.writeError(w, r, "", invalid("orderTotalCents is required; send null to clear it"))
		return
	}
	week := chi.URLParam(r, "week")
	if err := h.opts.Service.SetWeekSpend(r.Context(), actor, week, req.OrderTotalCents.Value); err != nil {
		h.writeError(w, r, "set week spend failed", err)
		return
	}
	c, err := h.opts.Service.WeekCost(r.Context(), actor.HouseholdID, week)
	if err != nil {
		h.writeError(w, r, "get week cost failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, weekCostResponse(c))
}

func (h *Handler) getSavings(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	limit := 0
	if raw := r.URL.Query().Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > MaxSavingsWeeks {
			h.writeError(w, r, "", invalid("limit must be between 1 and %d", MaxSavingsWeeks))
			return
		}
		limit = n
	}
	s, err := h.opts.Service.Savings(r.Context(), actor.HouseholdID, limit)
	if err != nil {
		h.writeError(w, r, "get savings failed", err)
		return
	}
	resp := SavingsResponse{Weeks: make([]WeekSavingsSummaryResponse, 0, len(s.Weeks)), TotalSavedCents: s.TotalSavedCents,
		WeeksCounted: s.WeeksCounted, MealKit: mealKitResponse(s.MealKit)}
	for _, c := range s.Weeks {
		resp.Weeks = append(resp.Weeks, WeekSavingsSummaryResponse{
			Week: c.Week, SpentCents: c.SpentCents, UsedCents: c.UsedCents, StockedCents: c.StockedCents, Meals: c.Meals,
			CostPerMealCents: c.CostPerMealCents, SavedCents: c.SavedCents, ItemsBought: c.ItemsBought, ItemsPriced: c.ItemsPriced,
		})
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

// callerHousehold returns the household whose requests the catalog marks: the
// signed-in user's first household (oldest membership). The catalog is not
// household-scoped, so this is a best effort — "" when the user belongs to no
// household, no lister is configured, or the lookup fails.
func (h *Handler) callerHousehold(r *http.Request) string {
	userID, ok := auth.UserIDFromContext(r.Context())
	if !ok || h.opts.Households == nil {
		return ""
	}
	list, err := h.opts.Households.ListForUser(r.Context(), userID)
	if err != nil {
		h.logger.WarnContext(r.Context(), "list households for the store catalog failed", "error", err)
		return ""
	}
	if len(list) == 0 {
		return ""
	}
	return list[0].Membership.HouseholdID
}

func (h *Handler) storeCatalog(w http.ResponseWriter, r *http.Request) {
	items, err := h.opts.Service.StoreCatalog(r.Context(), h.callerHousehold(r), r.URL.Query().Get("q"))
	if err != nil {
		h.writeError(w, r, "list store catalog failed", err)
		return
	}
	resp := StoreCatalogResponse{Items: make([]StoreCatalogItemResponse, 0, len(items))}
	for _, i := range items {
		resp.Items = append(resp.Items, storeCatalogItemResponse(i))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

// StoreRequestTallyResponse is one store's demand across households.
type StoreRequestTallyResponse struct {
	Key        string      `json:"key"`
	Name       string      `json:"name"`
	Status     StoreStatus `json:"status"`
	InCatalog  bool        `json:"inCatalog"`
	Custom     bool        `json:"custom"`
	Households int         `json:"households"`
	// Sources counts how households found it: catalog, nearby, typed.
	Sources         map[string]int   `json:"sources"`
	Places          []StorePlaceJSON `json:"places"`
	Notes           []string         `json:"notes"`
	LastRequestedAt time.Time        `json:"lastRequestedAt"`
}

// StoreRequestSummaryResponse is returned by GET /shopping/requests/summary.
type StoreRequestSummaryResponse struct {
	Items []StoreRequestTallyResponse `json:"items"`
	// Households and Custom total the rows, for the report's header.
	Households int `json:"households"`
	Custom     int `json:"custom"`
}

// storeRequestSummary is the operator's report of what households asked
// for. Anyone else gets 403, which the app reads as "don't show it".
func (h *Handler) storeRequestSummary(w http.ResponseWriter, r *http.Request) {
	userID, _ := auth.UserIDFromContext(r.Context())
	if !slices.Contains(h.opts.Operators, userID) {
		httpx.WriteError(w, r, http.StatusForbidden, "forbidden", "Only the people who run DinnerOS can see this.")
		return
	}
	tallies, err := h.opts.Service.StoreRequestSummary(r.Context())
	if err != nil {
		h.writeError(w, r, "store request summary failed", err)
		return
	}
	resp := StoreRequestSummaryResponse{Items: make([]StoreRequestTallyResponse, 0, len(tallies))}
	for _, t := range tallies {
		_, inCatalog := CatalogEntryByKey(t.Key)
		item := StoreRequestTallyResponse{
			Key: t.Key, Name: t.Name, Status: t.Status(), InCatalog: inCatalog, Custom: t.Custom, Households: t.Households,
			Sources: t.Sources, Places: make([]StorePlaceJSON, 0, len(t.Places)), Notes: t.Notes, LastRequestedAt: t.LastRequestedAt,
		}
		if item.Notes == nil {
			item.Notes = []string{}
		}
		for _, p := range t.Places {
			item.Places = append(item.Places, StorePlaceJSON(p))
		}
		resp.Households += t.Households
		if t.Custom {
			resp.Custom++
		}
		resp.Items = append(resp.Items, item)
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (h *Handler) requestStore(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req StoreRequestRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	in := StoreRequestInput{Key: req.Key, Name: req.Name, Note: req.Note, Source: req.Source}
	if req.Place != nil {
		in.Place = &StorePlace{Name: req.Place.Name, Address: req.Place.Address}
	}
	saved, created, err := h.opts.Service.RequestStore(r.Context(), actor, in)
	if err != nil {
		h.writeError(w, r, "request store failed", err)
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, StoreRequestEnvelope{Request: storeRequestResponse(saved)})
}

func (h *Handler) listStoreRequests(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	list, err := h.opts.Service.ListStoreRequests(r.Context(), actor.HouseholdID)
	if err != nil {
		h.writeError(w, r, "list store requests failed", err)
		return
	}
	resp := StoreRequestListResponse{Items: make([]StoreRequestResponse, 0, len(list))}
	for _, req := range list {
		resp.Items = append(resp.Items, storeRequestResponse(req))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (h *Handler) deleteStoreRequest(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	if err := h.opts.Service.DeleteStoreRequest(r.Context(), actor, chi.URLParam(r, "requestId")); err != nil {
		h.writeError(w, r, "withdraw store request failed", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// writeError maps service errors to responses. msg is logged for unexpected
// errors only.
// OrderReminderResponse is a week's order state. Every field is derived on
// read except `ordered`, which a member sets.
type OrderReminderResponse struct {
	Week string `json:"week"`
	// OrderDay is null when the household hasn't picked one, which turns the
	// reminder off.
	OrderDay *string `json:"orderDay"`
	DueOn    *string `json:"dueOn"`
	Due      bool    `json:"due"`
	// Remind is what an app shows a reminder for: due and not yet ordered.
	Remind    bool       `json:"remind"`
	Ordered   bool       `json:"ordered"`
	OrderedBy *string    `json:"orderedBy"`
	OrderedAt *time.Time `json:"orderedAt"`
}

// SetWeekOrderedRequest is the body of PUT .../weeks/{week}/order.
type SetWeekOrderedRequest struct {
	// Ordered false takes the mark back, which brings the reminder back.
	Ordered bool `json:"ordered"`
}

// orderTextOrNil renders an empty string as JSON null.
func orderTextOrNil(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

func newOrderReminderResponse(r OrderReminder) OrderReminderResponse {
	resp := OrderReminderResponse{
		Week: r.Week, OrderDay: orderTextOrNil(r.OrderDay), DueOn: orderTextOrNil(r.DueOn),
		Due: r.Due, Remind: r.Remind, Ordered: r.Ordered, OrderedBy: orderTextOrNil(r.OrderedBy),
	}
	if !r.OrderedAt.IsZero() {
		at := r.OrderedAt.UTC()
		resp.OrderedAt = &at
	}
	return resp
}

func (h *Handler) getOrderReminder(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	reminder, err := h.opts.Service.OrderReminder(r.Context(), actor.HouseholdID, chi.URLParam(r, "week"))
	if err != nil {
		h.writeError(w, r, "get order reminder failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, newOrderReminderResponse(reminder))
}

func (h *Handler) setWeekOrdered(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req SetWeekOrderedRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	reminder, err := h.opts.Service.SetWeekOrdered(r.Context(), actor, chi.URLParam(r, "week"), req.Ordered)
	if err != nil {
		h.writeError(w, r, "set week ordered failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, newOrderReminderResponse(reminder))
}

func (h *Handler) writeError(w http.ResponseWriter, r *http.Request, msg string, err error) {
	var validation *ValidationError
	var providerValidation *providers.ValidationError
	var pantryValidation *pantry.ValidationError
	var decision *DecisionNeededError
	switch {
	case errors.Is(err, ErrNotConnected):
		httpx.WriteError(w, r, http.StatusConflict, "provider_not_connected", "Sign in to your store account first.")
	case errors.Is(err, ErrBadConnectState):
		httpx.WriteError(w, r, http.StatusBadRequest, "validation_failed", "That sign-in expired. Try again.")
	case errors.Is(err, ErrSearchUnavailable), errors.Is(err, ErrCartUnavailable):
		h.logger.WarnContext(r.Context(), msg, "error", err)
		httpx.WriteError(w, r, http.StatusServiceUnavailable, "provider_error", "The store isn’t answering. Try again in a minute.")
	case errors.Is(err, ErrEverythingLeftOut):
		httpx.WriteError(w, r, http.StatusConflict, "nothing_to_send",
			"Nothing to add to your cart. You skipped every item that has a product.")
	case errors.As(err, &decision):
		httpx.WriteError(w, r, http.StatusConflict, "products_need_decision",
			"Choose what to do with these first: "+decision.Names()+".")
	case errors.As(err, &validation):
		httpx.WriteError(w, r, http.StatusBadRequest, "validation_failed", validation.Message)
	case errors.As(err, &providerValidation):
		httpx.WriteError(w, r, http.StatusBadRequest, "validation_failed", providerValidation.Message)
	case errors.As(err, &pantryValidation):
		httpx.WriteError(w, r, http.StatusBadRequest, "validation_failed", pantryValidation.Message)
	case errors.Is(err, planning.ErrInvalidWeek):
		httpx.WriteError(w, r, http.StatusBadRequest, "validation_failed", strings.ReplaceAll(err.Error(), "planning: ", ""))
	case errors.Is(err, ErrUnknownProvider):
		httpx.WriteError(w, r, http.StatusNotFound, "not_found", "unknown shopping provider")
	case errors.Is(err, ErrProviderUnavailable):
		httpx.WriteError(w, r, http.StatusServiceUnavailable, "provider_unavailable", "That store isn’t available yet.")
	case errors.Is(err, ErrNotFound), errors.Is(err, pantry.ErrNotFound):
		httpx.WriteError(w, r, http.StatusNotFound, "not_found", "saved product or handoff not found")
	case errors.Is(err, ErrForbidden), errors.Is(err, pantry.ErrForbidden):
		httpx.WriteError(w, r, http.StatusForbidden, "forbidden", "your role in this household does not allow this action")
	case errors.Is(err, ErrTooManyRequests):
		httpx.WriteError(w, r, http.StatusConflict, "conflict",
			fmt.Sprintf("a household can ask for at most %d stores; withdraw one first", MaxStoreRequestsPerHousehold))
	case errors.Is(err, ErrConflict):
		httpx.WriteError(w, r, http.StatusConflict, "conflict", "another request changed this handoff at the same time; retry")
	case errors.Is(err, pantry.ErrConflict):
		httpx.WriteError(w, r, http.StatusConflict, "conflict", "a pantry item changed at the same time; retry")
	default:
		h.logger.ErrorContext(r.Context(), msg, "error", err)
		httpx.WriteError(w, r, http.StatusInternalServerError, "internal", "internal server error")
	}
}

func productChoicesResponse(src LineSource) ProductChoicesResponse {
	base := baseIngredientKey(src.IngredientKey)
	resp := ProductChoicesResponse{IngredientKey: base, Recipes: make([]RecipeProductChoiceResponse, 0, len(src.ProductRecipes))}
	for _, r := range src.ProductRecipes {
		resp.Recipes = append(resp.Recipes, RecipeProductChoiceResponse{RecipeID: r.ID, RecipeName: r.Name, Key: RecipeProductKey(base, r.ID)})
	}
	if r := src.ForRecipe(); r != nil {
		resp.ForRecipe = &RecipeRefResponse{ID: r.ID, Name: r.Name}
	}
	resp.Note = optionalString(productNote(src))
	return resp
}
