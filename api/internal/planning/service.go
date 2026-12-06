package planning

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// Limits.
const (
	// MaxEntriesPerWeek bounds the embedded entries array.
	MaxEntriesPerWeek = 50
	// MaxRangeWeeks is the longest range GET /plans accepts.
	MaxRangeWeeks = 26
	// MaxNoteLength is the longest entry note, in characters.
	MaxNoteLength = 500
)

// RecipeReader loads a household's recipes with ingredient categories filled
// in. *recipes.Service implements it.
type RecipeReader interface {
	// Get returns recipes.ErrNotFound for recipes outside the household.
	Get(ctx context.Context, householdID, id string) (recipes.Recipe, error)
	// GetMany skips IDs that are missing or belong to another household.
	GetMany(ctx context.Context, householdID string, ids []string) ([]recipes.Recipe, error)
}

// PantrySource provides a household's pantry for grocery lists.
// *pantry.Service implements it.
type PantrySource interface {
	GroceryPantry(ctx context.Context, householdID string) (grocery.PantryStock, error)
}

// DatedPantrySource is a PantrySource that decides what has expired by the
// household's own calendar date (DateLayout) rather than UTC's.
// *pantry.Service implements it.
type DatedPantrySource interface {
	GroceryPantryOn(ctx context.Context, householdID, today string) (grocery.PantryStock, error)
}

// SpecialtySource resolves the specialty ingredients (meal-kit blends,
// sauces, and concentrates) among a grocery list's lines, with the
// household's choices. *substitutes.Service implements it.
type SpecialtySource interface {
	GrocerySpecialties(ctx context.Context, householdID string, lines []grocery.Line) (grocery.Specialties, error)
}

// SkipSource provides the ingredients a household chose not to buy in week,
// already narrowed to the skips that apply to it: ingredient-wide skips, and
// the ingredients left out of single recipes. *skips.Service implements it.
type SkipSource interface {
	GrocerySkips(ctx context.Context, householdID, week string) (grocery.SkipRules, error)
}

// SameItemSource provides the names a household said are the same thing to
// buy as another (decision 661). *sameitems.Service implements it.
type SameItemSource interface {
	GrocerySameItems(ctx context.Context, householdID string) (grocery.SameItems, error)
}

// WeekStartSource says which day a household's week starts on ("sun".."sat").
// *households.Service implements it.
type WeekStartSource interface {
	WeekStartsOn(ctx context.Context, householdID string) (string, error)
}

// Service implements the weekly planner. Like recipes.Service it takes a
// household ID: HTTP routes authorize first with households.RequirePermission.
type Service struct {
	store   Store
	recipes RecipeReader
	// pantry is optional; without it grocery lists use an empty pantry.
	pantry PantrySource
	// specialties is optional; without it specialty lines stay as they are.
	specialties SpecialtySource
	// skips is optional; without it the household buys every ingredient.
	skips SkipSource
	// sameItems is optional; without it every name is its own item.
	sameItems SameItemSource
	// extras is optional; without it the list has only recipe lines.
	extras []ExtrasSource
	// customizations is optional; without it customized entries contribute
	// their recipe as written (customization.go).
	customizations CustomizationSource
	// events is optional; without it entry changes record nothing.
	events events.Recorder
	// weekStart is optional; without it weeks start on Monday.
	weekStart WeekStartSource
	// frozen, households, and thawNotifier are set by WithFreezer; without
	// them thaw reminders are off (thaw.go).
	frozen       FrozenSource
	households   HouseholdSource
	thawNotifier ThawNotifier
	// outcomes is set by WithOutcomes; without it thaw reminders don't know
	// which meals were already cooked, and no meal is assumed made.
	outcomes EventLister
	// settled is the last ended week settled per household (settle.go).
	settled settled
	// dinners hears how many meals a household planned (WithDinnerListener).
	dinners DinnerListener
	// boughtWeeks is optional; without it no moved meal asks whether it was
	// bought already (grocery_moved.go).
	boughtWeeks BoughtWeekSource
	logger      *slog.Logger
	now         func() time.Time
}

// NewService returns a Service.
func NewService(store Store, recipeReader RecipeReader) *Service {
	return &Service{store: store, recipes: recipeReader, now: time.Now}
}

// DinnerListener hears that a household planned dinners: meals, not
// add-ons. *plus.Service implements it, for the setup a referral needs
// (decision 698). It must return quickly and cannot fail the change.
type DinnerListener interface {
	DinnersPlanned(ctx context.Context, householdID string, n int)
}

// WithDinnerListener sets what hears about planned dinners, and returns s.
func (s *Service) WithDinnerListener(l DinnerListener) *Service {
	s.dinners = l
	return s
}

// WithPantry makes GroceryList apply the household pantry from source, and
// returns s.
func (s *Service) WithPantry(source PantrySource) *Service {
	s.pantry = source
	return s
}

// WithSpecialties makes GroceryList apply the household's specialty
// ingredient choices from source (grocery.ApplySpecialties), and returns s.
func (s *Service) WithSpecialties(source SpecialtySource) *Service {
	s.specialties = source
	return s
}

// WithSkips makes GroceryList hold back the ingredients the household chose
// not to buy, and returns s.
func (s *Service) WithSkips(source SkipSource) *Service {
	s.skips = source
	return s
}

// WithSameItems makes GroceryList buy the names a household linked as one
// item, and returns s.
func (s *Service) WithSameItems(source SameItemSource) *Service {
	s.sameItems = source
	return s
}

// WithEvents makes AddEntry and DeleteEntry record recipe.planned and
// recipe.unplanned through recorder, and returns s. Recording is best effort
// (events.RecordOrLog): a failure is logged to logger (slog.Default when nil)
// and never fails the change.
func (s *Service) WithEvents(recorder events.Recorder, logger *slog.Logger) *Service {
	s.events, s.logger = recorder, logger
	return s
}

// WithWeekStart makes plans carry the household's first day of the week
// (Plan.FirstDay), which decides the dates their days fall on, and returns s.
func (s *Service) WithWeekStart(source WeekStartSource) *Service {
	s.weekStart = source
	return s
}

// FirstDay returns the day the household's week starts on: Monday without a
// source or when the stored value is unknown.
func (s *Service) FirstDay(ctx context.Context, householdID string) (Day, error) {
	if s.weekStart == nil {
		return LegacyWeekStart, nil
	}
	v, err := s.weekStart.WeekStartsOn(ctx, householdID)
	if err != nil {
		return "", fmt.Errorf("planning: load week start: %w", err)
	}
	if d, err := ParseDay(v); err == nil {
		return d, nil
	}
	return LegacyWeekStart, nil
}

// stamp sets p.FirstDay from the household, passing err through. Reads use
// it; writes use written, so a failed lookup can't fail a change that was
// already saved.
func (s *Service) stamp(ctx context.Context, householdID string, p Plan, err error) (Plan, error) {
	if err != nil {
		return p, err
	}
	first, ferr := s.FirstDay(ctx, householdID)
	if ferr != nil {
		return Plan{}, ferr
	}
	p.FirstDay = first
	return p, nil
}

// written loads the household's first day, then runs write and sets the
// returned plan's FirstDay.
func (s *Service) written(ctx context.Context, householdID string, write func() (Plan, error)) (Plan, error) {
	first, err := s.FirstDay(ctx, householdID)
	if err != nil {
		return Plan{}, err
	}
	p, err := write()
	if err != nil {
		return p, err
	}
	p.FirstDay = first
	return p, nil
}

// Get returns the household's plan for week. A week nobody has planned is an
// empty draft, not ErrNotFound.
func (s *Service) Get(ctx context.Context, householdID, week string) (Plan, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return Plan{}, err
	}
	return s.getOrEmpty(ctx, householdID, w)
}

func (s *Service) getOrEmpty(ctx context.Context, householdID string, w Week) (Plan, error) {
	p, err := s.store.GetPlan(ctx, householdID, w)
	if errors.Is(err, ErrNotFound) {
		p, err = Plan{HouseholdID: householdID, Week: w, Status: StatusDraft}, nil
	}
	return s.stamp(ctx, householdID, p, err)
}

// List returns one summary per week from..to inclusive, including weeks
// nobody has planned (as empty drafts). The range covers at most
// MaxRangeWeeks weeks.
func (s *Service) List(ctx context.Context, householdID, from, to string) ([]Summary, error) {
	if householdID == "" {
		return nil, errHouseholdRequired
	}
	if from == "" || to == "" {
		return nil, fmt.Errorf("%w: from and to are required", ErrInvalidRange)
	}
	fw, err := ParseWeek(from)
	if err != nil {
		return nil, fmt.Errorf("from: %w", err)
	}
	tw, err := ParseWeek(to)
	if err != nil {
		return nil, fmt.Errorf("to: %w", err)
	}
	n := fw.WeeksUntil(tw) + 1
	switch {
	case n < 1:
		return nil, fmt.Errorf("%w: to must not be before from", ErrInvalidRange)
	case n > MaxRangeWeeks:
		return nil, fmt.Errorf("%w: a range covers at most %d weeks", ErrInvalidRange, MaxRangeWeeks)
	}
	stored, err := s.store.ListSummaries(ctx, householdID, fw, tw)
	if err != nil {
		return nil, err
	}
	byWeek := make(map[Week]Summary, len(stored))
	for _, sum := range stored {
		byWeek[sum.Week] = sum
	}
	out := make([]Summary, 0, n)
	for i := range n {
		w := fw.AddWeeks(i)
		sum, ok := byWeek[w]
		if !ok {
			sum = Summary{Week: w, Status: StatusDraft}
		}
		out = append(out, sum)
	}
	return out, nil
}

// NewEntry is a recipe to add to a week.
type NewEntry struct {
	RecipeID string
	// Day is "" for unscheduled.
	Day      string
	Servings int
	Note     string
	// Origin defaults to OriginManual. Only server code (accepting an
	// Autopilot proposal) sets OriginAutopilot and ProposalID; HTTP handlers
	// never take them from a request.
	Origin     Origin
	ProposalID string
}

// AddEntry adds a recipe to the week, creating the plan if needed. The recipe
// must belong to the household and offer the requested serving size.
func (s *Service) AddEntry(ctx context.Context, householdID, userID, week string, in NewEntry) (Plan, Entry, error) {
	p, added, err := s.AddEntries(ctx, householdID, userID, week, []NewEntry{in})
	if err != nil {
		return Plan{}, Entry{}, err
	}
	return p, added[0], nil
}

// AddEntries adds several recipes to the week in one atomic change: either all
// of them are added or none are. Each must pass AddEntry's checks. It records
// recipe.planned for each added entry.
func (s *Service) AddEntries(ctx context.Context, householdID, userID, week string, in []NewEntry) (Plan, []Entry, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return Plan{}, nil, err
	}
	if userID == "" {
		return Plan{}, nil, errors.New("planning: user id is required")
	}
	switch {
	case len(in) == 0:
		return Plan{}, nil, fmt.Errorf("%w: at least one entry is required", ErrInvalidEntry)
	case len(in) > MaxEntriesPerWeek:
		return Plan{}, nil, ErrPlanFull
	}
	var recipeIDs []string
	for _, ne := range in {
		if strings.TrimSpace(ne.RecipeID) == "" {
			return Plan{}, nil, fmt.Errorf("%w: recipeId is required", ErrInvalidEntry)
		}
		if !slices.Contains(recipeIDs, ne.RecipeID) {
			recipeIDs = append(recipeIDs, ne.RecipeID)
		}
	}
	live, err := s.recipesByID(ctx, householdID, recipeIDs)
	if err != nil {
		return Plan{}, nil, err
	}
	now := s.now().UTC()
	entries := make([]Entry, 0, len(in))
	for _, ne := range in {
		e := Entry{Servings: ne.Servings, AddedBy: userID, AddedAt: now, ProposalID: ne.ProposalID}
		if ne.Day != "" {
			if e.Day, err = ParseDay(ne.Day); err != nil {
				return Plan{}, nil, err
			}
		}
		if e.Note, err = cleanNote(ne.Note); err != nil {
			return Plan{}, nil, err
		}
		if e.Origin, err = parseOrigin(ne.Origin); err != nil {
			return Plan{}, nil, err
		}
		recipe, ok := live[ne.RecipeID]
		if !ok || !recipe.DeletedAt.IsZero() {
			// A deleted recipe can't be planned (decision 695).
			return Plan{}, nil, ErrRecipeNotFound
		}
		if err := checkServings(recipe, ne.Servings); err != nil {
			return Plan{}, nil, err
		}
		e.RecipeID, e.RecipeName, e.RecipeImageURL = recipe.ID, recipe.Name, recipe.ImageURL
		e.RecipeIsAddon = recipe.IsAddon
		entries = append(entries, e)
	}

	var ids []string
	p, err := s.written(ctx, householdID, func() (Plan, error) {
		p, added, err := s.store.AddEntries(ctx, householdID, w, entries, MaxEntriesPerWeek, now)
		ids = added
		if err != nil {
			return p, err
		}
		return s.oneMealADay(ctx, householdID, w, p, added)
	})
	if err != nil {
		return Plan{}, nil, err
	}
	added := make([]Entry, 0, len(ids))
	dinners := 0
	defer func() {
		if s.dinners != nil && dinners > 0 {
			s.dinners.DinnersPlanned(ctx, householdID, dinners)
		}
	}()
	for _, id := range ids {
		e, ok := p.entry(id)
		if !ok {
			return Plan{}, nil, fmt.Errorf("planning: added entry %s missing from plan", id)
		}
		added = append(added, e)
		if !e.RecipeIsAddon {
			dinners++
		}
		events.RecordOrLog(ctx, s.events, s.logger, events.Event{
			HouseholdID: householdID, UserID: userID, Type: events.TypeRecipePlanned, RecipeID: e.RecipeID,
			Week: w.String(), OccurredAt: now,
			Payload: events.RecipePlanned{
				EntryID: e.ID, Day: string(e.Day), Date: p.DateOf(e.Day), Servings: e.Servings,
				Origin: string(e.Origin), ProposalID: e.ProposalID,
			},
		})
	}
	return p, added, nil
}

// recipesByID loads the household's recipes by ID. A single missing recipe is
// reported as ErrRecipeNotFound by the caller.
func (s *Service) recipesByID(ctx context.Context, householdID string, ids []string) (map[string]recipes.Recipe, error) {
	if len(ids) == 1 {
		r, err := s.recipe(ctx, householdID, ids[0])
		if err != nil {
			return nil, err
		}
		return map[string]recipes.Recipe{r.ID: r}, nil
	}
	list, err := s.recipes.GetMany(ctx, householdID, ids)
	if err != nil {
		return nil, fmt.Errorf("planning: load recipes: %w", err)
	}
	out := make(map[string]recipes.Recipe, len(list))
	for _, r := range list {
		out[r.ID] = r
	}
	return out, nil
}

// EarliestPlannedWeek returns the earliest week with at least one planned
// entry, for modules that show how far back history goes (the menu's week
// strip). ok is false when nothing was ever planned.
func (s *Service) EarliestPlannedWeek(ctx context.Context, householdID string) (week Week, ok bool, err error) {
	if householdID == "" {
		return Week{}, false, errHouseholdRequired
	}
	return s.store.EarliestWeek(ctx, householdID)
}

// ListPlans returns the household's stored plans from..to inclusive, in week
// order, for modules that read planning history (the recommender). Weeks
// nobody planned are omitted. The range covers at most MaxRangeWeeks weeks.
func (s *Service) ListPlans(ctx context.Context, householdID, from, to string) ([]Plan, error) {
	if householdID == "" {
		return nil, errHouseholdRequired
	}
	fw, err := ParseWeek(from)
	if err != nil {
		return nil, fmt.Errorf("from: %w", err)
	}
	tw, err := ParseWeek(to)
	if err != nil {
		return nil, fmt.Errorf("to: %w", err)
	}
	switch n := fw.WeeksUntil(tw) + 1; {
	case n < 1:
		return nil, fmt.Errorf("%w: to must not be before from", ErrInvalidRange)
	case n > MaxRangeWeeks:
		return nil, fmt.Errorf("%w: a range covers at most %d weeks", ErrInvalidRange, MaxRangeWeeks)
	}
	plans, err := s.store.ListPlans(ctx, householdID, fw, tw)
	if err != nil || len(plans) == 0 {
		return plans, err
	}
	first, err := s.FirstDay(ctx, householdID)
	if err != nil {
		return nil, err
	}
	for i := range plans {
		plans[i].FirstDay = first
	}
	return plans, nil
}

// UpdateEntry changes an entry's day, servings, or note. New servings must be
// one of the live recipe's serving sizes.
func (s *Service) UpdateEntry(ctx context.Context, householdID, week, entryID string, c EntryChanges) (Plan, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return Plan{}, err
	}
	if c.Day == nil && c.Servings == nil && c.Note == nil {
		return Plan{}, fmt.Errorf("%w: provide at least one of day, servings, or note", ErrInvalidEntry)
	}
	if c.Day != nil && *c.Day != "" {
		day, err := ParseDay(string(*c.Day))
		if err != nil {
			return Plan{}, err
		}
		c.Day = &day
	}
	if c.Note != nil {
		note, err := cleanNote(*c.Note)
		if err != nil {
			return Plan{}, err
		}
		c.Note = &note
	}
	if c.Servings != nil {
		// Servings depend on the entry's recipe, which never changes, so
		// reading the entry first is safe under concurrent edits.
		p, err := s.store.GetPlan(ctx, householdID, w)
		if err != nil {
			return Plan{}, err
		}
		e, ok := p.entry(entryID)
		if !ok {
			return Plan{}, ErrNotFound
		}
		if p.Status == StatusFinalized {
			return Plan{}, ErrFinalized
		}
		recipe, err := s.recipe(ctx, householdID, e.RecipeID)
		if err != nil {
			return Plan{}, err
		}
		if err := checkServings(recipe, *c.Servings); err != nil {
			return Plan{}, err
		}
	}
	return s.written(ctx, householdID, func() (Plan, error) {
		p, err := s.store.UpdateEntry(ctx, householdID, w, entryID, c, s.now().UTC())
		if err != nil || c.Day == nil || *c.Day == "" {
			return p, err
		}
		return s.oneMealADay(ctx, householdID, w, p, []string{entryID})
	})
}

// oneMealADay gives the days of the entries in keep to those meals alone: any
// other main meal on one of their days loses its day, so the week shows it
// waiting for one ("Pick a Day") instead of two dinners on a night. Add-ons
// go with a meal and neither take nor lose a day (decision 644).
func (s *Service) oneMealADay(ctx context.Context, householdID string, w Week, p Plan, keep []string) (Plan, error) {
	taken := map[Day]bool{}
	for _, id := range keep {
		if e, ok := p.entry(id); ok && e.Day != "" && !e.RecipeIsAddon {
			taken[e.Day] = true
		}
	}
	var clash []Entry
	for _, e := range p.Entries {
		if taken[e.Day] && !e.RecipeIsAddon && !slices.Contains(keep, e.ID) {
			clash = append(clash, e)
		}
	}
	if len(clash) == 0 {
		return p, nil
	}
	// Entries stored before add-ons were marked say so only on the recipe.
	ids := make([]string, 0, len(clash)+len(keep))
	for _, e := range clash {
		ids = append(ids, e.RecipeID)
	}
	for _, id := range keep {
		if e, ok := p.entry(id); ok {
			ids = append(ids, e.RecipeID)
		}
	}
	live, err := s.recipes.GetMany(ctx, householdID, ids)
	if err != nil {
		return Plan{}, fmt.Errorf("planning: load recipes: %w", err)
	}
	addon := map[string]bool{}
	for _, r := range live {
		addon[r.ID] = r.IsAddon
	}
	taken = map[Day]bool{}
	for _, id := range keep {
		if e, ok := p.entry(id); ok && e.Day != "" && !e.RecipeIsAddon && !addon[e.RecipeID] {
			taken[e.Day] = true
		}
	}
	unscheduled := Day("")
	for _, e := range clash {
		if !taken[e.Day] || addon[e.RecipeID] {
			continue
		}
		if p, err = s.store.UpdateEntry(ctx, householdID, w, e.ID, EntryChanges{Day: &unscheduled}, s.now().UTC()); err != nil {
			return Plan{}, err
		}
	}
	return p, nil
}

// ReplaceEntryRecipe swaps one entry's recipe in place, keeping the entry's
// ID, day, and note, so the week and its grocery list change in one atomic
// update rather than a remove and an add. Servings stay the entry's own when
// the new recipe is authored in that size, and otherwise become the nearest
// size it has. Customizations name the old recipe's ingredient lines, so they
// are dropped.
//
// It records nothing: the caller knows why the meal changed (Autopilot's
// "try something similar" records meal.swapped and recipe.planned) and
// records that itself. A finalized plan fails with ErrFinalized.
func (s *Service) ReplaceEntryRecipe(ctx context.Context, householdID, week, entryID, recipeID string, origin Origin) (Plan, Entry, Entry, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return Plan{}, Entry{}, Entry{}, err
	}
	if strings.TrimSpace(recipeID) == "" {
		return Plan{}, Entry{}, Entry{}, fmt.Errorf("%w: recipeId is required", ErrInvalidEntry)
	}
	if origin, err = parseOrigin(origin); err != nil {
		return Plan{}, Entry{}, Entry{}, err
	}
	current, err := s.store.GetPlan(ctx, householdID, w)
	if err != nil {
		return Plan{}, Entry{}, Entry{}, err
	}
	previous, ok := current.entry(entryID)
	if !ok {
		return Plan{}, Entry{}, Entry{}, ErrNotFound
	}
	if current.Status == StatusFinalized {
		return Plan{}, Entry{}, Entry{}, ErrFinalized
	}
	if previous.RecipeID == recipeID {
		return Plan{}, Entry{}, Entry{}, fmt.Errorf("%w: the entry already has that recipe", ErrInvalidEntry)
	}
	recipe, err := s.recipe(ctx, householdID, recipeID)
	if err != nil {
		return Plan{}, Entry{}, Entry{}, err
	}
	if !recipe.DeletedAt.IsZero() {
		return Plan{}, Entry{}, Entry{}, ErrRecipeNotFound
	}
	servings := nearestServings(recipe, previous.Servings)
	if err := checkServings(recipe, servings); err != nil {
		return Plan{}, Entry{}, Entry{}, err
	}
	changes := EntryChanges{
		Servings: &servings,
		Recipe: &EntryRecipe{
			ID: recipe.ID, Name: recipe.Name, ImageURL: recipe.ImageURL, IsAddon: recipe.IsAddon, Origin: origin,
		},
	}
	p, err := s.written(ctx, householdID, func() (Plan, error) {
		return s.store.UpdateEntry(ctx, householdID, w, entryID, changes, s.now().UTC())
	})
	if err != nil {
		return Plan{}, Entry{}, Entry{}, err
	}
	next, ok := p.entry(entryID)
	if !ok {
		return Plan{}, Entry{}, Entry{}, ErrNotFound
	}
	return p, previous, next, nil
}

// nearestServings is want when the recipe is authored in that size, and
// otherwise the size closest to it (the smaller one on a tie).
func nearestServings(r recipes.Recipe, want int) int {
	best := 0
	for _, size := range r.Servings {
		switch {
		case size == want:
			return want
		case best == 0, abs(size-want) < abs(best-want), abs(size-want) == abs(best-want) && size < best:
			best = size
		}
	}
	return best
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

// DeleteEntry removes an entry from the week. userID is the member removing
// it, recorded on the recipe.unplanned event.
func (s *Service) DeleteEntry(ctx context.Context, householdID, userID, week, entryID string) (Plan, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return Plan{}, err
	}
	if userID == "" {
		return Plan{}, errors.New("planning: user id is required")
	}
	// The event describes the removed entry, which the delete doesn't return,
	// so read it first, but only when something records events. The read and
	// the delete aren't atomic: a concurrent edit can leave the event's day
	// stale, which is acceptable for behavioral history.
	var removed Entry
	var found bool
	if s.events != nil {
		if current, err := s.store.GetPlan(ctx, householdID, w); err == nil {
			removed, found = current.entry(entryID)
		}
	}
	now := s.now().UTC()
	p, err := s.written(ctx, householdID, func() (Plan, error) {
		return s.store.DeleteEntry(ctx, householdID, w, entryID, now)
	})
	if err != nil {
		return Plan{}, err
	}
	if found {
		events.RecordOrLog(ctx, s.events, s.logger, events.Event{
			HouseholdID: householdID, UserID: userID, Type: events.TypeRecipeUnplanned, RecipeID: removed.RecipeID,
			Week: w.String(), OccurredAt: now,
			Payload: events.RecipeUnplanned{EntryID: removed.ID, Day: string(removed.Day), Date: p.DateOf(removed.Day), Origin: string(removed.Origin)},
		})
	}
	return p, nil
}

// SetStatus finalizes a week or returns it to draft.
func (s *Service) SetStatus(ctx context.Context, householdID, week, status string) (Plan, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return Plan{}, err
	}
	st, err := ParseStatus(status)
	if err != nil {
		return Plan{}, err
	}
	return s.written(ctx, householdID, func() (Plan, error) {
		return s.store.SetStatus(ctx, householdID, w, st, s.now().UTC())
	})
}

// GroceryList aggregates the week's entries into a grocery list using each
// live recipe's authored amounts for the entry's serving size.
//
// With a pantry source (WithPantry), the household pantry decides statuses:
// in-stock ingredients are inPantry and ingredients recorded as out are toBuy
// (see pantry.Service.GroceryPantry). Without one, items are toBuy, or
// pantryHint when every source marks them as a staple. PantryApplied says
// which happened. A pantry read failure fails the list.
//
// With a specialty source (WithSpecialties), specialty ingredient lines are
// handled as the household chose before aggregating: replaced by a store
// alternative's ingredients, kept as a house-made batch in the pantry, or
// replaced by the ingredients to make one (Batches reports these). Lines
// without a choice stay, marked with suggested options. SpecialtiesApplied
// says whether this happened; a failure to load the choices fails the list.
//
// With a skip source (WithSkips), the ingredients the household chose not to
// buy are held out of Categories and reported in SkippedItems instead, so the
// list never asks anyone to buy them and never pretends the recipes stopped
// needing them. A failure to load the skips fails the list.
func (s *Service) GroceryList(ctx context.Context, householdID, week string) (GroceryList, error) {
	w, err := s.parse(householdID, week)
	if err != nil {
		return GroceryList{}, err
	}
	p, err := s.getOrEmpty(ctx, householdID, w)
	if err != nil {
		return GroceryList{}, err
	}
	// Meals of ended weeks nobody answered for are made by now; recording
	// that first lets the pantry below count them (decision 662).
	if err := s.SettleEndedWeeks(ctx, householdID); err != nil {
		s.log().WarnContext(ctx, "settle ended weeks", "householdId", householdID, "error", err)
	}
	needs, err := s.weekNeeds(ctx, householdID, p, true)
	if err != nil {
		return GroceryList{}, err
	}
	var pantry grocery.Pantry = grocery.PantrySet{}
	if s.pantry != nil && len(p.Entries) > 0 {
		stock, err := s.groceryPantry(ctx, householdID)
		if err != nil {
			return GroceryList{}, fmt.Errorf("planning: load pantry: %w", err)
		}
		stock = needs.same.Pantry(stock)
		// This week's meals that nobody has said they didn't make will eat
		// into the pantry before a later week's order arrives.
		assumed, err := s.assumedMeals(ctx, householdID, w)
		if err != nil {
			s.log().WarnContext(ctx, "count meals assumed made", "householdId", householdID, "week", w.String(), "error", err)
		}
		pantry = stock.Without(assumed)
	}
	selections, skipped, batches, skips, alsoCalled := needs.selections, needs.skipped, needs.batches, needs.skips, needs.alsoCalled
	g, err := aggregateGroceryList(p, selections, skipped, pantry, skips)
	if err != nil {
		return GroceryList{}, err
	}
	g.setAlsoCalled(alsoCalled)
	g.Batches = batches
	g.PantryApplied = s.pantry != nil
	g.SpecialtiesApplied = s.specialties != nil
	s.markMovedFromBoughtWeeks(ctx, householdID, w, &g)
	return g, nil
}

// groceryPantry reads the pantry for a grocery list. An item dated before
// the household's today counts as none at home, by its own time zone when the
// household can be read.
func (s *Service) groceryPantry(ctx context.Context, householdID string) (grocery.PantryStock, error) {
	dated, ok := s.pantry.(DatedPantrySource)
	if !ok {
		return s.pantry.GroceryPantry(ctx, householdID)
	}
	loc := time.UTC
	if s.households != nil {
		hh, err := s.households.GetHousehold(ctx, householdID)
		if err != nil {
			s.log().WarnContext(ctx, "read household time zone", "householdId", householdID, "error", err)
		} else {
			loc = thawLocation(hh.TimeZone)
		}
	}
	return dated.GroceryPantryOn(ctx, householdID, s.now().In(loc).Format(time.DateOnly))
}

// weekNeeds is what a plan's meals need, before the pantry: the lines of
// each recipe as customized, with specialty ingredients handled, linked names
// merged, and the household's skips. withExtras adds the week's extra lines
// (pairings, items added by hand), which a list buys but a meal doesn't use.
type weekNeeds struct {
	selections []grocery.RecipeSelection
	skipped    []SkippedEntry
	batches    []grocery.BatchPlan
	same       grocery.SameItems
	alsoCalled map[string][]grocery.AlsoCalled
	skips      grocery.Skips
}

func (s *Service) weekNeeds(ctx context.Context, householdID string, p Plan, withExtras bool) (weekNeeds, error) {
	var ids []string
	for _, e := range p.Entries {
		if !slices.Contains(ids, e.RecipeID) {
			ids = append(ids, e.RecipeID)
		}
	}
	var live []recipes.Recipe
	var err error
	if len(ids) > 0 {
		if live, err = s.recipes.GetMany(ctx, householdID, ids); err != nil {
			return weekNeeds{}, fmt.Errorf("planning: load recipes: %w", err)
		}
	}
	var out weekNeeds
	selections, skipped := grocerySelections(p, live)
	out.skipped = skipped
	// Customizations change the recipe's own lines, so they run before
	// specialty ingredients handle what's left.
	if selections, err = s.customizeGrocery(ctx, householdID, p, selections, skipped); err != nil {
		return weekNeeds{}, err
	}
	if s.specialties != nil && len(selections) > 0 {
		var lines []grocery.Line
		for _, sel := range selections {
			lines = append(lines, sel.Lines...)
		}
		specs, err := s.specialties.GrocerySpecialties(ctx, householdID, lines)
		if err != nil {
			return weekNeeds{}, fmt.Errorf("planning: load specialty ingredients: %w", err)
		}
		if selections, out.batches, err = grocery.ApplySpecialties(selections, specs); err != nil {
			return weekNeeds{}, err
		}
	}
	if withExtras {
		if selections, err = s.appendExtras(ctx, p, selections); err != nil {
			return weekNeeds{}, fmt.Errorf("planning: load extra grocery items: %w", err)
		}
	}
	// Names the household linked as one item become the kept one, so they
	// add up to one line with one product. The pantry and skips then answer
	// for the kept name with what they know under either.
	if s.sameItems != nil && len(selections) > 0 {
		if out.same, err = s.sameItems.GrocerySameItems(ctx, householdID); err != nil {
			return weekNeeds{}, fmt.Errorf("planning: load same items: %w", err)
		}
		selections, out.alsoCalled = out.same.Apply(selections)
	}
	// Skips resolve last, against the keys the list actually ends up with, so
	// an ingredient a store alternative introduced can be skipped by its own
	// name without disturbing the rest of that alternative.
	if s.skips != nil {
		rules, err := s.skips.GrocerySkips(ctx, householdID, p.Week.String())
		if err != nil {
			return weekNeeds{}, fmt.Errorf("planning: load skipped ingredients: %w", err)
		}
		out.skips = out.same.Skips(rules)
	}
	out.selections = selections
	return out, nil
}

func (s *Service) parse(householdID, week string) (Week, error) {
	if householdID == "" {
		return Week{}, errHouseholdRequired
	}
	return ParseWeek(week)
}

func (s *Service) recipe(ctx context.Context, householdID, id string) (recipes.Recipe, error) {
	r, err := s.recipes.Get(ctx, householdID, id)
	if errors.Is(err, recipes.ErrNotFound) {
		return recipes.Recipe{}, ErrRecipeNotFound
	}
	if err != nil {
		return recipes.Recipe{}, fmt.Errorf("planning: load recipe: %w", err)
	}
	return r, nil
}

func checkServings(r recipes.Recipe, servings int) error {
	if len(r.Servings) == 0 {
		return fmt.Errorf("%w: the recipe has no serving sizes", ErrInvalidEntry)
	}
	if !slices.Contains(r.Servings, servings) {
		return fmt.Errorf("%w: servings must be one of %v", ErrInvalidEntry, r.Servings)
	}
	return nil
}

func cleanNote(note string) (string, error) {
	note = strings.TrimSpace(note)
	if utf8.RuneCountInString(note) > MaxNoteLength {
		return "", fmt.Errorf("%w: note must be at most %d characters", ErrInvalidEntry, MaxNoteLength)
	}
	return note, nil
}
