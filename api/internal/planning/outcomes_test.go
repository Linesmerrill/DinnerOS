package planning

import (
	"context"
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
)

type fakeOutcomes struct {
	list []events.Event
	err  error
	got  events.Query
}

func (f *fakeOutcomes) List(_ context.Context, q events.Query) ([]events.Event, error) {
	f.got = q
	return f.list, f.err
}

// One member answers "did you make it?" and every member's plan says so: the
// newest answer per entry, from the household's events.
func TestPlanCarriesEachMealsOutcome(t *testing.T) {
	outcomes := &fakeOutcomes{}
	svc, _ := newTestService(t, newMemoryStore())
	router := chi.NewRouter()
	router.Use(httpx.LimitBody(1 << 20))
	router.Route("/api/v1", NewHandler(HandlerOptions{
		Service: svc, Authorizer: testAuthorizer, Tokens: fakeTokens{}, Outcomes: outcomes,
	}).Mount)
	plan := plansPath(hhAda) + "/" + testWeek
	tacos := decodeBody[AddEntryResponse](t, do(t, router, http.MethodPost, plan+"/entries", `{"recipeId":"`+recipeTacos+`","day":"tue","servings":2}`, userAda)).Entry
	soup := decodeBody[AddEntryResponse](t, do(t, router, http.MethodPost, plan+"/entries", `{"recipeId":"`+recipeSoup+`","day":"wed","servings":2}`, userAda)).Entry
	salad := decodeBody[AddEntryResponse](t, do(t, router, http.MethodPost, plan+"/entries", `{"recipeId":"`+recipeSalad+`","day":"mon","servings":2}`, userAda)).Entry

	at := time.Date(2026, 9, 15, 19, 0, 0, 0, time.UTC)
	// Newest first, as asked: the later skip of the soup wins over an
	// earlier cook, and an event for another plan's entry is ignored.
	outcomes.list = []events.Event{
		// A member's answer beats a later assumption that the meal was made.
		{Type: events.TypeRecipeCooked, OccurredAt: at.Add(5 * time.Hour), Payload: events.RecipeCooked{EntryID: soup.ID, Implicit: true}},
		{UserID: userAda, Type: events.TypeRecipeSkipped, OccurredAt: at.Add(2 * time.Hour), Payload: events.RecipeSkipped{EntryID: soup.ID, Reason: "ate-out"}},
		{UserID: userAda, Type: events.TypeRecipeCooked, OccurredAt: at.Add(time.Hour), Payload: events.RecipeCooked{EntryID: tacos.ID}},
		{UserID: userAda, Type: events.TypeRecipeCooked, OccurredAt: at, Payload: events.RecipeCooked{EntryID: soup.ID}},
		{UserID: userAda, Type: events.TypeRecipeCooked, OccurredAt: at, Payload: events.RecipeCooked{EntryID: "elsewhere"}},
		{Type: events.TypeRecipeCooked, OccurredAt: at, Payload: events.RecipeCooked{EntryID: salad.ID, Implicit: true}},
	}
	got := decodeBody[PlanResponse](t, do(t, router, http.MethodGet, plan, "", userViewer))
	byID := map[string]*EntryOutcomeResponse{}
	for _, e := range got.Entries {
		byID[e.ID] = e.Outcome
	}
	if o := byID[tacos.ID]; o == nil || o.Kind != OutcomeCooked || o.By != userAda || !o.At.Equal(at.Add(time.Hour)) {
		t.Errorf("tacos outcome = %+v", o)
	}
	if o := byID[soup.ID]; o == nil || o.Kind != OutcomeSkipped || o.Reason != "ate-out" {
		t.Errorf("soup outcome = %+v", o)
	}
	// Nobody answered for the salad and its week ended: assumed made.
	if o := byID[salad.ID]; o == nil || o.Kind != OutcomeCooked || !o.Implicit || o.By != "" {
		t.Errorf("salad outcome = %+v, want assumed made", o)
	}
	if o := byID[tacos.ID]; o.Implicit {
		t.Errorf("tacos outcome = %+v, marked made by a member", o)
	}
	if outcomes.got.HouseholdID != hhAda || !outcomes.got.Newest || len(outcomes.got.Types) != 2 || outcomes.got.Since.IsZero() {
		t.Errorf("query = %+v", outcomes.got)
	}

	// A failed lookup still returns the plan, without answers.
	outcomes.err = errors.New("down")
	rec := do(t, router, http.MethodGet, plan, "", userViewer)
	wantStatus(t, rec, http.StatusOK)
	for _, e := range decodeBody[PlanResponse](t, rec).Entries {
		if e.Outcome != nil {
			t.Errorf("outcome after a failed lookup = %+v", e.Outcome)
		}
	}
}

// A meal can't have been made before its day (Hark's build 123 review:
// Wednesday's dinner showed "Made" on Monday). A "Made" for a day still ahead,
// given before the API refused it or for a meal later moved to a later day,
// isn't shown; today's and earlier days' are, and so is "Not made" ahead of
// the day. The household's own day decides: late Tuesday in Phoenix is
// already Wednesday in UTC.
func TestPlanHidesMadeOnADayStillAhead(t *testing.T) {
	outcomes := &fakeOutcomes{}
	svc, _ := newTestService(t, newMemoryStore())
	// Tuesday, 2026-09-15, 9 pm in Phoenix: 4 am Wednesday in UTC.
	svc.now = func() time.Time { return time.Date(2026, 9, 16, 4, 0, 0, 0, time.UTC) }
	svc.WithFreezer(nil, fakeHouseholds{hh: households.Household{TimeZone: "America/Phoenix"}}, nil)
	router := chi.NewRouter()
	router.Use(httpx.LimitBody(1 << 20))
	router.Route("/api/v1", NewHandler(HandlerOptions{
		Service: svc, Authorizer: testAuthorizer, Tokens: fakeTokens{}, Outcomes: outcomes,
	}).Mount)
	plan := plansPath(hhAda) + "/" + testWeek
	add := func(recipe, day string) EntryResponse {
		return decodeBody[AddEntryResponse](t, do(t, router, http.MethodPost, plan+"/entries", `{"recipeId":"`+recipe+`","day":"`+day+`","servings":2}`, userAda)).Entry
	}
	monday, tuesday, wednesday, friday := add(recipeTacos, "mon"), add(recipeSoup, "tue"), add(recipeSalad, "wed"), add(recipeTacos, "fri")
	unscheduled := decodeBody[AddEntryResponse](t, do(t, router, http.MethodPost, plan+"/entries", `{"recipeId":"`+recipeSoup+`","servings":2}`, userAda)).Entry

	at := time.Date(2026, 9, 15, 19, 0, 0, 0, time.UTC)
	cooked := func(id string) events.Event {
		return events.Event{UserID: userAda, Type: events.TypeRecipeCooked, OccurredAt: at, Payload: events.RecipeCooked{EntryID: id}}
	}
	outcomes.list = []events.Event{
		cooked(monday.ID), cooked(tuesday.ID), cooked(wednesday.ID), cooked(unscheduled.ID),
		{UserID: userAda, Type: events.TypeRecipeSkipped, OccurredAt: at, Payload: events.RecipeSkipped{EntryID: friday.ID, Reason: "ate-out"}},
	}
	got := decodeBody[PlanResponse](t, do(t, router, http.MethodGet, plan, "", userViewer))
	byID := map[string]*EntryOutcomeResponse{}
	for _, e := range got.Entries {
		byID[e.ID] = e.Outcome
	}
	for name, id := range map[string]string{"monday": monday.ID, "tuesday (today)": tuesday.ID, "unscheduled": unscheduled.ID} {
		if o := byID[id]; o == nil || o.Kind != OutcomeCooked {
			t.Errorf("%s outcome = %+v, want made", name, o)
		}
	}
	if o := byID[wednesday.ID]; o != nil {
		t.Errorf("wednesday outcome = %+v, want none: its day is ahead", o)
	}
	if o := byID[friday.ID]; o == nil || o.Kind != OutcomeSkipped {
		t.Errorf("friday outcome = %+v, want not made", o)
	}
}

// FutureEntryIDs names the meals planned on a day after the household's
// today, so the events module can refuse them being marked made.
func TestFutureEntryIDs(t *testing.T) {
	ctx := context.Background()
	svc, _ := newTestService(t, newMemoryStore())
	svc.now = func() time.Time { return time.Date(2026, 9, 16, 4, 0, 0, 0, time.UTC) } // Tue 9 pm in Phoenix
	svc.WithFreezer(nil, fakeHouseholds{hh: households.Household{TimeZone: "America/Phoenix"}}, nil)
	_, today := mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeTacos, Day: "tue", Servings: 2})
	_, ahead := mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeSoup, Day: "wed", Servings: 2})
	_, past := mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeSalad, Day: "mon", Servings: 2})
	_, noDay := mustAdd(t, svc, hhAda, userAda, testWeek, NewEntry{RecipeID: recipeSoup, Servings: 2})
	_, nextWeek := mustAdd(t, svc, hhAda, userAda, "2026-W39", NewEntry{RecipeID: recipeTacos, Day: "mon", Servings: 2})

	got, err := svc.FutureEntryIDs(ctx, hhAda, testWeek, []string{today.ID, ahead.ID, past.ID, noDay.ID, "000000000000000000000099"})
	if err != nil || len(got) != 1 || got[0] != ahead.ID {
		t.Errorf("FutureEntryIDs(this week) = %v, %v; want only Wednesday's", got, err)
	}
	if got, err := svc.FutureEntryIDs(ctx, hhAda, "2026-W39", []string{nextWeek.ID}); err != nil || len(got) != 1 {
		t.Errorf("FutureEntryIDs(next week) = %v, %v; want next Monday's", got, err)
	}
	// A week nobody planned, or one that isn't a week, has none.
	for _, week := range []string{"2026-W40", "soon"} {
		if got, err := svc.FutureEntryIDs(ctx, hhAda, week, []string{ahead.ID}); err != nil || len(got) != 0 {
			t.Errorf("FutureEntryIDs(%s) = %v, %v; want none", week, got, err)
		}
	}
}
