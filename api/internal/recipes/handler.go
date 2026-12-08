package recipes

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/auth"
	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
	"github.com/Linesmerrill/DinnerOS/api/internal/cuisine"
	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/copytext"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
	"github.com/Linesmerrill/DinnerOS/api/internal/ratings"
)

// DefaultImportMaxBytes is the body limit for POST .../recipes/import when
// HandlerOptions.ImportMaxBytes is unset. A full HelloFresh order history
// (about 1000 recipes) is 10–15 MB.
const DefaultImportMaxBytes = 32 << 20

// HandlerOptions configures the recipe HTTP handlers.
type HandlerOptions struct {
	Service    *Service
	Authorizer households.Authorizer
	Tokens     auth.AccessTokenValidator
	Logger     *slog.Logger
	// ImportMaxBytes replaces the global body limit on the import route.
	// Default DefaultImportMaxBytes.
	ImportMaxBytes int64
	// ImportTimeout, when set, extends the server's read and write deadlines
	// for one import request, so a large upload is not cut off by the
	// server-wide ReadTimeout and WriteTimeout.
	ImportTimeout time.Duration
	// Ratings, when set, fills householdRating and myRating in list and
	// detail responses. Without it every recipe appears unrated.
	Ratings RatingReader
	// Events, when set, records import.completed after each successful import.
	Events events.Recorder
	// TimeBands, when set, supplies the household's Autopilot cook-time bands
	// for timeBand. Without it, or when it fails, the default bands apply.
	TimeBands TimeBandReader
	// Specialties, when set, applies the household's specialty ingredient
	// choices to cooking instructions. Without it the steps read as the
	// recipe was written and specialtiesApplied is false.
	Specialties SpecialtySource
	// LeftOut, when set, marks the ingredients the household leaves out of a
	// recipe in its cooking instructions.
	LeftOut LeftOutSource
	// Swaps, when set, reads a meal's protein swaps (the swap query
	// parameter) so the steps name the protein being cooked.
	Swaps SwapSource
	// SaveForLater, when set, says what a meal shares with the week's meals
	// still to come, so the cook keeps some (decision 663).
	SaveForLater SaveForLaterSource
	// Findings, when set, records what reads wrong in rendered instructions
	// (step_findings.go). It never changes the response.
	Findings FindingRecorder
	// Fetcher reads a recipe page for manual entry by URL. The default is a
	// WebFetcher with every guard on (manual_web.go); tests replace it.
	Fetcher *WebFetcher
}

// RatingReader loads rating aggregates for recipes. *ratings.Service
// implements it.
type RatingReader interface {
	Summaries(ctx context.Context, householdID, userID string, recipeIDs []string) (map[string]ratings.Summary, error)
}

// TimeBandReader loads a household's cook-time bands.
// *recommendations.Service implements it.
type TimeBandReader interface {
	TimeBands(ctx context.Context, householdID string) (autopilot.TimeBands, error)
}

// Handler serves the recipe endpoints.
type Handler struct {
	opts     HandlerOptions
	logger   *slog.Logger
	findings *findingLog
}

// NewHandler returns a Handler.
func NewHandler(opts HandlerOptions) *Handler {
	logger := opts.Logger
	if logger == nil {
		logger = slog.New(slog.DiscardHandler)
	}
	if opts.ImportMaxBytes <= 0 {
		opts.ImportMaxBytes = DefaultImportMaxBytes
	}
	return &Handler{opts: opts, logger: logger, findings: newFindingLog(opts.Findings, logger)}
}

// Mount registers the routes on r, which is expected to be the /api/v1 router.
func (h *Handler) Mount(r chi.Router) {
	// Recipe photos are public by their unguessable ID (photos.go).
	r.Get("/recipe-photos/{photoId}", h.servePhoto)
	r.Group(func(r chi.Router) {
		r.Use(auth.RequireAuth(h.opts.Tokens))
		// The ingredient catalog is global: signed in is enough.
		r.Get("/ingredients", h.searchIngredients)
		view := households.RequirePermission(h.opts.Authorizer, households.PermHouseholdView, h.logger)
		r.With(view).Get("/households/{householdId}/recipes", h.list)
		h.mountIngredientNames(r, view)
		// Manual entry: parse (nothing is stored), then create the reviewed
		// draft. Both are static paths, which win over /{recipeId} in chi.
		edit := households.RequirePermission(h.opts.Authorizer, households.PermRecipesEdit, h.logger)
		r.With(edit).Post("/households/{householdId}/recipes/parse", h.parseRecipe)
		r.With(view).Post("/households/{householdId}/recipes/cuisine-guess", h.guessCuisine)
		r.With(edit).Post("/households/{householdId}/recipes", h.createRecipe)
		r.With(edit).Put("/households/{householdId}/recipes/{recipeId}/sharing", h.setSharing)
		// Editing a recipe (decision 667): the swap preview stores nothing.
		r.With(edit).Post("/households/{householdId}/recipes/swap-preview", h.swapPreview)
		r.With(edit).Put("/households/{householdId}/recipes/{recipeId}/edits", h.editRecipe)
		h.mountPhotos(r, edit)
		h.mountDelete(r, edit)
		r.With(view).Get("/households/{householdId}/recipes/{recipeId}", h.get)
		r.With(view).Get("/households/{householdId}/recipes/{recipeId}/instructions", h.instructions)
		r.With(view).Get("/households/{householdId}/recipes/{recipeId}/rating-questions", h.ratingQuestions)
		imports := households.RequirePermission(h.opts.Authorizer, households.PermRecipesImport, h.logger)
		// Review items are import bookkeeping, so whoever may import may read
		// them. The static path wins over /{recipeId} in chi.
		r.With(imports).Get("/households/{householdId}/recipes/import-reviews", h.importReviews)
		r.With(imports).Post("/households/{householdId}/recipes/import-reviews/resolve", h.resolveImportReviews)
		// The larger import body limit applies only after the caller is
		// authenticated and authorized to import.
		r.With(
			imports,
			httpx.OverrideBodyLimit(h.opts.ImportMaxBytes),
		).Post("/households/{householdId}/recipes/import", h.importRecipes)
	})
}

// --- Wire types ---------------------------------------------------------------

// RecipeSummaryResponse is a recipe in a list.
type RecipeSummaryResponse struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	Headline     string `json:"headline,omitempty"`
	ImageURL     string `json:"imageUrl,omitempty"`
	TotalMinutes int    `json:"totalMinutes,omitempty"`
	// CookMinutes is the effective cook time, max(prepMinutes, totalMinutes),
	// omitted when unknown.
	CookMinutes     int      `json:"cookMinutes,omitempty"`
	TimesOrdered    int      `json:"timesOrdered"`
	LastOrderedWeek string   `json:"lastOrderedWeek,omitempty"`
	IsAddon         bool     `json:"isAddon"`
	Tags            []string `json:"tags"`
	// Calories (kcal) and ProteinGrams are per serving, null when the
	// nutrition list doesn't have them.
	Calories     *int `json:"calories"`
	ProteinGrams *int `json:"proteinGrams"`
	// TimeBand is quick, medium, or long under the household's Autopilot
	// cook-time bands, null when cookMinutes is unknown.
	TimeBand *autopilot.TimeBand `json:"timeBand"`
	// HouseholdRating aggregates every member's rating; MyRating is the
	// caller's own, or null.
	HouseholdRating ratings.HouseholdRatingResponse `json:"householdRating"`
	MyRating        *ratings.RatingResponse         `json:"myRating"`
}

// NewRecipeSummaryResponse returns the wire form of a summary with its rating
// and time band under bands. Other modules that return recipe summaries (the
// menu) use it so every summary has the same fields.
func NewRecipeSummaryResponse(s RecipeSummary, rating ratings.Summary, bands autopilot.TimeBands) RecipeSummaryResponse {
	facts := s.Facts()
	item := RecipeSummaryResponse{
		ID: s.ID, Name: copytext.Title(s.Name), Headline: s.Headline, ImageURL: s.ImageURL, TotalMinutes: s.TotalMinutes, CookMinutes: s.CookMinutes(),
		TimesOrdered: s.TimesOrdered, LastOrderedWeek: s.LastOrderedWeek, IsAddon: s.IsAddon, Tags: orEmpty(s.Tags),
		Calories: facts.Calories, ProteinGrams: facts.ProteinGrams, TimeBand: TimeBandOf(s.CookMinutes(), bands),
	}
	item.HouseholdRating, item.MyRating = ratingFields(rating)
	return item
}

// TimeBandOf returns the band of a cook time, or nil when it is unknown (0).
func TimeBandOf(cookMinutes int, bands autopilot.TimeBands) *autopilot.TimeBand {
	if cookMinutes <= 0 {
		return nil
	}
	band := bands.Of(cookMinutes)
	return &band
}

// RecipeListResponse is returned by GET /households/{householdId}/recipes.
type RecipeListResponse struct {
	Items      []RecipeSummaryResponse `json:"items"`
	NextCursor string                  `json:"nextCursor,omitempty"`
}

// RecipeResponse is returned by GET /households/{householdId}/recipes/{recipeId}.
type RecipeResponse struct {
	ID             string   `json:"id"`
	HouseholdID    string   `json:"householdId"`
	Source         string   `json:"source"`
	SourceRecipeID string   `json:"sourceRecipeId"`
	SourceAliases  []string `json:"sourceAliases"`
	SourceURL      string   `json:"sourceUrl,omitempty"`
	Name           string   `json:"name"`
	Headline       string   `json:"headline,omitempty"`
	Description    string   `json:"description,omitempty"`
	ImageURL       string   `json:"imageUrl,omitempty"`
	// ImageCredit says who took a photo picked from photo search; omitted for
	// the household's own (decision 705).
	ImageCredit  *ImageCreditResponse `json:"imageCredit,omitempty"`
	IsAddon      bool                 `json:"isAddon"`
	Servings     []int                `json:"servings"`
	PrepMinutes  int                  `json:"prepMinutes,omitempty"`
	TotalMinutes int                  `json:"totalMinutes,omitempty"`
	CookMinutes  int                  `json:"cookMinutes,omitempty"`
	TimeBand     *autopilot.TimeBand  `json:"timeBand"`
	Calories     *int                 `json:"calories"`
	ProteinGrams *int                 `json:"proteinGrams"`
	Difficulty   int                  `json:"difficulty,omitempty"`
	// Cuisines are CuisineLabels too: an older app shows this list when
	// CuisineLabels is empty, and it must never show a stored region like
	// "Southern Europe" (decision 732).
	Cuisines []string `json:"cuisines"`
	// CuisineValues are the standard cuisines the recipe shows, as canonical
	// values, with a guess from the title when it has none and the household
	// never picked (decisions 721, 732). CuisineLabels are the same, as the
	// app shows them.
	CuisineValues   []string                   `json:"cuisineValues"`
	CuisineLabels   []string                   `json:"cuisineLabels"`
	Tags            []string                   `json:"tags"`
	Utensils        []string                   `json:"utensils"`
	Allergens       []string                   `json:"allergens"`
	Nutrition       []NutrientResponse         `json:"nutritionPerServing"`
	Ingredients     []RecipeIngredientResponse `json:"ingredients"`
	Steps           []StepResponse             `json:"steps"`
	OrderWeeks      []string                   `json:"orderWeeks"`
	TimesOrdered    int                        `json:"timesOrdered"`
	LastOrderedWeek string                     `json:"lastOrderedWeek,omitempty"`
	// SharedToCatalog is the household's opt-in for putting this recipe in the
	// global catalog; InCatalog is whether it is in fact there, which is also
	// true for a recipe from a public source.
	SharedToCatalog bool `json:"sharedToCatalog"`
	InCatalog       bool `json:"inCatalog"`
	// EditedAt is when the household last changed the ingredients or steps,
	// null for a recipe as it was imported.
	EditedAt  *time.Time `json:"editedAt"`
	CreatedAt time.Time  `json:"createdAt"`
	UpdatedAt time.Time  `json:"updatedAt"`
	// Deleted is true for a recipe the household deleted, still read by ID
	// for past weeks and cooked history (decision 695).
	Deleted bool `json:"deleted,omitempty"`
	// HouseholdRating aggregates every member's rating; MyRating is the
	// caller's own, or null.
	HouseholdRating ratings.HouseholdRatingResponse `json:"householdRating"`
	MyRating        *ratings.RatingResponse         `json:"myRating"`
}

// NutrientResponse is a per-serving nutrition value.
type NutrientResponse struct {
	Name   string  `json:"name"`
	Amount float64 `json:"amount"`
	Unit   string  `json:"unit"`
	// Text is the value as the app shows it ("640 Cal", "39 g"). Sent, never
	// read: a request's text is ignored.
	Text string `json:"text,omitempty"`
}

// StepResponse is one instruction.
type StepResponse struct {
	Index    int    `json:"index"`
	Text     string `json:"text"`
	ImageURL string `json:"imageUrl,omitempty"`
}

// RecipeIngredientResponse is an ingredient line with its catalog category.
type RecipeIngredientResponse struct {
	IngredientID string `json:"ingredientId"`
	Name         string `json:"name"`
	Category     string `json:"category"`
	ImageURL     string `json:"imageUrl,omitempty"`
	PantryStaple bool   `json:"pantryStaple"`
	// Note is how it's prepared ("minced"), shown after the name.
	Note    string           `json:"note,omitempty"`
	Amounts []AmountResponse `json:"amounts"`
}

// AmountResponse is an ingredient amount for one serving size. Quantity is
// exact ("3/4"); QuantityValue is the same amount as a number, for display.
// Both are null when the source gave no amount.
type AmountResponse struct {
	Servings      int      `json:"servings"`
	Quantity      *string  `json:"quantity"`
	QuantityValue *float64 `json:"quantityValue"`
	Unit          string   `json:"unit"`
	SourceUnit    string   `json:"sourceUnit"`
	RawText       string   `json:"rawText"`
	// Text is the amount as the app shows it: kitchen fractions and a short
	// unit ("1 ½ cups", "10 oz", "2 Tbsp"). Empty when there's no exact
	// amount. Sent, never read.
	Text string `json:"text,omitempty"`
}

// NewAmountResponse returns the wire form of an ingredient amount. Other
// modules that render recipe content (the global catalog) use it so an amount
// reads the same everywhere.
func NewAmountResponse(a Amount) AmountResponse {
	ar := AmountResponse{Servings: a.Servings, Unit: a.Unit, SourceUnit: a.SourceUnit, RawText: a.RawText}
	if q, ok := a.ExactQuantity(); ok {
		exact, value := a.Quantity, q.Float64()
		ar.Quantity, ar.QuantityValue = &exact, &value
		ar.Text = AmountText(q, a.Unit)
	}
	return ar
}

// NewIngredientAmountResponse is NewAmountResponse for an amount of the named
// ingredient. A card counts what comes in a packet, can, or jar by the piece
// ("1 unit Red Pepper Jam"), and the recipe page showed a bare "1" under the
// name; its text says the container instead: "1 jar", "2 packets", "1 can"
// (Hark's Dec 7 2026 proofread), or what to scoop where the steps measure it
// ("2 Tbsp" of tomato paste). Produce and other things you count ("2" Red
// Onions) keep the bare count. Unit and quantity stay as stored, so a client
// that reads them sees what it always has.
func NewIngredientAmountResponse(a Amount, name string) AmountResponse {
	ar := NewAmountResponse(a)
	if ar.Text == "" || a.Unit != "count" || containerWordRe.MatchString(name) {
		return ar
	}
	q, ok := a.ExactQuantity()
	if !ok {
		return ar
	}
	// What a cook scoops, the way the steps say it: "2 Tbsp" of tomato paste,
	// "1 tsp (or 1 bouillon cube)" of stock concentrate (kitchenMeasure).
	if m := kitchenMeasure(name, &Measure{Quantity: q, Unit: a.Unit}); m != nil && m.Unit != a.Unit {
		ar.Text = m.Text()
	} else if container := listedPackageOf(name); container != "" {
		ar.Text = packageAmount(Measure{Quantity: q}, container)
	}
	return ar
}

// AmountText is an exact amount as the app shows it: "1 ½ cups" (never
// "1 1/2"), "10 oz", "2 Tbsp", or the bare number for a count.
func AmountText(q ingredients.Quantity, unit string) string {
	// "18 ml" reads as the "1 Tbsp" a US kitchen measures (build 122 review).
	q, unit, _ = ingredients.KitchenVolume(q, unit)
	text := q.Format()
	if u, err := ingredients.LookupUnit(unit); err == nil {
		if label := u.Label(q); label != "" {
			text += " " + label
		}
	}
	return text
}

// ImportResultResponse is returned by POST /households/{householdId}/recipes/import.
type ImportResultResponse struct {
	Created            int                   `json:"created"`
	Updated            int                   `json:"updated"`
	Unchanged          int                   `json:"unchanged"`
	IngredientsCreated int                   `json:"ingredientsCreated"`
	ReviewItems        int                   `json:"reviewItems"`
	Errors             []RecipeErrorResponse `json:"errors"`
}

// RecipeErrorResponse explains why one recipe in the file was not imported.
type RecipeErrorResponse struct {
	Index          int      `json:"index"`
	SourceRecipeID string   `json:"sourceRecipeId,omitempty"`
	Name           string   `json:"name,omitempty"`
	Problems       []string `json:"problems"`
}

func orEmpty[T any](s []T) []T {
	if s == nil {
		return []T{}
	}
	return s
}

func newRecipeResponse(r Recipe, bands autopilot.TimeBands) RecipeResponse {
	facts := r.Facts()
	resp := RecipeResponse{
		TimeBand: TimeBandOf(r.CookMinutes(), bands), Calories: facts.Calories, ProteinGrams: facts.ProteinGrams,
		ID: r.ID, HouseholdID: r.HouseholdID, Source: r.Source, SourceRecipeID: r.SourceRecipeID,
		SourceAliases: orEmpty(r.SourceAliases), SourceURL: r.SourceURL,
		Name: copytext.Title(r.Name), Headline: r.Headline, Description: copytext.Description(r.Description), ImageURL: r.ImageURL, IsAddon: r.IsAddon,
		Servings: orEmpty(r.Servings), PrepMinutes: r.PrepMinutes, TotalMinutes: r.TotalMinutes, CookMinutes: r.CookMinutes(), Difficulty: r.Difficulty,
		Tags: orEmpty(r.Tags), Utensils: orEmpty(r.Utensils), Allergens: orEmpty(r.Allergens),
		Nutrition:   make([]NutrientResponse, 0, len(r.Nutrition)),
		Ingredients: make([]RecipeIngredientResponse, 0, len(r.Ingredients)),
		Steps:       make([]StepResponse, 0, len(r.Steps)),
		OrderWeeks:  orEmpty(r.OrderWeeks), TimesOrdered: r.TimesOrdered, LastOrderedWeek: r.LastOrderedWeek,
		SharedToCatalog: r.SharedToCatalog, InCatalog: Publishable(r),
		CreatedAt: r.CreatedAt.UTC(), UpdatedAt: r.UpdatedAt.UTC(),
	}
	resp.CuisineValues = orEmpty(r.ShownCuisines())
	resp.CuisineLabels = make([]string, 0, len(resp.CuisineValues))
	for _, v := range resp.CuisineValues {
		resp.CuisineLabels = append(resp.CuisineLabels, cuisine.DisplayLabel(v))
	}
	resp.Cuisines = resp.CuisineLabels
	if !r.EditedAt.IsZero() {
		edited := r.EditedAt.UTC()
		resp.EditedAt = &edited
	}
	if !r.DeletedAt.IsZero() {
		resp.Deleted, resp.InCatalog = true, false
	}
	for _, n := range r.Nutrition {
		resp.Nutrition = append(resp.Nutrition, NewNutrientResponse(n))
	}
	for _, s := range r.Steps {
		s.Text = ServedStepText(s.Text)
		resp.Steps = append(resp.Steps, StepResponse(s))
	}
	for _, line := range r.Ingredients {
		lr := RecipeIngredientResponse{
			IngredientID: line.IngredientID, Name: copytext.IngredientName(line.Name), Category: line.Category, ImageURL: line.ImageURL, PantryStaple: line.PantryStaple,
			Note: line.Note, Amounts: make([]AmountResponse, 0, len(line.Amounts)),
		}
		for _, a := range line.Amounts {
			lr.Amounts = append(lr.Amounts, NewIngredientAmountResponse(a, line.Name))
		}
		resp.Ingredients = append(resp.Ingredients, lr)
	}
	return resp
}

func newImportResultResponse(res ImportResult) ImportResultResponse {
	resp := ImportResultResponse{
		Created: res.Created, Updated: res.Updated, Unchanged: res.Unchanged,
		IngredientsCreated: res.IngredientsCreated, ReviewItems: res.ReviewItems,
		Errors: make([]RecipeErrorResponse, 0, len(res.Errors)),
	}
	for _, e := range res.Errors {
		resp.Errors = append(resp.Errors, RecipeErrorResponse{
			Index: e.Index, SourceRecipeID: e.SourceRecipeID, Name: e.Name, Problems: e.Problems,
		})
	}
	return resp
}

// ImportReviewResponse is one thing the importer could not map confidently.
type ImportReviewResponse struct {
	// ID identifies the item within the household, for resolving it.
	ID string `json:"id"`
	// RecipeID is the household recipe the item is about, omitted when no
	// stored recipe carries the source ID any more.
	RecipeID string `json:"recipeId,omitempty"`
	// RecipeImageURL is that recipe's photo, omitted when it has none.
	RecipeImageURL string `json:"recipeImageUrl,omitempty"`
	RecipeName     string `json:"recipeName"`
	Source         string `json:"source"`
	SourceRecipeID string `json:"sourceRecipeId"`
	// Field is what could not be mapped: "variant", "steps", "cookTime", or
	// "ingredients.<name>.unit".
	Field string `json:"field"`
	// Value is what the source said, empty when the source said nothing.
	Value     string    `json:"value,omitempty"`
	Reason    string    `json:"reason"`
	Status    string    `json:"status"`
	CreatedAt time.Time `json:"createdAt"`
	// Resolution, LinkedRecipeID, and ResolvedAt are set once a person
	// resolved the item.
	Resolution     string     `json:"resolution,omitempty"`
	LinkedRecipeID string     `json:"linkedRecipeId,omitempty"`
	ResolvedAt     *time.Time `json:"resolvedAt,omitempty"`
}

// ImportReviewListResponse is a page of review items.
type ImportReviewListResponse struct {
	Items []ImportReviewResponse `json:"items"`
}

// ResolveImportReviewsRequest is the body of POST .../import-reviews/resolve.
type ResolveImportReviewsRequest struct {
	IDs        []string `json:"ids"`
	Resolution string   `json:"resolution"`
	// RecipeID links the recipe the member added for a delivered variant.
	// Only with different_recipe.
	RecipeID string `json:"recipeId,omitempty"`
}

// ResolveImportReviewsResponse says how many open items were resolved.
type ResolveImportReviewsResponse struct {
	Resolved int `json:"resolved"`
}

func newImportReviewResponse(r ReviewRecord) ImportReviewResponse {
	out := ImportReviewResponse{
		ID: r.ID, RecipeID: r.RecipeID, RecipeImageURL: r.RecipeImageURL, RecipeName: r.RecipeName, Source: r.Source,
		SourceRecipeID: r.SourceRecipeID, Field: r.Field, Value: r.Value,
		Reason: r.Reason, Status: r.Status, CreatedAt: r.CreatedAt,
	}
	if r.Resolved != nil {
		at := r.Resolved.ResolvedAt
		out.Resolution, out.LinkedRecipeID, out.ResolvedAt = string(r.Resolved.Resolution), r.Resolved.LinkedRecipeID, &at
	}
	return out
}

// --- Handlers -----------------------------------------------------------------

func (h *Handler) list(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	q, err := parseListQuery(r.URL.Query())
	if err != nil {
		validationFailed(w, r, err.Error())
		return
	}
	page, err := h.opts.Service.List(r.Context(), actor.HouseholdID, q)
	switch {
	case errors.Is(err, ErrInvalidQuery):
		validationFailed(w, r, publicMessage(err))
		return
	case err != nil:
		h.internalError(w, r, "list recipes failed", err)
		return
	}
	ids := make([]string, 0, len(page.Items))
	for _, s := range page.Items {
		ids = append(ids, s.ID)
	}
	summaries, err := h.ratingSummaries(r.Context(), actor, ids)
	if err != nil {
		h.internalError(w, r, "load recipe ratings failed", err)
		return
	}
	bands := h.timeBands(r.Context(), actor.HouseholdID)
	resp := RecipeListResponse{Items: make([]RecipeSummaryResponse, 0, len(page.Items)), NextCursor: page.NextCursor}
	for _, s := range page.Items {
		resp.Items = append(resp.Items, NewRecipeSummaryResponse(s, summaries[s.ID], bands))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func parseListQuery(v url.Values) (ListQuery, error) {
	q := ListQuery{
		Search:  v.Get("q"),
		Tag:     v.Get("tag"),
		Cuisine: v.Get("cuisine"),
		Sort:    Sort(v.Get("sort")),
		Cursor:  v.Get("cursor"),
	}
	if s := v.Get("addons"); s != "" {
		b, err := strconv.ParseBool(s)
		if err != nil {
			return ListQuery{}, errors.New("addons must be true or false")
		}
		q.Addons = &b
	}
	if s := v.Get("limit"); s != "" {
		n, err := strconv.Atoi(s)
		if err != nil || n < 1 {
			return ListQuery{}, errors.New("limit must be a positive integer")
		}
		q.Limit = n
	}
	return q, nil
}

func (h *Handler) get(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	recipe, err := h.opts.Service.Get(r.Context(), actor.HouseholdID, chi.URLParam(r, "recipeId"))
	switch {
	case errors.Is(err, ErrNotFound):
		httpx.WriteError(w, r, http.StatusNotFound, "not_found", "recipe not found")
		return
	case err != nil:
		h.internalError(w, r, "get recipe failed", err)
		return
	}
	summaries, err := h.ratingSummaries(r.Context(), actor, []string{recipe.ID})
	if err != nil {
		h.internalError(w, r, "load recipe rating failed", err)
		return
	}
	resp := newRecipeResponse(recipe, h.timeBands(r.Context(), actor.HouseholdID))
	h.creditPhoto(r.Context(), &resp)
	resp.InCatalog = h.opts.Service.InCatalog(r.Context(), recipe)
	resp.HouseholdRating, resp.MyRating = ratingFields(summaries[recipe.ID])
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (h *Handler) importReviews(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	status := ReviewStatusOpen
	switch s := r.URL.Query().Get("status"); s {
	case "":
	case "all":
		status = "" // every status
	case ReviewStatusOpen, ReviewStatusResolved:
		status = s
	default:
		validationFailed(w, r, "status must be open, resolved, or all")
		return
	}
	limit := 0
	if s := r.URL.Query().Get("limit"); s != "" {
		n, err := strconv.Atoi(s)
		if err != nil || n < 1 {
			validationFailed(w, r, "limit must be a positive integer")
			return
		}
		limit = n
	}
	items, err := h.opts.Service.ImportReviews(r.Context(), actor.HouseholdID, status, limit)
	if err != nil {
		h.internalError(w, r, "list import reviews failed", err)
		return
	}
	resp := ImportReviewListResponse{Items: make([]ImportReviewResponse, 0, len(items))}
	for _, it := range items {
		resp.Items = append(resp.Items, newImportReviewResponse(it))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}

func (h *Handler) resolveImportReviews(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req ResolveImportReviewsRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	n, err := h.opts.Service.ResolveImportReviews(r.Context(), actor.HouseholdID, actor.UserID, ResolveReviews{
		IDs: req.IDs, Resolution: Resolution(req.Resolution), LinkedRecipeID: req.RecipeID,
	})
	switch {
	case errors.Is(err, ErrInvalidResolution):
		validationFailed(w, r, publicMessage(err))
		return
	case errors.Is(err, ErrNotFound):
		httpx.WriteError(w, r, http.StatusNotFound, "not_found", "recipe not found")
		return
	case err != nil:
		h.internalError(w, r, "resolve import reviews failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, ResolveImportReviewsResponse{Resolved: n})
}

func (h *Handler) importRecipes(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	if h.opts.ImportTimeout > 0 {
		extendDeadlines(w, h.opts.ImportTimeout)
	}
	var file ImportFile
	if !httpx.DecodeJSON(w, r, &file) {
		return
	}
	res, err := h.opts.Service.Import(r.Context(), actor.HouseholdID, file)
	switch {
	case errors.Is(err, ErrInvalidImport):
		validationFailed(w, r, publicMessage(err))
		return
	case errors.Is(err, ErrDuplicate):
		httpx.WriteError(w, r, http.StatusConflict, "conflict", "another import changed these recipes at the same time; retry")
		return
	case err != nil:
		h.internalError(w, r, "import recipes failed", err)
		return
	}
	h.logger.InfoContext(r.Context(), "recipes imported",
		"householdId", actor.HouseholdID, "userId", actor.UserID,
		"created", res.Created, "updated", res.Updated, "unchanged", res.Unchanged,
		"ingredientsCreated", res.IngredientsCreated, "reviewItems", res.ReviewItems, "rejected", len(res.Errors))
	// Best effort: the import already succeeded, so a failed event is only logged.
	events.RecordOrLog(r.Context(), h.opts.Events, h.logger, events.Event{
		HouseholdID: actor.HouseholdID, UserID: actor.UserID, Type: events.TypeImportCompleted,
		Payload: events.ImportCompleted{Source: file.Source, Created: res.Created, Updated: res.Updated, Unchanged: res.Unchanged, Rejected: len(res.Errors)},
	})
	httpx.WriteJSON(w, http.StatusOK, newImportResultResponse(res))
}

// ratingSummaries loads rating aggregates, and the actor's own ratings, for
// recipes the actor is authorized to view. Without a RatingReader, recipes
// are unrated.
func (h *Handler) ratingSummaries(ctx context.Context, actor households.Membership, recipeIDs []string) (map[string]ratings.Summary, error) {
	if h.opts.Ratings == nil || len(recipeIDs) == 0 {
		return nil, nil
	}
	return h.opts.Ratings.Summaries(ctx, actor.HouseholdID, actor.UserID, recipeIDs)
}

// timeBands returns the household's cook-time bands. They only label
// recipes, so a failure is logged and the default bands apply.
func (h *Handler) timeBands(ctx context.Context, householdID string) autopilot.TimeBands {
	if h.opts.TimeBands == nil {
		return autopilot.TimeBands{}
	}
	bands, err := h.opts.TimeBands.TimeBands(ctx, householdID)
	if err != nil {
		h.logger.WarnContext(ctx, "load cook-time bands; using defaults", "householdId", householdID, "error", err)
		return autopilot.TimeBands{}
	}
	return bands
}

func ratingFields(s ratings.Summary) (ratings.HouseholdRatingResponse, *ratings.RatingResponse) {
	var mine *ratings.RatingResponse
	if s.Mine != nil {
		r := ratings.NewRatingResponse(*s.Mine)
		mine = &r
	}
	return ratings.NewHouseholdRatingResponse(s), mine
}

// extendDeadlines lets one request outlive the server-wide ReadTimeout and
// WriteTimeout. It must run before the body is read. Response writers that
// can't set deadlines (such as test recorders) are left alone.
func extendDeadlines(w http.ResponseWriter, d time.Duration) {
	rc := http.NewResponseController(w)
	deadline := time.Now().Add(d)
	_ = rc.SetReadDeadline(deadline)
	_ = rc.SetWriteDeadline(deadline)
}

func (h *Handler) internalError(w http.ResponseWriter, r *http.Request, msg string, err error) {
	h.logger.ErrorContext(r.Context(), msg, "error", err)
	httpx.WriteError(w, r, http.StatusInternalServerError, "internal", "internal server error")
}

func validationFailed(w http.ResponseWriter, r *http.Request, message string) {
	httpx.WriteError(w, r, http.StatusBadRequest, "validation_failed", message)
}

// publicMessage is the part of a sentinel-wrapped error whose details are
// safe to show people: without the package prefix or the sentinel's own words
// ("invalid recipe: "), starting with a capital.
func publicMessage(err error) string {
	msg := strings.TrimPrefix(err.Error(), "recipes: ")
	for _, sentinel := range []error{ErrInvalidDraft, ErrInvalidImport} {
		msg = strings.TrimPrefix(msg, strings.TrimPrefix(sentinel.Error(), "recipes: ")+": ")
	}
	if r, size := utf8.DecodeRuneInString(msg); r != utf8.RuneError {
		msg = string(unicode.ToUpper(r)) + msg[size:]
	}
	return msg
}
