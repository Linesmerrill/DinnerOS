package planning

import (
	"context"
	"fmt"
	"log/slog"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/notifications"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
)

// This file holds the thaw reminder: on the day a frozen pantry item is
// needed, a nudge to move it to the fridge
// (docs/pantry-usage.md#thaw-reminders).
//
// The freezer only works if something takes the food out of it in time. A
// four-pound pork loin sealed in March is not dinner on a Thursday unless
// somebody remembers on Thursday morning, and "I'll remember" is exactly the
// thing that fails.
//
// Like the grocery order reminder, nothing is stored. "Is a frozen item
// needed today, and has it long enough to thaw?" is a question about today,
// answered from facts that are stored: the week's plan, its recipes'
// ingredients, and what is in the freezer. The reminder is derived on read
// and, for a phone that is closed, by the hourly sweep (cmd/sendreminders).
//
// The household chooses the hour (households.Household.ThawReminderHour,
// default 6am), because a reminder that arrives after the errand is useless
// and one that arrives at 4am is worse than useless.

// DinnerHour is the local hour a planned meal is assumed to be eaten. It is
// the only guess in the model, and it is the one the advice is anchored to:
// "take it out by 2pm" means "about four hours before dinner".
const DinnerHour = 18

// HouseholdSource reads a household's time zone, week start and thaw
// reminder hour. *households.Service implements it.
type HouseholdSource interface {
	GetHousehold(ctx context.Context, id string) (households.Household, error)
}

// FrozenSource lists a household's in-stock freezer items with their thaw
// estimates. *pantry.Service implements it.
type FrozenSource interface {
	FrozenStock(ctx context.Context, householdID string) ([]pantry.FrozenItem, error)
}

// ThawNotifier creates household notifications. *notifications.Service
// implements it.
type ThawNotifier interface {
	Create(ctx context.Context, in notifications.New) (notifications.Notification, bool, error)
}

// WithFreezer makes the planner answer thaw reminders from source, for the
// household read through hh, and returns s. Without all three the reminder
// is simply off, which keeps the rest of planning working.
func (s *Service) WithFreezer(source FrozenSource, hh HouseholdSource, notifier ThawNotifier) *Service {
	s.frozen, s.households, s.thawNotifier = source, hh, notifier
	return s
}

// ThawItem is one frozen item a meal planned for Date needs.
type ThawItem struct {
	ItemID string
	Name   string
	// FrozenOn is the date on the bag's label ("2026-09-27"), or "" for an
	// item frozen before labels were suggested.
	FrozenOn string
	// Date is the calendar date of the meal, in the household's time zone.
	Date string
	// Recipes are the planned meals that need it, by name.
	Recipes []string
	// Hours is the thaw estimate for one portion; Measured is false when it
	// is the category default rather than a weight calculation.
	Hours    int
	Measured bool
	// MoveBy is the local time to put it in the fridge ("14:00"), DinnerHour
	// less Hours. Overnight is true when that time has already passed today,
	// which is the usual case for anything that takes longer than a workday:
	// the honest advice is then "this morning".
	MoveBy    string
	Overnight bool
	// Summary is ready to show.
	Summary string
}

// ThawDue is what a household should move to the fridge today.
type ThawDue struct {
	HouseholdID string
	Date        string
	// Hour is the household's thaw reminder hour.
	Hour int
	// Items are today's frozen items, by name. Never nil.
	Items []ThawItem

	// diag records what the check saw and dropped, for the sweep's log line.
	diag thawDiag
}

// thawDiag is the thaw check's working, kept so a missed reminder can be
// diagnosed from the logs. It holds ids, counts and keys, never names.
type thawDiag struct {
	stock, today, answered, tooLate int
	// matched are the ingredient keys a freezer bag was found for.
	matched []string
	// noMatch are today's recipe line keys with no freezer bag.
	noMatch []string
	// keptOut are matched keys held back because a bag's meals were kept out.
	keptOut []string
}

// ThawDue returns the frozen pantry items today's planned meals need. It is
// empty, without error, when the household has no freezer stock, no meals
// today, or nothing in common between them.
func (s *Service) ThawDue(ctx context.Context, householdID string) (ThawDue, error) {
	if householdID == "" {
		return ThawDue{}, errHouseholdRequired
	}
	out := ThawDue{HouseholdID: householdID, Items: []ThawItem{}}
	if s.frozen == nil || s.households == nil {
		return out, nil
	}
	hh, err := s.households.GetHousehold(ctx, householdID)
	if err != nil {
		return ThawDue{}, fmt.Errorf("get household: %w", err)
	}
	now := s.now().In(thawLocation(hh.TimeZone))
	out.Date, out.Hour = now.Format(time.DateOnly), hh.ThawHour()

	stock, err := s.frozen.FrozenStock(ctx, householdID)
	if err != nil {
		return ThawDue{}, fmt.Errorf("list frozen pantry items: %w", err)
	}
	out.diag.stock = len(stock)
	if len(stock) == 0 {
		return out, nil
	}
	first := Day(hh.FirstDay())
	plan, err := s.Get(ctx, householdID, WeekOfOn(now, first).String())
	if err != nil {
		return ThawDue{}, fmt.Errorf("load plan: %w", err)
	}
	// A meal already cooked or skipped needs nothing thawed (decision 636).
	answered := s.answeredEntries(ctx, householdID, plan)
	var today []Entry
	var todayIDs []string
	for _, e := range plan.Entries {
		if plan.DateOf(e.Day) == out.Date && !answered[e.ID] {
			today = append(today, e)
			todayIDs = append(todayIDs, e.RecipeID)
		}
	}
	for _, e := range plan.Entries {
		if plan.DateOf(e.Day) == out.Date && answered[e.ID] {
			out.diag.answered++
		}
	}
	out.diag.today = len(todayIDs)
	if len(todayIDs) == 0 {
		return out, nil
	}
	byID, err := s.recipesByID(ctx, householdID, todayIDs)
	if err != nil {
		return ThawDue{}, err
	}
	// The meals as they'll be cooked: a swapped protein ("Chicken Breast
	// Strips" for the card's thighs) is the bag to thaw.
	var entries []Entry
	var selections []grocery.RecipeSelection
	customized := false
	for _, e := range today {
		r, ok := byID[e.RecipeID]
		if !ok {
			continue
		}
		entries = append(entries, e)
		selections = append(selections, grocery.RecipeSelection{
			RecipeID: r.ID, RecipeName: r.Name, RecipeServings: e.Servings, TargetServings: e.Servings,
			Lines: groceryLines(r, e.Servings),
		})
		customized = customized || len(e.Customizations) > 0
	}
	if customized && s.customizations != nil {
		if swapped, err := s.customizations.CustomizeGrocery(ctx, householdID, entries, selections); err == nil {
			selections = swapped
		} else {
			s.logger.WarnContext(ctx, "thaw: apply meal customizations", "error", err)
		}
	}
	// With two bags of the same meat, the oldest one is the one to thaw:
	// first in, first out, and the one the member's label says to grab.
	byKey := map[string]pantry.FrozenItem{}
	for _, f := range stock {
		for _, key := range f.Keys {
			if have, ok := byKey[key]; ok && have.Item.FrozenOn <= f.Item.FrozenOn {
				continue
			}
			byKey[key] = f
		}
	}

	// A bag frozen from this week's groceries is for later: the week's meals
	// were kept out of the pack first and are in the fridge, so nothing of
	// that ingredient needs thawing for them, from this bag or an older one.
	keptOut := map[string]bool{}
	for _, f := range stock {
		// A row with older stock under the new bag is not covered: the meals
		// were kept out of this week's pack, not out of what was there before.
		if f.Item.KeptOutThrough != "" && out.Date <= f.Item.KeptOutThrough && f.Item.OlderFrozenOn == "" {
			for _, key := range f.Keys {
				keptOut[key] = true
			}
		}
	}

	needed := map[string]*ThawItem{}
	for _, sel := range selections {
		for _, line := range sel.Lines {
			key := line.IngredientKey
			f, ok := byKey[key]
			if !ok {
				key = thawKey("", line.Name)
				f, ok = byKey[key]
			}
			if !ok {
				// "Pork" in the freezer is the "Ground Pork" a recipe asks for.
				if f, ok = looseThawMatch(stock, line); !ok {
					if !slices.Contains(out.diag.noMatch, key) {
						out.diag.noMatch = append(out.diag.noMatch, key)
					}
					continue
				}
				key = f.Keys[0]
			}
			if keptOut[key] {
				if !slices.Contains(out.diag.keptOut, key) {
					out.diag.keptOut = append(out.diag.keptOut, key)
				}
				continue
			}
			if !slices.Contains(out.diag.matched, key) {
				out.diag.matched = append(out.diag.matched, key)
			}
			item := needed[f.Item.ID]
			if item == nil {
				item = newThawItem(f, out.Date, now)
				needed[f.Item.ID] = item
			}
			if !slices.Contains(item.Recipes, sel.RecipeName) {
				item.Recipes = append(item.Recipes, sel.RecipeName)
			}
		}
	}
	// Past late morning a bag that needed to go in this morning can't thaw by
	// dinner: "Move it to the fridge this morning" at 7 PM helps no one.
	for id, item := range needed {
		if item.Overnight && now.Hour() >= thawTooLateHour {
			delete(needed, id)
			out.diag.tooLate++
		}
	}
	for _, item := range needed {
		sort.Strings(item.Recipes)
		item.Summary = thawSummary(*item)
		out.Items = append(out.Items, *item)
	}
	sort.Slice(out.Items, func(i, j int) bool {
		if !strings.EqualFold(out.Items[i].Name, out.Items[j].Name) {
			return strings.ToLower(out.Items[i].Name) < strings.ToLower(out.Items[j].Name)
		}
		return out.Items[i].ItemID < out.Items[j].ItemID
	})
	return out, nil
}

// thawTooLateHour is when a reminder to move a bag "this morning" stops
// being worth sending.
const thawTooLateHour = 11

// WithOutcomes lets thaw reminders skip meals already cooked or skipped, and
// returns s.
func (s *Service) WithOutcomes(events EventLister) *Service {
	s.outcomes = events
	return s
}

// answeredEntries are the plan's entries a member marked cooked or skipped.
// A failed lookup answers none: the reminder still goes out.
func (s *Service) answeredEntries(ctx context.Context, householdID string, p Plan) map[string]bool {
	out := map[string]bool{}
	if s.outcomes == nil {
		return out
	}
	start, err := time.Parse(time.DateOnly, p.DateOf(p.First()))
	if err != nil {
		return out
	}
	list, err := s.outcomes.List(ctx, events.Query{
		HouseholdID: householdID, Types: []events.Type{events.TypeRecipeCooked, events.TypeRecipeSkipped},
		Since: start.Add(-outcomeLookback),
	})
	if err != nil {
		s.logger.WarnContext(ctx, "thaw: load meal outcomes", "error", err)
		return out
	}
	for _, e := range list {
		switch p := e.Payload.(type) {
		case events.RecipeCooked:
			out[p.EntryID] = p.EntryID != ""
		case events.RecipeSkipped:
			out[p.EntryID] = p.EntryID != ""
		}
	}
	return out
}

// thawKey is the grocery key a recipe ingredient answers to, matching
// pantry.FrozenItem.Keys.
func thawKey(ingredientID, name string) string {
	if ingredientID != "" {
		return ingredientID
	}
	return unnamedKeyPrefix + ingredients.NormalizeName(name)
}

// thawNoise are words that say how a name was written, not what it is.
var thawNoise = map[string]bool{
	"oz": true, "ounce": true, "ounces": true, "lb": true, "lbs": true, "pound": true, "pounds": true,
	"g": true, "kg": true, "pkg": true, "package": true, "pack": true, "bag": true, "frozen": true,
	"fresh": true, "raw": true, "organic": true, "of": true, "x": true,
}

// thawWords is a name's meaningful words: no amounts, sizes or packaging.
func thawWords(name string) []string {
	var out []string
	for _, w := range strings.Fields(ingredients.NormalizeName(name)) {
		if thawNoise[w] || strings.Trim(w, "0123456789") == "" {
			continue
		}
		out = append(out, w)
	}
	return out
}

// looseThawMatch finds the freezer item a meat line means when the names
// differ only by detail: "Pork", "ground pork 1 lb" and "Ground Pork" are one
// bag. It is limited to meat and seafood, where a missed reminder costs a
// dinner and the names are short, and it needs every word of the shorter name
// to be in the longer one. Of several, the oldest bag wins.
func looseThawMatch(stock []pantry.FrozenItem, line grocery.Line) (pantry.FrozenItem, bool) {
	if line.Category != ingredients.CategoryMeatSeafood {
		return pantry.FrozenItem{}, false
	}
	want := thawWords(line.Name)
	if len(want) == 0 {
		return pantry.FrozenItem{}, false
	}
	var best pantry.FrozenItem
	found := false
	for _, f := range stock {
		have := thawWords(f.Item.DisplayName)
		if len(have) == 0 {
			continue
		}
		short, long := want, have
		if len(short) > len(long) {
			short, long = long, short
		}
		all := true
		for _, w := range short {
			all = all && slices.Contains(long, w)
		}
		if all && (!found || f.Item.FrozenOn < best.Item.FrozenOn) {
			best, found = f, true
		}
	}
	return best, found
}

// cmpOr is first unless it is empty.
func cmpOr(first, second string) string {
	if first != "" {
		return first
	}
	return second
}

func newThawItem(f pantry.FrozenItem, date string, now time.Time) *ThawItem {
	item := &ThawItem{
		ItemID: f.Item.ID, Name: f.Item.DisplayName, FrozenOn: cmpOr(f.Item.OlderFrozenOn, f.Item.FrozenOn), Date: date,
		Hours: f.Thaw.Hours, Measured: f.Thaw.Measured,
	}
	moveBy := time.Date(now.Year(), now.Month(), now.Day(), DinnerHour, 0, 0, 0, now.Location()).
		Add(-time.Duration(f.Thaw.Hours) * time.Hour)
	item.MoveBy = moveBy.Format("15:04")
	item.Overnight = !moveBy.After(now)
	return item
}

// labelDate is a bag label's date as written on it, "Sep 27", or "".
func labelDate(date string) string {
	t, err := time.Parse(pantry.DateLayout, date)
	if err != nil {
		return ""
	}
	return t.Format("Jan 2")
}

// thawSummary is what a member reads, one idea per sentence: what it's for,
// how long it takes, and when to move it. When the clock has already passed
// the move-by time it says to do it this morning, rather than pretending the
// deadline is still ahead.
func thawSummary(item ThawItem) string {
	var b strings.Builder
	label := labelDate(item.FrozenOn)
	switch {
	case label != "" && len(item.Recipes) > 0:
		fmt.Fprintf(&b, "Grab the %s bag dated %s. It’s for %s tonight. ",
			item.Name, label, strings.Join(item.Recipes, " and "))
	case label != "":
		fmt.Fprintf(&b, "Grab the %s bag dated %s. ", item.Name, label)
	case len(item.Recipes) > 0:
		fmt.Fprintf(&b, "%s is for %s tonight. ", item.Name, strings.Join(item.Recipes, " and "))
	}
	fmt.Fprintf(&b, "It takes %s to thaw in the fridge.", hoursText(item.Hours))
	if item.Overnight {
		b.WriteString(" Move it to the fridge this morning.")
		return b.String()
	}
	fmt.Fprintf(&b, " Move it to the fridge by %s.", clockText(item.MoveBy))
	return b.String()
}

func hoursText(hours int) string {
	switch {
	case hours == 1:
		return "about an hour"
	case hours < 24:
		return fmt.Sprintf("about %d hours", hours)
	case hours < 36:
		return "about a day"
	}
	return "a day or two"
}

// clockText turns "14:00" into "2 PM", and "14:30" into "2:30 PM".
func clockText(hhmm string) string {
	t, err := time.Parse("15:04", hhmm)
	if err != nil {
		return hhmm
	}
	if t.Minute() == 0 {
		return t.Format("3 PM")
	}
	return t.Format("3:04 PM")
}

func thawLocation(name string) *time.Location {
	if loc, err := time.LoadLocation(name); err == nil {
		return loc
	}
	return time.UTC
}

// thawDedupeKey is unique per household, item, and day, so however often
// notifications are read, the bell holds one reminder per item per day.
func thawDedupeKey(date, itemID string) string { return "pantry.thaw:" + date + ":" + itemID }

// Refresh creates today's thaw reminders once the household's reminder hour
// has arrived. It implements notifications.Refresher, so reading the bell
// brings them up to date, and the hourly sweep does the same for a phone
// nobody opened.
//
// It is idempotent: the dedupe key is the day and the item.
func (s *Service) Refresh(ctx context.Context, householdID string) error {
	if s.thawNotifier == nil || s.frozen == nil || s.households == nil {
		return nil
	}
	due, err := s.ThawDue(ctx, householdID)
	if err != nil {
		return err
	}
	hh, err := s.households.GetHousehold(ctx, householdID)
	if err != nil {
		return fmt.Errorf("get household: %w", err)
	}
	// Before the household's hour there is nothing to say yet; the errand is
	// theirs to do when they are up.
	beforeHour := s.now().In(thawLocation(hh.TimeZone)).Hour() < due.Hour
	d := due.diag
	logger := s.logger
	if logger == nil {
		logger = slog.Default()
	}
	logger.InfoContext(ctx, "thaw check",
		"householdId", householdID, "date", due.Date, "hour", due.Hour,
		"freezerItems", d.stock, "mealsToday", d.today, "mealsAnswered", d.answered,
		"matchedKeys", d.matched, "droppedNoMatch", d.noMatch, "droppedKeptOut", d.keptOut,
		"droppedTooLate", d.tooLate, "beforeHour", beforeHour, "due", len(due.Items))
	if len(due.Items) == 0 || beforeHour {
		return nil
	}
	for _, item := range due.Items {
		if _, _, err := s.thawNotifier.Create(ctx, notifications.New{
			HouseholdID: householdID,
			Type:        notifications.TypePantryThaw,
			Title:       "Take " + item.Name + " out to thaw",
			Body:        item.Summary,
			Subject:     notifications.Subject{Kind: notifications.SubjectPantryItem, ID: item.ItemID},
			DedupeKey:   thawDedupeKey(item.Date, item.ItemID),
		}); err != nil {
			return fmt.Errorf("create thaw reminder notification: %w", err)
		}
	}
	return nil
}

// StillRelevant reports whether a thaw reminder is still worth pushing: the
// item is still frozen and still needed today. A reminder that waited out the
// night isn't pushed after the meal was moved or the item taken out. Other
// notification types are not the planner's to judge. It implements
// push.Relevance.
func (s *Service) StillRelevant(ctx context.Context, n notifications.Notification) (bool, error) {
	if n.Type != notifications.TypePantryThaw {
		return true, nil
	}
	due, err := s.ThawDue(ctx, n.HouseholdID)
	if err != nil {
		return true, err
	}
	for _, item := range due.Items {
		if item.ItemID == n.Subject.ID {
			return true, nil
		}
	}
	return false, nil
}
