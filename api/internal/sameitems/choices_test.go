package sameitems

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
)

type fakeLists struct {
	thisWeek, past []planning.ListedItem
	err            error
	gotWeek        string
	gotPast        int
}

func (f *fakeLists) ListedItems(_ context.Context, _, week string, pastWeeks int) ([]planning.ListedItem, []planning.ListedItem, error) {
	f.gotWeek, f.gotPast = week, pastWeeks
	return f.thisWeek, f.past, f.err
}

type fakePantry []pantry.Item

func (f fakePantry) List(context.Context, string, pantry.ListQuery) ([]pantry.Item, error) {
	return f, nil
}

func choicesFixture() (*Service, *fakeLists) {
	svc, _ := newTestService()
	lists := &fakeLists{
		thisWeek: []planning.ListedItem{
			{Key: "name:white wine vinegar", Name: "White Wine Vinegar"},
			{Key: "ing-garlic", Name: "Garlic"},
		},
		past: []planning.ListedItem{
			{Key: "ing-rice-vinegar", Name: "Rice Wine Vinegar"},
			// On this week's list too, under another key: this week's wins.
			{Key: "name:garlic", Name: "garlic"},
			{Key: "name:baby bok choy", Name: "Baby Bok Choy"},
		},
	}
	stock := fakePantry{
		{IngredientID: "ing-rice-vinegar", Key: "rice wine vinegar", DisplayName: "Rice Wine Vinegar"},
		{Key: "fish sauce", DisplayName: "Fish Sauce"},
		{IngredientID: "ing-garlic", Key: "garlic", DisplayName: "Garlic"},
	}
	return svc.WithChoices(lists, stock), lists
}

// The Same As picker lists this week's items, then past weeks', then the
// pantry's, each name once under the first it was found in (Merrill, Nov 29).
func TestChoicesCoverPastWeeksAndThePantry(t *testing.T) {
	svc, lists := choicesFixture()
	got, err := svc.Choices(context.Background(), testHousehold, "2026-W48")
	if err != nil {
		t.Fatalf("Choices() error = %v", err)
	}
	if lists.gotWeek != "2026-W48" || lists.gotPast != ChoicePastWeeks {
		t.Errorf("asked for %s and %d weeks back; want 2026-W48 and %d", lists.gotWeek, lists.gotPast, ChoicePastWeeks)
	}
	want := []Choice{
		{Key: "ing-garlic", Name: "Garlic", Source: SourceThisWeek, Detail: "On this week’s list"},
		{Key: "name:white wine vinegar", Name: "White Wine Vinegar", Source: SourceThisWeek, Detail: "On this week’s list"},
		{Key: "name:baby bok choy", Name: "Baby Bok Choy", Source: SourcePastWeek, Detail: "From a past week"},
		{Key: "ing-rice-vinegar", Name: "Rice Wine Vinegar", Source: SourcePastWeek, Detail: "From a past week"},
		{Key: "name:fish sauce", Name: "Fish Sauce", Source: SourcePantry, Detail: "In your pantry"},
	}
	if !slices.Equal(got, want) {
		t.Errorf("Choices() =\n%+v\nwant\n%+v", got, want)
	}
}

func TestChoicesRefuseABadWeekAndPassOnFailures(t *testing.T) {
	svc, lists := choicesFixture()
	if _, err := svc.Choices(context.Background(), testHousehold, "next week"); !errors.Is(err, ErrInvalidWeek) {
		t.Errorf("bad week = %v; want ErrInvalidWeek", err)
	}
	sentinel := errors.New("plans down")
	lists.err = sentinel
	if _, err := svc.Choices(context.Background(), testHousehold, "2026-W48"); !errors.Is(err, sentinel) {
		t.Errorf("lists failing = %v; want that error", err)
	}
	// Without sources, there's nothing to offer, and no error.
	bare, _ := newTestService()
	if got, err := bare.Choices(context.Background(), testHousehold, "2026-W48"); err != nil || len(got) != 0 {
		t.Errorf("no sources = %v, %v", got, err)
	}
}

func TestHandlerListsChoices(t *testing.T) {
	svc, _ := choicesFixture()
	r := chi.NewRouter()
	r.Use(httpx.LimitBody(1 << 20))
	r.Route("/api/v1", NewHandler(HandlerOptions{
		Service: svc, Tokens: fakeTokens{},
		Authorizer: fakeAuthorizer{testHousehold + "/viewer": {households.PermHouseholdView}},
	}).Mount)
	get := func(query, user string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/households/"+testHousehold+"/same-items/choices"+query, nil)
		req.Header.Set("Authorization", "Bearer token-"+user)
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		return rec
	}
	rec := get("?week=2026-W48", "viewer")
	var resp ChoiceListResponse
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &resp) != nil || len(resp.Items) != 5 {
		t.Fatalf("GET = %d %s", rec.Code, rec.Body)
	}
	if c := resp.Items[3]; c.Key != "ing-rice-vinegar" || c.Source != "pastWeek" || c.Detail != "From a past week" {
		t.Errorf("past choice = %+v", c)
	}
	if !strings.Contains(rec.Body.String(), `"source":"thisWeek"`) {
		t.Errorf("body = %s; want camelCase sources", rec.Body)
	}
	if rec := get("?week=soon", "viewer"); rec.Code != http.StatusBadRequest || !strings.Contains(rec.Body.String(), "That week isn’t right.") {
		t.Errorf("bad week = %d %s; want 400 in plain words", rec.Code, rec.Body)
	}
	if rec := get("?week=2026-W48", "stranger"); rec.Code == http.StatusOK {
		t.Errorf("stranger GET = %d; want refused", rec.Code)
	}
}
