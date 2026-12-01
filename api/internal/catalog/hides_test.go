package catalog

import (
	"errors"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
)

// Hide takes one recipe out of the household's Shared Recipes, and only that
// household's; Unhide brings it back.
func TestHideOneRecipe(t *testing.T) {
	ctx := t.Context()
	h := newHarness(t, nil)
	h.service.WithReports(newMemoryReports()).WithModeration(&memoryBlocks{}, &memoryReviews{}).WithHides(&memoryHides{})
	stew := publishTyped(t, h, hhCook, "m-1", "Cook Stew")
	publishTyped(t, h, hhCook, "m-2", "Cook Pie")

	if _, err := h.service.Hide(ctx, hhNew, "u1", stew); err != nil {
		t.Fatal(err)
	}
	// Only that recipe: the cook's other one still shows.
	if got := discoverNames(t, h, hhNew); !slices.Equal(got, []string{"Cook Pie"}) {
		t.Errorf("discover after hiding = %v", got)
	}
	if page, _ := h.service.Search(ctx, hhNew, Query{Text: "stew"}); len(page.Items) != 0 || page.Total != 0 {
		t.Errorf("search after hiding = %+v", page)
	}
	if _, err := h.service.Get(ctx, hhNew, stew); !errors.Is(err, ErrNotFound) {
		t.Errorf("get after hiding = %v", err)
	}
	if got := discoverNames(t, h, hhBob); len(got) != 2 {
		t.Errorf("another household sees %v; want both", got)
	}
	// Hiding twice is one hide.
	if _, err := h.service.Hide(ctx, hhNew, "u2", stew); err != nil {
		t.Fatal(err)
	}
	list, err := h.service.Hidden(ctx, hhNew)
	if err != nil || len(list) != 1 || list[0].CatalogID != stew || list[0].Name != "Cook Stew" {
		t.Fatalf("hidden = %+v, %v", list, err)
	}

	if err := h.service.Unhide(ctx, hhNew, stew); err != nil {
		t.Fatal(err)
	}
	if got := discoverNames(t, h, hhNew); len(got) != 2 {
		t.Errorf("discover after unhiding = %v", got)
	}
	if list, _ := h.service.Hidden(ctx, hhNew); len(list) != 0 {
		t.Errorf("hidden after unhiding = %+v", list)
	}
	// Unhiding what isn't hidden is fine.
	if err := h.service.Unhide(ctx, hhNew, stew); err != nil {
		t.Errorf("second unhide = %v", err)
	}
	if _, err := h.service.Hide(ctx, hhNew, "u1", "66e5a1f2c3b4a5d6e7f8ffff"); !errors.Is(err, ErrNotFound) {
		t.Errorf("hiding a missing recipe = %v", err)
	}
}

// Report and Hide: the report hides the recipe through a hide, so it lists
// under Hidden Recipes and Unhide shows it again. The report stays for the
// operators.
func TestReportHidesUntilUnhidden(t *testing.T) {
	ctx := t.Context()
	h := newHarness(t, nil)
	reports := newMemoryReports()
	h.service.WithReports(reports).WithModeration(&memoryBlocks{}, &memoryReviews{}).WithHides(&memoryHides{})
	stew := publishTyped(t, h, hhCook, "m-1", "Cook Stew")
	publishTyped(t, h, hhCook, "m-2", "Cook Pie")

	for _, reason := range []string{"inappropriate_photo", "inappropriate_text", "spam", "other"} {
		if _, err := h.service.Report(ctx, Report{CatalogID: stew, HouseholdID: hhNew, UserID: "u1", Reason: reason}); err != nil {
			t.Errorf("reason %s: %v", reason, err)
		}
	}
	if got := discoverNames(t, h, hhNew); !slices.Equal(got, []string{"Cook Pie"}) {
		t.Errorf("discover after reporting = %v", got)
	}
	if list, _ := h.service.Hidden(ctx, hhNew); len(list) != 1 || list[0].CatalogID != stew {
		t.Errorf("hidden after reporting = %+v", list)
	}
	if err := h.service.Unhide(ctx, hhNew, stew); err != nil {
		t.Fatal(err)
	}
	if got := discoverNames(t, h, hhNew); len(got) != 2 {
		t.Errorf("discover after unhiding a reported recipe = %v", got)
	}
	if all, _ := reports.All(ctx); len(all) != 1 || all[0].Reason != "inappropriate_photo" {
		t.Errorf("reports = %+v; the first report stays", all)
	}
}

// The household's own hides are newest first, and one whose recipe left the
// catalog is skipped.
func TestHiddenListOrder(t *testing.T) {
	ctx := t.Context()
	now := testNow
	h := newHarness(t, func(o *ServiceOptions) { o.Now = func() time.Time { return now } })
	h.service.WithHides(&memoryHides{})
	a := publish(t, h, "r-1", "A Soup")
	b := publish(t, h, "r-2", "B Stew")
	for _, id := range []string{a, b, "66e5a1f2c3b4a5d6e7f8ffff"} {
		if id == "66e5a1f2c3b4a5d6e7f8ffff" {
			// A hide made before the recipe left the catalog.
			_ = h.service.hides.Add(ctx, Hide{HouseholdID: hhAda, CatalogID: id, At: now})
			continue
		}
		if _, err := h.service.Hide(ctx, hhAda, "u1", id); err != nil {
			t.Fatal(err)
		}
		now = now.Add(time.Minute)
	}
	list, err := h.service.Hidden(ctx, hhAda)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, it := range list {
		names = append(names, it.Name)
	}
	if !slices.Equal(names, []string{"B Stew", "A Soup"}) {
		t.Errorf("hidden = %v", names)
	}
}

// The endpoints: hide, list with the screen's words, unhide.
func TestHideEndpoints(t *testing.T) {
	s := newModerationServer(t)
	s.harness.service.WithHides(&memoryHides{}).WithPhotoChecks(PhotoCheckOptions{Checker: FakePhotoChecker{}})
	stew := publishWith(t, s.harness, "m-1", "Cook Stew", withPhoto("https://cdn.example.com/stew.jpg"))
	if _, err := s.harness.service.CheckQueuedPhotos(t.Context(), 10); err != nil {
		t.Fatal(err)
	}
	base := "/api/v1/households/" + hhBob

	list := func() HiddenRecipesResponse {
		rec := s.do(t, http.MethodGet, base+"/catalog/hidden", userBob)
		if rec.Code != http.StatusOK {
			t.Fatalf("hidden list = %d %s", rec.Code, rec.Body.String())
		}
		return decode[HiddenRecipesResponse](t, rec)
	}
	empty := list()
	if len(empty.Recipes) != 0 || empty.Title != HiddenTitle || empty.EmptyTitle != HiddenEmptyTitle || empty.EmptyText != HiddenEmptyText ||
		empty.Footer != HiddenFooter || !strings.Contains(s.do(t, http.MethodGet, base+"/catalog/hidden", userBob).Body.String(), `"recipes":[]`) {
		t.Errorf("empty list = %+v", empty)
	}

	rec := s.send(t, http.MethodPost, base+"/catalog/recipes/"+stew+"/hide", userBob, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("hide = %d %s", rec.Code, rec.Body.String())
	}
	if resp := decode[HideResponse](t, rec); !resp.Hidden || resp.Message != HideThanks {
		t.Errorf("hide response = %+v", resp)
	}
	got := list()
	if len(got.Recipes) != 1 || got.Recipes[0].CatalogRecipeID != stew || got.Recipes[0].Name != "Cook Stew" ||
		got.Recipes[0].ImageURL != "https://cdn.example.com/stew.jpg" || got.Recipes[0].HiddenAt.IsZero() {
		t.Errorf("hidden list = %+v", got.Recipes)
	}
	if rec := s.do(t, http.MethodGet, base+"/catalog/recipes/"+stew, userBob); rec.Code != http.StatusNotFound {
		t.Errorf("hidden recipe get = %d", rec.Code)
	}
	// Another household's member can't hide or list for this one.
	if rec := s.send(t, http.MethodPost, "/api/v1/households/"+hhAda+"/catalog/recipes/"+stew+"/hide", userBob, ""); rec.Code != http.StatusNotFound {
		t.Errorf("hiding for another household = %d", rec.Code)
	}
	if rec := s.do(t, http.MethodGet, "/api/v1/households/"+hhAda+"/catalog/hidden", userBob); rec.Code != http.StatusNotFound {
		t.Errorf("listing another household = %d", rec.Code)
	}

	if rec := s.send(t, http.MethodDelete, base+"/catalog/recipes/"+stew+"/hide", userBob, ""); rec.Code != http.StatusNoContent {
		t.Fatalf("unhide = %d %s", rec.Code, rec.Body.String())
	}
	if rec := s.do(t, http.MethodGet, base+"/catalog/recipes/"+stew, userBob); rec.Code != http.StatusOK {
		t.Errorf("unhidden recipe get = %d", rec.Code)
	}
	if rec := s.send(t, http.MethodPost, base+"/catalog/recipes/66e5a1f2c3b4a5d6e7f8ffff/hide", userBob, ""); rec.Code != http.StatusNotFound {
		t.Errorf("hiding a missing recipe = %d", rec.Code)
	}
}

// The words the app shows read like a person wrote them: no em dashes.
func TestHideWordsArePlain(t *testing.T) {
	words := []string{HideThanks, HiddenTitle, HiddenFooter, HiddenEmptyTitle, HiddenEmptyText, ReportThanks}
	for _, c := range ReasonChoices {
		words = append(words, c.Label)
	}
	for _, w := range words {
		if strings.ContainsAny(w, "—–") || strings.Contains(w, "_") {
			t.Errorf("%q has a dash or an internal word", w)
		}
	}
}

func TestIntegrationMongoHides(t *testing.T) {
	client := mongotest.Client(t)
	ctx := t.Context()
	if err := client.EnsureIndexes(ctx, HideIndexes()...); err != nil {
		t.Fatal(err)
	}
	store := NewMongoHides(client.Database())
	const a, b = "66e5a1f2c3b4a5d6e7f8aa01", "66e5a1f2c3b4a5d6e7f8aa02"
	for i, id := range []string{a, b, a} {
		if err := store.Add(ctx, Hide{HouseholdID: hhAda, UserID: "u1", CatalogID: id, At: testNow.Add(time.Duration(i) * time.Minute)}); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.Add(ctx, Hide{HouseholdID: hhBob, CatalogID: a, At: testNow}); err != nil {
		t.Fatal(err)
	}
	list, err := store.List(ctx, hhAda)
	if err != nil || len(list) != 2 || list[0].CatalogID != b || list[1].CatalogID != a || list[1].UserID != "u1" {
		t.Fatalf("list = %+v, %v", list, err)
	}
	if removed, err := store.Remove(ctx, hhAda, a); err != nil || !removed {
		t.Errorf("remove = %v, %v", removed, err)
	}
	if removed, _ := store.Remove(ctx, hhAda, a); removed {
		t.Error("removed twice")
	}
	if list, _ := store.List(ctx, hhAda); len(list) != 1 || list[0].CatalogID != b {
		t.Errorf("after remove = %+v", list)
	}
	if list, _ := store.List(ctx, hhBob); len(list) != 1 {
		t.Errorf("another household's hides = %+v", list)
	}
	if err := store.PurgeHousehold(ctx, hhAda); err != nil {
		t.Fatal(err)
	}
	if list, _ := store.List(ctx, hhAda); len(list) != 0 {
		t.Errorf("after purge = %+v", list)
	}
}
