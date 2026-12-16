package planning

import (
	"bytes"
	"context"
	"log/slog"
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/notifications"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// testNow is 2026-09-15 18:30 UTC, which in Denver is 12:30 on Tuesday the
// 15th — inside week 2026-W38 for a Monday-start household.
const thawDate = "2026-09-15"

type fakeHouseholds struct{ hh households.Household }

func (f fakeHouseholds) GetHousehold(context.Context, string) (households.Household, error) {
	return f.hh, nil
}

type fakeFreezer struct{ items []pantry.FrozenItem }

func (f fakeFreezer) FrozenStock(context.Context, string) ([]pantry.FrozenItem, error) {
	return f.items, nil
}

type fakeThawNotifier struct{ created []notifications.New }

func (f *fakeThawNotifier) Create(_ context.Context, in notifications.New) (notifications.Notification, bool, error) {
	f.created = append(f.created, in)
	return notifications.Notification{ID: "n" + in.DedupeKey, HouseholdID: in.HouseholdID}, true, nil
}

func frozenChicken() pantry.FrozenItem {
	item := pantry.Item{
		ID: "66e5a1f2c3b4a5d6e7f84001", HouseholdID: hhAda, IngredientID: ingChicken,
		DisplayName: "Chicken Thighs", Category: "meat-seafood",
		Quantity: "32", Unit: "oz", Status: pantry.StatusInStock, Storage: pantry.StorageFreezer, Portions: 2,
	}
	return pantry.FrozenItem{Item: item, Keys: []string{ingChicken}, Thaw: pantry.ThawFor(item)}
}

func thawService(t *testing.T, hour *int, stock ...pantry.FrozenItem) (*Service, *fakeThawNotifier) {
	t.Helper()
	svc, reader := newTestService(t, newMemoryStore())
	reader.put(newChickenRecipe())
	notifier := &fakeThawNotifier{}
	hh := households.Household{
		ID: hhAda, Name: "Ada's", TimeZone: "America/Denver", WeekStartsOn: "mon", ThawReminderHour: hour,
	}
	svc.WithFreezer(fakeFreezer{items: stock}, fakeHouseholds{hh: hh}, notifier)
	return svc, notifier
}

func TestThawDueFindsTodaysFrozenIngredient(t *testing.T) {
	ctx := context.Background()
	svc, _ := thawService(t, nil, frozenChicken())
	// Tuesday is today in Denver.
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})

	due, err := svc.ThawDue(ctx, hhAda)
	if err != nil {
		t.Fatalf("ThawDue: %v", err)
	}
	if due.Date != thawDate {
		t.Fatalf("Date = %q, want %q", due.Date, thawDate)
	}
	if due.Hour != households.DefaultThawReminderHour {
		t.Errorf("Hour = %d, want the default %d", due.Hour, households.DefaultThawReminderHour)
	}
	if len(due.Items) != 1 {
		t.Fatalf("%d items, want the chicken", len(due.Items))
	}
	item := due.Items[0]
	// 32 oz in two portions is a pound a portion: five hours in the fridge.
	if item.Hours != 5 || !item.Measured {
		t.Errorf("thaw = %d hours (measured %v), want 5", item.Hours, item.Measured)
	}
	if item.MoveBy != "13:00" {
		t.Errorf("MoveBy = %q, want 13:00: five hours before the %d:00 dinner", item.MoveBy, DinnerHour)
	}
	if item.Overnight {
		t.Error("Overnight = true, want false: it is 12:30 and the deadline is 13:00")
	}
	if len(item.Recipes) != 1 || item.Recipes[0] != "Roast Chicken Thighs" {
		t.Errorf("Recipes = %v, want the meal that needs it", item.Recipes)
	}
	if item.Summary == "" {
		t.Error("Summary is empty; it is the notification body")
	}
}

// A meal on another day isn't today's problem.
func TestThawDueIgnoresOtherDays(t *testing.T) {
	svc, _ := thawService(t, nil, frozenChicken())
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "fri", Servings: 2})
	due, err := svc.ThawDue(context.Background(), hhAda)
	if err != nil {
		t.Fatalf("ThawDue: %v", err)
	}
	if len(due.Items) != 0 {
		t.Errorf("%d items, want none: Friday's meal is not today's errand", len(due.Items))
	}
}

// Nothing in the freezer means nothing to take out, whatever is planned.
func TestThawDueWithAnEmptyFreezer(t *testing.T) {
	svc, _ := thawService(t, nil)
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})
	due, err := svc.ThawDue(context.Background(), hhAda)
	if err != nil {
		t.Fatalf("ThawDue: %v", err)
	}
	if len(due.Items) != 0 {
		t.Errorf("%d items, want none", len(due.Items))
	}
}

func TestRefreshWaitsForTheHouseholdsHour(t *testing.T) {
	ctx := context.Background()
	// 22:00 local is after 12:30, so the reminder hasn't come round yet.
	svc, notifier := thawService(t, ptr(22), frozenChicken())
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})
	if err := svc.Refresh(ctx, hhAda); err != nil {
		t.Fatalf("Refresh: %v", err)
	}
	if len(notifier.created) != 0 {
		t.Fatalf("%d notifications before the household's hour, want none", len(notifier.created))
	}

	// 6am has long passed by 12:30, so the reminder is due.
	svc, notifier = thawService(t, ptr(6), frozenChicken())
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})
	if err := svc.Refresh(ctx, hhAda); err != nil {
		t.Fatalf("Refresh: %v", err)
	}
	if len(notifier.created) != 1 {
		t.Fatalf("%d notifications, want 1", len(notifier.created))
	}
	n := notifier.created[0]
	switch {
	case n.Type != notifications.TypePantryThaw:
		t.Errorf("Type = %q, want %q", n.Type, notifications.TypePantryThaw)
	case n.Subject.Kind != notifications.SubjectPantryItem:
		t.Errorf("Subject.Kind = %q, want %q", n.Subject.Kind, notifications.SubjectPantryItem)
	case n.DedupeKey != "pantry.thaw:"+thawDate+":"+frozenChicken().Item.ID:
		t.Errorf("DedupeKey = %q, want one per item per day", n.DedupeKey)
	}
}

func TestStillRelevantOnlyJudgesThawReminders(t *testing.T) {
	ctx := context.Background()
	svc, _ := thawService(t, ptr(6), frozenChicken())
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})

	other := notifications.Notification{HouseholdID: hhAda, Type: notifications.TypeShoppingOrderDue}
	if ok, err := svc.StillRelevant(ctx, other); err != nil || !ok {
		t.Errorf("StillRelevant(order due) = %v, %v; other types are not the planner's to judge", ok, err)
	}
	mine := notifications.Notification{
		HouseholdID: hhAda, Type: notifications.TypePantryThaw,
		Subject: notifications.Subject{Kind: notifications.SubjectPantryItem, ID: frozenChicken().Item.ID},
	}
	if ok, err := svc.StillRelevant(ctx, mine); err != nil || !ok {
		t.Errorf("StillRelevant(today's item) = %v, %v; want true", ok, err)
	}
	gone := mine
	gone.Subject.ID = "66e5a1f2c3b4a5d6e7f84099"
	if ok, err := svc.StillRelevant(ctx, gone); err != nil || ok {
		t.Errorf("StillRelevant(item no longer needed) = %v, %v; want false", ok, err)
	}
}

func TestClockText(t *testing.T) {
	for in, want := range map[string]string{"14:00": "2 PM", "06:30": "6:30 AM", "nope": "nope"} {
		if got := clockText(in); got != want {
			t.Errorf("clockText(%q) = %q, want %q", in, got, want)
		}
	}
}

// Bought this week, a dinner's worth kept in the fridge and the rest frozen:
// tonight cooks from the fridge, so there is nothing to thaw — not this bag,
// and not an older bag of the same meat either.
func TestThawDueSkipsABagFrozenAfterThisWeeksMealsWereKeptOut(t *testing.T) {
	ctx := context.Background()
	fresh := frozenChicken()
	fresh.Item.ID, fresh.Item.FrozenOn, fresh.Item.KeptOutThrough = "66e5a1f2c3b4a5d6e7f84002", "2026-09-13", "2026-09-17"
	older := frozenChicken()
	older.Item.FrozenOn = "2026-08-01"
	svc, _ := thawService(t, nil, older, fresh)
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})

	due, err := svc.ThawDue(ctx, hhAda)
	if err != nil {
		t.Fatalf("ThawDue: %v", err)
	}
	if len(due.Items) != 0 {
		t.Fatalf("items = %+v, want none: tonight's chicken is in the fridge", due.Items)
	}

	// After that week, the bag is ordinary freezer stock again.
	fresh.Item.KeptOutThrough = "2026-09-14"
	svc, _ = thawService(t, nil, fresh)
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})
	if due, err = svc.ThawDue(ctx, hhAda); err != nil || len(due.Items) != 1 {
		t.Fatalf("items = %+v (%v), want the bag once its week has passed", due.Items, err)
	}
}

// The pantry has one row per ingredient, so a prep freeze of this week's pack
// lands on the row that already holds last month's bag and sets KeptOutThrough
// on all of it. A meal today that needs the older stock must still be reminded.
func TestThawDueRemindsForOlderStockUnderThisWeeksKeptOutBag(t *testing.T) {
	ctx := context.Background()
	row := frozenChicken()
	row.Item.FrozenOn, row.Item.KeptOutThrough, row.Item.OlderFrozenOn = "2026-09-13", "2026-09-17", "2026-08-01"
	svc, _ := thawService(t, nil, row)
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})

	due, err := svc.ThawDue(ctx, hhAda)
	if err != nil {
		t.Fatalf("ThawDue: %v", err)
	}
	if len(due.Items) != 1 {
		t.Fatalf("items = %+v, want the older stock to be reminded", due.Items)
	}
	if due.Items[0].FrozenOn != "2026-08-01" {
		t.Errorf("FrozenOn = %q, want the older stock's date for the label", due.Items[0].FrozenOn)
	}
}

// "Pork" or "ground pork 1 lb" in the freezer is the "Ground Pork" a recipe
// asks for, but "Pork Loin" is a different cut and "Chicken" is not pork.
func TestThawDueMatchesMeatByLooseName(t *testing.T) {
	cases := []struct {
		pantry string
		want   bool
	}{
		{"Ground Pork", true},
		{"Pork", true},
		{"ground pork 1 lb", true},
		{"Frozen Ground Pork (2 lb bag)", true},
		{"Pork Loin", false},
		{"Ground Beef", false},
		{"Chicken", false},
	}
	for _, c := range cases {
		t.Run(c.pantry, func(t *testing.T) {
			item := frozenChicken()
			item.Item.IngredientID, item.Item.DisplayName = "", c.pantry
			item.Keys = []string{pantry.UnresolvedKeyPrefix + "x"}
			svc, reader := newTestService(t, newMemoryStore())
			reader.put(porkRecipe())
			svc.WithFreezer(fakeFreezer{items: []pantry.FrozenItem{item}},
				fakeHouseholds{hh: households.Household{ID: hhAda, TimeZone: "America/Denver", WeekStartsOn: "mon"}},
				&fakeThawNotifier{})
			mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipePork, Day: "tue", Servings: 2})
			due, err := svc.ThawDue(context.Background(), hhAda)
			if err != nil {
				t.Fatalf("ThawDue: %v", err)
			}
			if got := len(due.Items) == 1; got != c.want {
				t.Errorf("%q matched = %v, want %v (items %+v)", c.pantry, got, c.want, due.Items)
			}
		})
	}
}

const recipePork = "66e5a1f2c3b4a5d6e7f81099"

func porkRecipe() recipes.Recipe {
	return recipes.Recipe{
		ID: recipePork, HouseholdID: hhAda, Name: "Pork Tacos", Servings: []int{2, 4},
		Ingredients: []recipes.RecipeIngredient{
			ingredientLine(ingPork, "Ground Pork", "meat-seafood", false, amt(2, "10", "oz"), amt(4, "20", "oz")),
		},
	}
}

const ingPork = "66e5a1f2c3b4a5d6e7f82099"

// Every sweep leaves one line that says why a reminder did or didn't go out,
// so a miss can be read from the logs. It carries ids and keys, no names.
func TestRefreshLogsWhyAMealWasDropped(t *testing.T) {
	ctx := context.Background()
	var buf bytes.Buffer
	fresh := frozenChicken()
	fresh.Item.ID, fresh.Item.FrozenOn, fresh.Item.KeptOutThrough = "66e5a1f2c3b4a5d6e7f84002", "2026-09-13", "2026-09-17"
	svc, notifier := thawService(t, nil, fresh)
	svc.logger = slog.New(slog.NewTextHandler(&buf, nil))
	mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeChicken, Day: "tue", Servings: 2})

	if err := svc.Refresh(ctx, hhAda); err != nil {
		t.Fatalf("Refresh: %v", err)
	}
	if len(notifier.created) != 0 {
		t.Fatalf("created %d reminders, want none while the meal was kept out", len(notifier.created))
	}
	line := buf.String()
	for _, want := range []string{"thaw check", "freezerItems=1", "mealsToday=1", "droppedKeptOut", "droppedKeptOut=[" + ingChicken + "]", "due=0"} {
		if !strings.Contains(line, want) {
			t.Errorf("log line %q is missing %q", line, want)
		}
	}
	if strings.Contains(line, "Chicken") {
		t.Errorf("log line %q carries a name; ids and keys only", line)
	}
}
