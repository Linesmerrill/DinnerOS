package recommendations

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"github.com/Linesmerrill/DinnerOS/api/internal/ratings"
	"slices"
	"strings"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// historyWeeks is how far back cooked and skipped events are read. Plans are
// read for planning.MaxRangeWeeks weeks; order history is read in full from
// the recipes (it is small).
const historyWeeks = 52

// spacingWeeks is how many weeks on each side of the planned week count
// toward spacing meals apart: the coming weeks' plans, and every nearby
// week's pending suggestions.
const spacingWeeks = 4

// Learning reads the household's feedback events for learningWeeks (the
// provider's window) and at most learningEventLimit of them, newest first.
const (
	learningWeeks      = 26
	learningEventLimit = 5000
)

// learningEventTypes are the events learning reads, besides cooked and
// skipped meals.
var learningEventTypes = []events.Type{
	events.TypeMealSwapped, events.TypeMealRejected, events.TypeRecipePlanned, events.TypeRecipeUnplanned,
	events.TypeRecipeViewed, events.TypeRecipeRated, events.TypeAutopilotLearningReset,
}

// inputData keeps what the adapter needs to turn provider results back into
// proposals.
type inputData struct {
	byID map[string]recipes.Recipe
	// nameKeys are each recipe's ingredients' normalized names, in order,
	// when the catalog came from the cache; nil otherwise.
	nameKeys map[string][]string
	// context is the context the week was planned with.
	context ProposalContext
	// loc is the household's time zone, UTC when it has none.
	loc *time.Location
	// resetAt and resetBy are the household's last learning reset within
	// the learning window.
	resetAt time.Time
	resetBy string
}

// location is the household's time zone, UTC when it has none.
func (d inputData) location() *time.Location {
	if d.loc == nil {
		return time.UTC
	}
	return d.loc
}

// slot converts a provider slot into a proposal slot.
func (d inputData) slot(s autopilot.Slot) Slot {
	r := d.byID[s.ItemID]
	out := Slot{
		ID: string(s.Day), Day: string(s.Day), RecipeID: s.ItemID, RecipeName: r.Name, RecipeImageURL: r.ImageURL,
		CookMinutes: r.CookMinutes(), TimeBand: string(s.TimeBand), Servings: s.Servings, Score: s.Score, Signals: s.Signals,
	}
	for _, reason := range s.Reasons {
		out.Reasons = append(out.Reasons, Reason{Code: reason.Code, Text: reason.Text})
	}
	for _, b := range s.Badges {
		out.Badges = append(out.Badges, Badge(b))
	}
	return out
}

// buildInput loads the household's data and translates it into the provider's
// generic input. plan is the week being planned; its entries become fixed
// meals. device are the signals a member's device sent for the week.
func (s *Service) buildInput(ctx context.Context, householdID string, w planning.Week, profile Profile, wc WeekContext, plan planning.Plan, device DeviceSignals) (autopilot.Input, inputData, error) {
	return s.buildInputFrom(ctx, householdID, w, profile, wc, plan, device, nil)
}

// buildInputFrom is buildInput, reading the catalog through cache when it is
// set and the recipe reader can fingerprint the catalog (catalog_cache.go).
func (s *Service) buildInputFrom(
	ctx context.Context, householdID string, w planning.Week, profile Profile, wc WeekContext, plan planning.Plan,
	device DeviceSignals, cache *catalogCache,
) (autopilot.Input, inputData, error) {
	scanner, _ := s.recipes.(catalogScanner)
	if scanner == nil {
		cache = nil
	}
	household, err := s.households.GetHousehold(ctx, householdID)
	if err != nil {
		return autopilot.Input{}, inputData{}, fmt.Errorf("load household: %w", err)
	}
	first := planning.Day(household.FirstDay())
	var catalog []recipes.Recipe
	type scanRead struct {
		scan catalogScan
		err  error
	}
	var scanned chan scanRead
	if cache == nil {
		if catalog, err = s.recipes.Catalog(ctx, householdID); err != nil {
			return autopilot.Input{}, inputData{}, fmt.Errorf("load catalog: %w", err)
		}
	} else {
		// The catalog is the largest read; it runs alongside the others.
		scanned = make(chan scanRead, 1)
		go func() {
			var r scanRead
			r.scan, r.err = cache.scan(ctx, scanner, householdID)
			scanned <- r
		}()
	}
	overrideList, err := s.store.ListOverrides(ctx, householdID)
	if err != nil {
		return autopilot.Input{}, inputData{}, fmt.Errorf("load recipe overrides: %w", err)
	}
	ratingList, err := s.ratings.HouseholdRatings(ctx, householdID)
	if err != nil {
		return autopilot.Input{}, inputData{}, fmt.Errorf("load ratings: %w", err)
	}
	// Learning's reads run alongside the rest, so they add little latency.
	type learningRead struct {
		feedback []events.Event
		busy     []string
		err      error
	}
	learningDone := make(chan learningRead, 1)
	go func() {
		var r learningRead
		r.feedback, r.err = s.events.List(ctx, events.Query{
			HouseholdID: householdID, Types: learningEventTypes,
			Since: w.StartOn(first).AddDate(0, 0, -7*learningWeeks), Limit: learningEventLimit, Newest: true,
		})
		if r.err != nil {
			r.err = fmt.Errorf("load feedback events: %w", r.err)
		} else if r.busy, r.err = s.store.BusyWeeks(ctx, householdID, w.AddWeeks(-historyWeeks).String(), w.AddWeeks(-1).String()); r.err != nil {
			r.err = fmt.Errorf("load busy weeks: %w", r.err)
		}
		learningDone <- r
	}()
	plans, err := s.plans.ListPlans(ctx, householdID, w.AddWeeks(-(planning.MaxRangeWeeks - 1)).String(), w.String())
	if err != nil {
		<-learningDone
		return autopilot.Input{}, inputData{}, fmt.Errorf("load plans: %w", err)
	}
	// The coming weeks' plans and the other weeks' pending suggestions keep
	// meals apart: without them every future week suggests the same five
	// (decision 642).
	ahead, err := s.plans.ListPlans(ctx, householdID, w.AddWeeks(1).String(), w.AddWeeks(spacingWeeks).String())
	if err != nil {
		<-learningDone
		return autopilot.Input{}, inputData{}, fmt.Errorf("load coming plans: %w", err)
	}
	pending, err := s.store.PendingProposals(ctx, householdID, w.AddWeeks(-spacingWeeks).String(), w.AddWeeks(spacingWeeks).String())
	if err != nil {
		<-learningDone
		return autopilot.Input{}, inputData{}, fmt.Errorf("load other weeks' suggestions: %w", err)
	}
	outcomes, err := s.events.List(ctx, events.Query{
		HouseholdID: householdID, Types: []events.Type{events.TypeRecipeCooked, events.TypeRecipeSkipped},
		Since: w.StartOn(first).AddDate(0, 0, -7*historyWeeks), Limit: events.MaxListLimit,
	})
	if err != nil {
		<-learningDone
		return autopilot.Input{}, inputData{}, fmt.Errorf("load cooked and skipped events: %w", err)
	}
	learningRes := <-learningDone
	if learningRes.err != nil {
		return autopilot.Input{}, inputData{}, learningRes.err
	}
	feedback, busyList := learningRes.feedback, learningRes.busy
	busy := make(map[string]bool, len(busyList))
	for _, week := range busyList {
		busy[week] = true
	}

	overrides := make(map[string]RecipeOverride, len(overrideList))
	for _, o := range overrideList {
		overrides[o.RecipeID] = o
	}
	in := autopilot.Input{
		HouseholdID: householdID,
		Week:        w.String(),
		Preferences: profile.preferences(household.DefaultServings),
		Context:     wc.providerContext(s.pantryLow(ctx, householdID), s.pantryOnHand(ctx, householdID, s.now().In(householdLocation(household.TimeZone)))),
		WeekStart:   autopilot.Day(first),
	}
	bands := profile.bands()
	var prepared []catalogRecipe
	if scanned != nil {
		r := <-scanned
		if r.err != nil {
			return autopilot.Input{}, inputData{}, fmt.Errorf("load catalog: %w", r.err)
		}
		prepared = cache.prepare(r.scan, overrides, bands)
	} else {
		prepared = make([]catalogRecipe, len(catalog))
		for i, r := range catalog {
			prepared[i].recipe = r
			if r.IsAddon {
				continue
			}
			var o *RecipeOverride
			if found, ok := overrides[r.ID]; ok {
				o = &found
			}
			prepared[i].item = attributes(r, o, bands).item(r)
		}
	}
	data := inputData{byID: make(map[string]recipes.Recipe, len(prepared)), context: weekContext(w, first, household.TimeZone, household.OrderDay, device)}
	data.context.apply(&in.Context)
	// The pantry items the household asked to use this week (decision 773).
	if chosen := s.chosenOnHand(ctx, householdID, w.String()); len(chosen) > 0 {
		servings := in.Context.Servings
		if servings <= 0 {
			servings = in.Preferences.DefaultServings
		}
		in.Context.OnHand = withChosen(in.Context.OnHand, chosen, prepared, servings)
	}
	addonIDs := map[string]bool{}
	for _, cr := range prepared {
		r := cr.recipe
		if r.IsAddon {
			addonIDs[r.ID] = true
			continue
		}
		in.Catalog = append(in.Catalog, cr.item)
		data.byID[r.ID] = r
		if cr.nameKeys != nil {
			if data.nameKeys == nil {
				data.nameKeys = make(map[string][]string, len(prepared))
			}
			data.nameKeys[r.ID] = cr.nameKeys
		}
		for _, week := range r.OrderWeeks {
			in.History = append(in.History, autopilot.Interaction{ItemID: r.ID, Kind: autopilot.KindOrdered, Week: week})
		}
	}
	for _, rating := range ratingList {
		tags := make([]string, 0, len(rating.Tags))
		for _, t := range rating.Tags {
			tags = append(tags, string(t))
		}
		var disliked []string
		for _, miss := range rating.Misses {
			if miss.Reason != ratings.MissDidntLike {
				continue
			}
			if miss.Part != "" {
				disliked = append(disliked, miss.Part)
			} else {
				disliked = append(disliked, miss.Name)
			}
		}
		in.Ratings = append(in.Ratings, autopilot.Rating{
			ItemID: rating.RecipeID, MemberID: rating.UserID, Score: rating.Score, Tags: tags, Disliked: disliked,
		})
	}
	for _, p := range plans {
		if p.Week == w {
			continue
		}
		for _, e := range p.Entries {
			in.History = append(in.History, autopilot.Interaction{ItemID: e.RecipeID, Kind: autopilot.KindPlanned, Week: p.Week.String(), Day: autopilot.Day(e.Day)})
		}
	}
	for _, p := range ahead {
		for _, e := range p.Entries {
			in.History = append(in.History, autopilot.Interaction{ItemID: e.RecipeID, Kind: autopilot.KindNearby, Week: p.Week.String(), Day: autopilot.Day(e.Day)})
		}
	}
	for _, p := range pending {
		if p.Week == w.String() {
			continue
		}
		for _, sl := range p.Slots {
			in.History = append(in.History, autopilot.Interaction{ItemID: sl.RecipeID, Kind: autopilot.KindNearby, Week: p.Week, Day: autopilot.Day(sl.Day)})
		}
	}
	loc, err := time.LoadLocation(household.TimeZone)
	if err != nil {
		loc = time.UTC
	}
	data.loc = loc
	for _, e := range outcomes {
		kind, date, reason, implicit := autopilot.KindCooked, "", "", false
		switch payload := e.Payload.(type) {
		case events.RecipeCooked:
			date, implicit = payload.Date, payload.Implicit
		case events.RecipeSkipped:
			kind, date, reason = autopilot.KindSkipped, payload.Date, payload.Reason
		}
		day, err := time.Parse(time.DateOnly, date)
		dated := err == nil
		if !dated {
			day = e.OccurredAt.In(loc)
		}
		week := e.Week
		if week == "" {
			week = planning.WeekOfOn(day, first).String()
		}
		// A cooked meal's weekday teaches the day's habits (decision 724).
		// An implicit cook is the week ending, not a night anyone cooked.
		var weekday autopilot.Day
		if kind == autopilot.KindCooked && !implicit && (dated || !e.OccurredAt.IsZero()) {
			weekday = weekdayOf(day)
		}
		in.History = append(in.History, autopilot.Interaction{ItemID: e.RecipeID, Kind: kind, Week: week, Day: weekday, Reason: reason, At: e.OccurredAt, Busy: busy[week], Implicit: implicit})
	}
	s.addFeedback(&in, &data, feedback, loc, first)
	for _, e := range plan.Entries {
		// Add-ons (a pairing's garlic bread) go with a meal; they don't take
		// its day or count as a meal.
		if addonIDs[e.RecipeID] {
			continue
		}
		in.Fixed = append(in.Fixed, autopilot.Assignment{ItemID: e.RecipeID, Day: autopilot.Day(e.Day)})
	}
	return in, data, nil
}

// addFeedback turns the household's feedback events into interactions the
// provider learns from, and finds the last learning reset. Events are newest
// first; when the read hit its limit, learning starts at the oldest event
// read, so a reset that fell past the limit can't let older feedback back in.
func (s *Service) addFeedback(in *autopilot.Input, data *inputData, list []events.Event, loc *time.Location, first planning.Day) {
	if len(list) >= learningEventLimit {
		in.LearningSince = list[len(list)-1].OccurredAt
	}
	for _, e := range list {
		week := e.Week
		if week == "" {
			week = planning.WeekOfOn(e.OccurredAt.In(loc), first).String()
		}
		h := autopilot.Interaction{ItemID: e.RecipeID, Week: week, At: e.OccurredAt}
		switch payload := e.Payload.(type) {
		case events.AutopilotLearningReset:
			if data.resetAt.IsZero() {
				data.resetAt, data.resetBy = e.OccurredAt, e.UserID
				if e.OccurredAt.After(in.LearningSince) {
					in.LearningSince = e.OccurredAt
				}
			}
			continue
		case events.MealSwapped:
			// The event's recipe is the one Autopilot offered next; only the
			// meal swapped out was the member's choice.
			h.ItemID, h.Kind = payload.PreviousRecipeID, autopilot.KindSwappedOut
		case events.MealRejected:
			h.Kind = autopilot.KindRejected
		case events.RecipePlanned:
			if payload.Origin != string(planning.OriginAutopilot) {
				continue
			}
			h.Kind = autopilot.KindAccepted
		case events.RecipeUnplanned:
			if payload.Origin != string(planning.OriginAutopilot) {
				continue
			}
			h.Kind = autopilot.KindRejected
		case events.RecipeViewed:
			// Seeing a meal on the plan isn't interest in it.
			if payload.Surface == "plan" {
				continue
			}
			h.Kind = autopilot.KindViewed
		case events.RecipeRated:
			h.Kind, h.Score = autopilot.KindRated, payload.Score
		default:
			continue
		}
		if h.ItemID != "" {
			in.History = append(in.History, h)
		}
	}
}

// householdLocation is the time zone named, UTC when it is empty or unknown.
func householdLocation(name string) *time.Location {
	loc, err := time.LoadLocation(name)
	if err != nil {
		return time.UTC
	}
	return loc
}

// pantryLow returns the names of pantry items running low. The pantry is an
// optional, cheap signal: failures are logged and ignored.
func (s *Service) pantryLow(ctx context.Context, householdID string) []string {
	if s.pantry == nil {
		return nil
	}
	items, err := s.pantry.List(ctx, householdID, pantry.ListQuery{Status: string(pantry.StatusLow)})
	if err != nil {
		s.logger.WarnContext(ctx, "load low pantry items for autopilot", "householdId", householdID, "error", err)
		return nil
	}
	var names []string
	for _, it := range items {
		if name := normalizeValue(it.DisplayName); name != "" && !slices.Contains(names, name) {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

// pantryOnHand is what the household has in stock to cook with, weighted by
// how much using it matters: meat and anything frozen most, then produce,
// dairy, bread, and the rest. Staples (salt, oil) and spices are left out,
// since nearly every meal uses them. Something expiring within a few days
// counts more. Like pantryLow, failures are logged and ignored.
func (s *Service) pantryOnHand(ctx context.Context, householdID string, now time.Time) []autopilot.OnHand {
	if s.pantry == nil {
		return nil
	}
	items, err := s.pantry.List(ctx, householdID, pantry.ListQuery{Status: string(pantry.StatusInStock)})
	if err != nil {
		s.logger.WarnContext(ctx, "load pantry items for autopilot", "householdId", householdID, "error", err)
		return nil
	}
	return onHandFrom(items, now)
}

// onHandWeights is how much using an ingredient of each category matters.
var onHandWeights = map[string]float64{
	ingredients.CategoryMeatSeafood: 1,
	ingredients.CategoryProduce:     0.7,
	ingredients.CategoryDairyEggs:   0.5,
	ingredients.CategoryBakery:      0.4,
	ingredients.CategoryDeli:        0.4,
}

// onHandFrom weighs the items in stock. An item whose date is before today in
// now's time zone (expired, or past its best-by date) is not on hand, by the
// pantry's own rule (pantry.Expired). A date of today or later still counts,
// and from 0 to 5 days out it gets the use-it-up boost.
func onHandFrom(items []pantry.Item, now time.Time) []autopilot.OnHand {
	var out []autopilot.OnHand
	seen := map[string]bool{}
	today := now.Format(pantry.DateLayout)
	todayDate, _ := time.Parse(pantry.DateLayout, today)
	for _, it := range items {
		if pantry.Expired(it, today) {
			continue
		}
		name := normalizeValue(it.DisplayName)
		if name == "" || it.IsStaple || seen[name] ||
			it.Category == ingredients.CategorySpices || it.Category == ingredients.CategoryBeverages {
			continue
		}
		seen[name] = true
		weight, ok := onHandWeights[it.Category]
		if !ok {
			weight = 0.2
		}
		frozen := it.Storage == pantry.StorageFreezer
		if frozen {
			weight = 1
		} else if expires, err := time.Parse(pantry.DateLayout, it.ExpiresOn); err == nil && expires.Sub(todayDate) < 5*24*time.Hour {
			weight = min(1, weight+0.3)
		}
		out = append(out, autopilot.OnHand{Name: name, Weight: weight, Label: onHandLabel(it, frozen)})
	}
	slices.SortFunc(out, func(a, b autopilot.OnHand) int { return strings.Compare(a.Name, b.Name) })
	return out
}

// onHandLabel names an ingredient in a reason: "your frozen ground pork",
// "your poblano peppers" (four of them), "your sour cream".
func onHandLabel(it pantry.Item, frozen bool) string {
	name := strings.ToLower(strings.TrimSpace(it.DisplayName))
	if (it.Unit == "count" || it.Unit == "") && it.Quantity != "" && it.Quantity != "1" && !strings.HasSuffix(name, "s") {
		name += "s"
	}
	if frozen {
		return "your frozen " + name
	}
	return "your " + name
}

// inputsHash fingerprints a provider request: identical inputs, attempt, and
// avoid list give the same hash.
func inputsHash(v any) string {
	data, err := json.Marshal(v)
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:8])
}

// newID returns a random 24-hex-digit identifier, the same shape as the
// ObjectIDs used elsewhere in the API.
func newID() string {
	var b [12]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

// weekdayOf is t's weekday as Autopilot names it.
func weekdayOf(t time.Time) autopilot.Day {
	return autopilot.Days[(int(t.Weekday())+6)%7]
}
