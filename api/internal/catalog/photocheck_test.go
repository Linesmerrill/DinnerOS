package catalog

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// A web-picked photo is uploaded like a library pick, so it is one of the
// API's own photo addresses (recipes.PhotoPathPrefix).
const (
	webPickedPhoto = "https://api.example.com" + recipes.PhotoPathPrefix + "0123456789abcdef0123456789abcdef"
	explicitPhoto  = "https://api.example.com/photos/qa-explicit-pilaf.jpg"
)

// scriptedChecker answers from a function and counts calls.
type scriptedChecker struct {
	mu    sync.Mutex
	calls []string
	at    []time.Time
	check func(url string) (PhotoVerdict, error)
}

func (c *scriptedChecker) Check(_ context.Context, url string) (PhotoVerdict, error) {
	c.mu.Lock()
	c.calls = append(c.calls, url)
	c.at = append(c.at, time.Now())
	c.mu.Unlock()
	if c.check == nil {
		return PhotoVerdict{}, nil
	}
	return c.check(url)
}

func withPhoto(url string) func(*recipes.Recipe) {
	return func(r *recipes.Recipe) { r.ImageURL = url }
}

func shownPhoto(t *testing.T, h *harness, id string) string {
	t.Helper()
	res, err := h.service.Get(t.Context(), hhBob, id)
	if err != nil {
		t.Fatal(err)
	}
	return summaryResponse(res).ImageURL
}

// Merrill's decision 1 (build 124): a photo picked from Google Images stays
// on the shared copy. It is the household's own upload, so it is shared like
// any photo, and shows once it has passed the check.
func TestWebPickedPhotoIsKeptOnTheSharedCopy(t *testing.T) {
	h := newHarness(t, nil)
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: FakePhotoChecker{}})
	id := publishWith(t, h, "r-1", "Lemon Pilaf", withPhoto(webPickedPhoto))
	e, err := h.store.Get(t.Context(), id)
	if err != nil {
		t.Fatal(err)
	}
	if e.Content.ImageURL != webPickedPhoto {
		t.Fatalf("shared copy's photo = %q, want the web-picked %q", e.Content.ImageURL, webPickedPhoto)
	}
	if _, err := h.service.CheckQueuedPhotos(t.Context(), 10); err != nil {
		t.Fatal(err)
	}
	if got := shownPhoto(t, h, id); got != webPickedPhoto {
		t.Errorf("shown photo = %q, want %q", got, webPickedPhoto)
	}
}

// Fail-closed: a photo shows only once it has passed, and placeholder art
// (no photo) until then.
func TestSharedPhotoWaitsForTheCheck(t *testing.T) {
	ctx := t.Context()
	h := newHarness(t, nil)
	checker := &scriptedChecker{}
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: checker})
	id := publishWith(t, h, "r-1", "Tacos", withPhoto("https://cdn.example.com/tacos.jpg"))

	if got := shownPhoto(t, h, id); got != "" {
		t.Errorf("before the check the photo = %q, want placeholder art", got)
	}
	// The list and the rows wait too.
	page, err := h.service.Discover(ctx, hhBob, Query{})
	if err != nil || len(page.Items) != 1 || summaryResponse(page.Items[0]).ImageURL != "" {
		t.Errorf("discover before the check = %+v, %v", page.Items, err)
	}
	if n, err := h.service.CheckQueuedPhotos(ctx, 10); err != nil || n != 1 {
		t.Fatalf("check = %d, %v", n, err)
	}
	if got := shownPhoto(t, h, id); got != "https://cdn.example.com/tacos.jpg" {
		t.Errorf("after passing the photo = %q", got)
	}
	// Nothing is left to check.
	if n, _ := h.service.CheckQueuedPhotos(ctx, 10); n != 0 || len(checker.calls) != 1 {
		t.Errorf("second pass checked %d (%v)", n, checker.calls)
	}

	// Re-sharing the same photo keeps its pass; a new photo waits again.
	publishWith(t, h, "r-1", "Tacos", func(r *recipes.Recipe) {
		r.ImageURL = "https://cdn.example.com/tacos.jpg"
		r.Headline = "Crispy"
	})
	if got := shownPhoto(t, h, id); got == "" {
		t.Error("an unchanged photo lost its pass on re-share")
	}
	publishWith(t, h, "r-1", "Tacos", withPhoto("https://cdn.example.com/tacos-2.jpg"))
	if got := shownPhoto(t, h, id); got != "" {
		t.Errorf("a changed photo shows %q before its check", got)
	}
	if _, err := h.service.CheckQueuedPhotos(ctx, 10); err != nil {
		t.Fatal(err)
	}
	if got := shownPhoto(t, h, id); got != "https://cdn.example.com/tacos-2.jpg" {
		t.Errorf("the new photo after its check = %q", got)
	}
}

// With no checker (no GOOGLE_VISION_API_KEY), nothing is checked and every
// photo stays placeholder art.
func TestNoCheckerShowsNoPhotos(t *testing.T) {
	h := newHarness(t, nil)
	h.service.WithPhotoChecks(PhotoCheckOptions{})
	id := publishWith(t, h, "r-1", "Tacos", withPhoto("https://cdn.example.com/tacos.jpg"))
	if n, err := h.service.CheckQueuedPhotos(t.Context(), 10); n != 0 || err != nil {
		t.Errorf("check with no checker = %d, %v", n, err)
	}
	done := make(chan struct{})
	go func() { h.service.RunPhotoChecks(t.Context()); close(done) }()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("RunPhotoChecks with no checker didn't return")
	}
	if got := shownPhoto(t, h, id); got != "" {
		t.Errorf("unchecked photo shows %q", got)
	}
}

// A flagged photo shows placeholder art, goes on the report list with the
// check's reason, and is emailed like a report.
func TestFlaggedPhotoIsReportedAndEmailed(t *testing.T) {
	ctx := t.Context()
	h := newHarness(t, nil)
	reports, alerts := newMemoryReports(), make(fakeAlerts, 4)
	h.service.WithReports(reports).WithModeration(&memoryBlocks{}, &memoryReviews{})
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: FakePhotoChecker{}, Alerts: alerts, AlertTo: "ops@example.com"})
	id := publishWith(t, h, "r-1", "Odd Pilaf", withPhoto(explicitPhoto))
	clean := publishWith(t, h, "r-2", "Good Soup", withPhoto(webPickedPhoto))
	if _, err := h.service.CheckQueuedPhotos(ctx, 10); err != nil {
		t.Fatal(err)
	}
	e, _ := h.store.Get(ctx, id)
	if e.PhotoCheck.Status != PhotoFlagged || !strings.Contains(e.PhotoCheck.Detail, QAExplicitMarker) {
		t.Errorf("stored check = %+v", e.PhotoCheck)
	}
	if got := shownPhoto(t, h, id); got != "" {
		t.Errorf("flagged photo shows %q", got)
	}
	if got := shownPhoto(t, h, clean); got != webPickedPhoto {
		t.Errorf("clean photo = %q", got)
	}
	// The recipe itself still shows: only its photo is kept back.
	if page, _ := h.service.Discover(ctx, hhBob, Query{}); len(page.Items) != 2 {
		t.Errorf("discover = %d recipes, want both", len(page.Items))
	}
	list, err := h.service.Reported(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(list) != 1 || list[0].CatalogID != id || list[0].Reports[0].Reason != PhotoFlaggedReason ||
		list[0].Reports[0].HouseholdID != SystemHouseholdID || list[0].Households != 0 {
		t.Errorf("report list = %+v", list)
	}
	if len(alerts) != 1 {
		t.Fatalf("%d alerts, want 1", len(alerts))
	}
	if a := <-alerts; a.to != "ops@example.com" || a.subject != PhotoFlaggedAlertSubject ||
		!strings.Contains(a.text, "Odd Pilaf") || !strings.Contains(a.text, PhotoFlaggedReason) {
		t.Errorf("alert = %+v", a)
	}

	// An operator who keeps it has looked at the photo: it shows.
	if err := h.service.Review(ctx, Review{CatalogID: id, Decision: DecisionKeep}); err != nil {
		t.Fatal(err)
	}
	if got := shownPhoto(t, h, id); got != explicitPhoto {
		t.Errorf("after Keep the photo = %q", got)
	}
}

// A check that fails keeps the photo queued and back off; after
// MaxPhotoCheckAttempts it stays placeholder art.
func TestFailedCheckRetriesLater(t *testing.T) {
	ctx := t.Context()
	now := testNow
	h := newHarness(t, func(o *ServiceOptions) { o.Now = func() time.Time { return now } })
	checker := &scriptedChecker{check: func(string) (PhotoVerdict, error) { return PhotoVerdict{}, errors.New("quota") }}
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: checker})
	id := publishWith(t, h, "r-1", "Tacos", withPhoto("https://cdn.example.com/tacos.jpg"))
	for attempt := 1; attempt <= MaxPhotoCheckAttempts; attempt++ {
		if n, err := h.service.CheckQueuedPhotos(ctx, 10); err != nil || n != 1 {
			t.Fatalf("attempt %d: %d, %v", attempt, n, err)
		}
		e, _ := h.store.Get(ctx, id)
		if e.PhotoCheck.Status != PhotoPending || e.PhotoCheck.Attempts != attempt || e.PhotoCheck.Detail != "quota" {
			t.Fatalf("attempt %d stored %+v", attempt, e.PhotoCheck)
		}
		// Not again until its retry time.
		if n, _ := h.service.CheckQueuedPhotos(ctx, 10); n != 0 {
			t.Fatalf("attempt %d retried at once", attempt)
		}
		now = e.PhotoCheck.RetryAt
	}
	if n, _ := h.service.CheckQueuedPhotos(ctx, 10); n != 0 {
		t.Error("checked again after the last attempt")
	}
	if got := shownPhoto(t, h, id); got != "" {
		t.Errorf("photo shows %q after failed checks", got)
	}
}

// Checks run no faster than Every, so a backfill keeps under the quota.
func TestChecksAreRateLimited(t *testing.T) {
	h := newHarness(t, nil)
	checker := &scriptedChecker{}
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: checker, Every: 40 * time.Millisecond})
	for i, name := range []string{"A Soup", "B Stew", "C Pie"} {
		publishWith(t, h, "r-"+name, name, withPhoto("https://cdn.example.com/"+string(rune('a'+i))+".jpg"))
	}
	if n, err := h.service.CheckQueuedPhotos(t.Context(), 10); err != nil || n != 3 {
		t.Fatalf("check = %d, %v", n, err)
	}
	for i := 1; i < len(checker.at); i++ {
		if gap := checker.at[i].Sub(checker.at[i-1]); gap < 35*time.Millisecond {
			t.Errorf("check %d came %v after the one before", i, gap)
		}
	}
}

// Sharing nudges the worker, so a photo is checked without waiting a tick.
func TestPublishingNudgesTheWorker(t *testing.T) {
	h := newHarness(t, nil)
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: FakePhotoChecker{}, Tick: time.Hour})
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	go h.service.RunPhotoChecks(ctx)
	id := publishWith(t, h, "r-1", "Tacos", withPhoto("https://cdn.example.com/tacos.jpg"))
	deadline := time.Now().Add(2 * time.Second)
	for shownPhoto(t, h, id) == "" {
		if time.Now().After(deadline) {
			t.Fatal("the shared photo wasn't checked")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// Saving a recipe copies its photo only once it has passed.
func TestAddCopiesOnlyACheckedPhoto(t *testing.T) {
	ctx := t.Context()
	h := newHarness(t, nil)
	h.service.WithPhotoChecks(PhotoCheckOptions{Checker: FakePhotoChecker{}})
	flagged := publishWith(t, h, "r-1", "Odd Pilaf", withPhoto(explicitPhoto))
	waiting := publishWith(t, h, "r-2", "Tacos", withPhoto("https://cdn.example.com/tacos.jpg"))
	if _, _, err := h.service.Add(ctx, hhBob, waiting); err != nil {
		t.Fatal(err)
	}
	if _, err := h.service.CheckQueuedPhotos(ctx, 10); err != nil {
		t.Fatal(err)
	}
	if _, _, err := h.service.Add(ctx, hhAda, flagged); err != nil {
		t.Fatal(err)
	}
	if _, _, err := h.service.Add(ctx, hhAda, waiting); err != nil {
		t.Fatal(err)
	}
	want := []string{"", "", "https://cdn.example.com/tacos.jpg"}
	if strings.Join(h.library.photos, ",") != strings.Join(want, ",") {
		t.Errorf("copied photos = %q, want %q", h.library.photos, want)
	}
}

func TestFakePhotoChecker(t *testing.T) {
	for url, flagged := range map[string]bool{
		explicitPhoto:                           true,
		"https://x.example.com/QA-Explicit.png": true,
		webPickedPhoto:                          false,
		"https://cdn.example.com/tacos.jpg":     false,
	} {
		v, err := FakePhotoChecker{}.Check(t.Context(), url)
		if err != nil || v.Flagged != flagged {
			t.Errorf("%s: %+v, %v", url, v, err)
		}
	}
}

func TestShownImage(t *testing.T) {
	photo := "https://cdn.example.com/a.jpg"
	for _, tc := range []struct {
		name  string
		check PhotoCheck
		want  string
	}{
		{"never checked", PhotoCheck{}, ""},
		{"pending", PhotoCheck{ImageURL: photo, Status: PhotoPending}, ""},
		{"flagged", PhotoCheck{ImageURL: photo, Status: PhotoFlagged}, ""},
		{"passed", PhotoCheck{ImageURL: photo, Status: PhotoPassed}, photo},
		{"passed for another photo", PhotoCheck{ImageURL: "https://cdn.example.com/old.jpg", Status: PhotoPassed}, ""},
	} {
		e := Recipe{Content: recipes.Recipe{ImageURL: photo}, PhotoCheck: tc.check}
		if got := ShownImage(e); got != tc.want {
			t.Errorf("%s: %q, want %q", tc.name, got, tc.want)
		}
	}
}

// The recipe page carries placeholder art for an unchecked photo, and the
// Report and Hide reasons.
func TestRecipeEndpointShowsCheckedPhotosAndReasons(t *testing.T) {
	s := newTestServer(t)
	s.harness.service.WithPhotoChecks(PhotoCheckOptions{Checker: FakePhotoChecker{}})
	id := publishWith(t, s.harness, "r-1", "Tacos", withPhoto("https://cdn.example.com/tacos.jpg"))
	get := func() CatalogRecipeResponse {
		rec := s.do(t, http.MethodGet, "/api/v1/households/"+hhAda+"/catalog/recipes/"+id, userAda)
		if rec.Code != http.StatusOK {
			t.Fatalf("get: %d %s", rec.Code, rec.Body.String())
		}
		return decode[CatalogRecipeResponse](t, rec)
	}
	resp := get()
	if resp.ImageURL != "" {
		t.Errorf("unchecked imageUrl = %q", resp.ImageURL)
	}
	var labels []string
	for _, r := range resp.ReportReasons {
		labels = append(labels, r.Value+"="+r.Label)
	}
	if got := strings.Join(labels, ","); got != "inappropriate_photo=Inappropriate photo,inappropriate_text=Inappropriate text,spam=Spam,other=Other" {
		t.Errorf("reasons = %s", got)
	}
	if _, err := s.harness.service.CheckQueuedPhotos(t.Context(), 10); err != nil {
		t.Fatal(err)
	}
	if got := get().ImageURL; got != "https://cdn.example.com/tacos.jpg" {
		t.Errorf("checked imageUrl = %q", got)
	}
}

func TestIntegrationMongoPhotoChecks(t *testing.T) {
	client := mongotest.Client(t)
	ctx := t.Context()
	if err := client.EnsureIndexes(ctx, append(Indexes(), PhotoCheckIndexes()...)...); err != nil {
		t.Fatal(err)
	}
	store := NewMongoStore(client.Database())
	entry := func(name, photo string) Recipe {
		r := libraryRecipe(recipes.SourceImport, "src-"+name, name, "olive oil")
		r.ImageURL = photo
		return Recipe{CatalogKey: recipes.CatalogKey(r), Content: Content(r)}
	}
	write := func(e Recipe) {
		t.Helper()
		// A publisher can't set the check.
		e.PhotoCheck = PhotoCheck{ImageURL: e.Content.ImageURL, Status: PhotoPassed}
		if _, err := store.Upsert(ctx, []Recipe{e}, testNow); err != nil {
			t.Fatal(err)
		}
	}
	tacos := entry("Tacos", "https://cdn.example.com/tacos.jpg")
	write(tacos)
	write(entry("No Photo Soup", ""))
	queued, err := store.QueuedPhotoChecks(ctx, testNow, 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(queued) != 1 || queued[0].Content.ImageURL != tacos.Content.ImageURL || queued[0].PhotoCheck.Status != PhotoPending {
		t.Fatalf("queued = %+v", queued)
	}
	id := queued[0].ID

	// A result for another photo isn't stored.
	if ok, err := store.SavePhotoCheck(ctx, id, PhotoCheck{ImageURL: "https://cdn.example.com/other.jpg", Status: PhotoPassed}); err != nil || ok {
		t.Errorf("save for another photo = %v, %v", ok, err)
	}
	if ok, err := store.SavePhotoCheck(ctx, id, PhotoCheck{ImageURL: tacos.Content.ImageURL, Status: PhotoPassed, CheckedAt: testNow}); err != nil || !ok {
		t.Fatalf("save = %v, %v", ok, err)
	}
	got, _ := store.Get(ctx, id)
	if ShownImage(got) != tacos.Content.ImageURL || !got.PhotoCheck.CheckedAt.Equal(testNow) {
		t.Errorf("after pass: %+v", got.PhotoCheck)
	}
	if queued, _ := store.QueuedPhotoChecks(ctx, testNow, 10); len(queued) != 0 {
		t.Errorf("queued after pass = %+v", queued)
	}

	// The same photo again keeps its pass; Search and Scan carry it.
	tacos.Content.Headline = "Crispy"
	write(tacos)
	if got, _ := store.Get(ctx, id); ShownImage(got) == "" {
		t.Errorf("re-share lost the pass: %+v", got.PhotoCheck)
	}
	found, _, err := store.Search(ctx, Filter{Limit: 10, Text: "tacos"})
	if err != nil || len(found) != 1 || ShownImage(found[0]) == "" {
		t.Errorf("search = %+v, %v", found, err)
	}
	scanned, err := store.Scan(ctx, 10)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range scanned {
		if e.ID == id && ShownImage(e) == "" {
			t.Errorf("scan lost the pass: %+v", e.PhotoCheck)
		}
	}

	// A new photo waits again, and a failed check's retry time holds it back.
	tacos.Content.ImageURL = "https://cdn.example.com/tacos-2.jpg"
	write(tacos)
	got, _ = store.Get(ctx, id)
	if got.PhotoCheck.Status != PhotoPending || got.PhotoCheck.ImageURL != tacos.Content.ImageURL || ShownImage(got) != "" {
		t.Errorf("after a new photo: %+v", got.PhotoCheck)
	}
	retry := testNow.Add(time.Hour)
	if _, err := store.SavePhotoCheck(ctx, id, PhotoCheck{ImageURL: tacos.Content.ImageURL, Status: PhotoPending, Attempts: 1, RetryAt: retry}); err != nil {
		t.Fatal(err)
	}
	if queued, _ := store.QueuedPhotoChecks(ctx, testNow, 10); len(queued) != 0 {
		t.Errorf("queued before its retry = %+v", queued)
	}
	if queued, _ := store.QueuedPhotoChecks(ctx, retry, 10); len(queued) != 1 || queued[0].PhotoCheck.Attempts != 1 {
		t.Errorf("queued at its retry = %+v", queued)
	}
	if _, err := store.SavePhotoCheck(ctx, id, PhotoCheck{ImageURL: tacos.Content.ImageURL, Status: PhotoPending, Attempts: MaxPhotoCheckAttempts}); err != nil {
		t.Fatal(err)
	}
	if queued, _ := store.QueuedPhotoChecks(ctx, retry, 10); len(queued) != 0 {
		t.Errorf("queued after the last attempt = %+v", queued)
	}

	// Removing the photo removes the check.
	tacos.Content.ImageURL = ""
	write(tacos)
	var raw bson.M
	oid, _ := bson.ObjectIDFromHex(id)
	if err := client.Database().Collection(RecipesCollection).FindOne(ctx, bson.D{{Key: "_id", Value: oid}}).Decode(&raw); err != nil {
		t.Fatal(err)
	}
	if _, ok := raw["photoCheck"]; ok {
		t.Errorf("a recipe with no photo kept a check: %v", raw["photoCheck"])
	}
}

// A flagged photo's report never counts toward hiding a recipe for everyone.
func TestIntegrationSystemReportsDontCount(t *testing.T) {
	client := mongotest.Client(t)
	if err := client.EnsureIndexes(t.Context(), ReportIndexes()...); err != nil {
		t.Fatal(err)
	}
	store := NewMongoReports(client.Database())
	const recipe = "66e5a1f2c3b4a5d6e7f8aa01"
	if _, err := store.Add(t.Context(), Report{CatalogID: recipe, HouseholdID: SystemHouseholdID, Reason: PhotoFlaggedReason}); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Add(t.Context(), Report{CatalogID: recipe, HouseholdID: hhAda, Reason: "spam"}); err != nil {
		t.Fatal(err)
	}
	reporters, err := store.Reporters(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if got := reporters[recipe]; len(got) != 1 || got[0] != hhAda {
		t.Errorf("reporters = %v", got)
	}
	all, _ := store.All(t.Context())
	if len(all) != 2 {
		t.Errorf("all = %+v; the operators' list keeps both", all)
	}
}
