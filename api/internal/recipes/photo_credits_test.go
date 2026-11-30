package recipes

import (
	"context"
	"net/http"
	"strings"
	"sync"
	"testing"
)

type memoryCredits struct {
	mu      sync.Mutex
	credits map[string]ImageCredit
}

func newMemoryCredits() *memoryCredits {
	return &memoryCredits{credits: map[string]ImageCredit{}}
}

func (m *memoryCredits) SavePhotoCredit(_ context.Context, imageURL string, c ImageCredit) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.credits[imageURL] = c
	return nil
}

func (m *memoryCredits) PhotoCredit(_ context.Context, imageURL string) (ImageCredit, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c, ok := m.credits[imageURL]
	return c, ok, nil
}

func newPhotoCreditTestServer(t *testing.T) (*recipeTestServer, *memoryCredits) {
	t.Helper()
	credits := newMemoryCredits()
	srv := newRecipeTestServer(t, func(o *HandlerOptions) {
		o.Service.WithPhotos(newMemoryPhotos()).WithPhotoCredits(credits)
	})
	return srv, credits
}

const pickedPhoto = "https://images.unsplash.com/photo-1?ixid=abc&w=1080"

// A recipe that already shows an Unsplash photo picked before build 124 keeps
// it and its credit: saved, fetched and edited.
func TestAnEarlierUnsplashPhotoKeepsItsCredit(t *testing.T) {
	srv, credits := newPhotoCreditTestServer(t)
	credits.credits[pickedPhoto] = ImageCredit{Name: "Ana Lima", ProfileURL: "https://unsplash.com/@ana?utm_medium=referral&utm_source=dinneros"}

	created := decodeBody[RecipeResponse](t, srv.do(t, http.MethodPost, recipesPath(hhAda), mustJSON(t, DraftResponse{
		Name: "Brownies", ImageURL: pickedPhoto, Ingredients: []DraftIngredientWire{{Name: "cocoa", Quantity: "1", Unit: "cup"}}, Steps: []string{"Bake."},
	}), userAda))
	if created.ImageURL != pickedPhoto || created.ImageCredit == nil || created.ImageCredit.Name != "Ana Lima" ||
		created.ImageCredit.SourceName != "Unsplash" || created.ImageCredit.SourceURL != "https://unsplash.com/?utm_medium=referral&utm_source=dinneros" ||
		!strings.Contains(created.ImageCredit.ProfileURL, "utm_source=dinneros") {
		t.Fatalf("created = %q %+v", created.ImageURL, created.ImageCredit)
	}
	fetched := decodeBody[RecipeResponse](t, srv.do(t, http.MethodGet, recipesPath(hhAda)+"/"+created.ID, "", userAda))
	if fetched.ImageURL != pickedPhoto || fetched.ImageCredit == nil || fetched.ImageCredit.Name != "Ana Lima" {
		t.Errorf("fetched = %q %+v", fetched.ImageURL, fetched.ImageCredit)
	}

	edit := func(body string) RecipeResponse {
		rec := srv.do(t, http.MethodPut, recipesPath(hhAda)+"/"+created.ID+"/edits", body, userAda)
		if rec.Code != http.StatusOK {
			t.Fatalf("edit %s = %d %s", body, rec.Code, rec.Body.String())
		}
		return decodeBody[RecipeResponse](t, rec)
	}
	if r := edit(`{"imageUrl":""}`); r.ImageURL != "" || r.ImageCredit != nil {
		t.Errorf("removed = %q %+v", r.ImageURL, r.ImageCredit)
	}
	if r := edit(`{"imageUrl":"` + pickedPhoto + `"}`); r.ImageCredit == nil {
		t.Errorf("put back without its credit")
	}
	// Any other outside address is still refused: a web photo is uploaded first.
	if rec := srv.do(t, http.MethodPut, recipesPath(hhAda)+"/"+created.ID+"/edits", `{"imageUrl":"https://encrypted-tbn0.gstatic.com/images?q=tbn:abc"}`, userAda); rec.Code < 400 {
		t.Errorf("outside photo = %d", rec.Code)
	}
}

func TestAnUploadedPhotoHasNoCredit(t *testing.T) {
	srv, _ := newPhotoCreditTestServer(t)
	own := "https://example.com/api/v1/recipe-photos/0123456789abcdef0123456789abcdef"
	created := decodeBody[RecipeResponse](t, srv.do(t, http.MethodPost, recipesPath(hhAda), mustJSON(t, DraftResponse{
		Name: "Soup", ImageURL: own, Ingredients: []DraftIngredientWire{{Name: "salt", Quantity: "1", Unit: "tsp"}}, Steps: []string{"Stir."},
	}), userAda))
	if created.ImageURL != own || created.ImageCredit != nil {
		t.Errorf("own photo = %q, credit %+v", created.ImageURL, created.ImageCredit)
	}
}

// The Unsplash photo search routes are gone (build 124): the app searches
// Google Images itself and uploads the photo it picks.
func TestThePhotoSearchRoutesAreGone(t *testing.T) {
	srv, _ := newPhotoCreditTestServer(t)
	for _, tc := range []struct{ method, path, body string }{
		{http.MethodGet, photosPath(hhAda) + "/search?q=brownies", ""},
		{http.MethodGet, photosPath(hhAda) + "/search-status", ""},
		{http.MethodPost, photosPath(hhAda) + "/from-search", `{"id":"101"}`},
	} {
		if rec := srv.do(t, tc.method, tc.path, tc.body, userAda); rec.Code < 400 || rec.Code >= 500 {
			t.Errorf("%s %s = %d; want a 4xx", tc.method, tc.path, rec.Code)
		}
	}
}

// The App Review account's photos are chosen by the server and credited
// (decision 759).
func TestKeepPhotoCredit(t *testing.T) {
	ctx := context.Background()
	img := "https://images.unsplash.com/photo-1570645314284-8b28f8fac62e?w=1080"
	credit := ImageCredit{Name: "Solstice Hannan", ProfileURL: "https://unsplash.com/@darkersolstice"}
	if err := NewService(nil).KeepPhotoCredit(ctx, img, credit); err == nil {
		t.Error("want an error without a credit store")
	}
	s := NewService(nil).WithPhotoCredits(newMemoryCredits())
	if err := s.KeepPhotoCredit(ctx, img, credit); err != nil {
		t.Fatal(err)
	}
	if got := s.PhotoCredit(ctx, img); got == nil || got.Name != credit.Name {
		t.Errorf("credit = %+v; want %s", got, credit.Name)
	}
	if got := s.PhotoCredit(ctx, "https://example.com/api/v1/recipe-photos/0123456789abcdef0123456789abcdef"); got != nil {
		t.Errorf("own photo credit = %+v", got)
	}
	for _, bad := range []struct {
		url  string
		name string
	}{{"https://example.com/photo.jpg", "Someone"}, {img, " "}} {
		if err := s.KeepPhotoCredit(ctx, bad.url, ImageCredit{Name: bad.name}); err == nil {
			t.Errorf("%q by %q: want an error", bad.url, bad.name)
		}
	}
}

func TestIsUnsplashImageURL(t *testing.T) {
	for raw, want := range map[string]bool{
		pickedPhoto:                       true,
		"https://IMAGES.unsplash.com/x":   true,
		"http://images.unsplash.com/x":    false,
		"https://images.unsplash.com/":    false,
		"https://u@images.unsplash.com/x": false,
		"https://unsplash.com/photos/x":   false,
		"https://www.google.com/x.jpg":    false,
		"data:image/jpeg;base64,AAAA":     false,
	} {
		if got := IsUnsplashImageURL(raw); got != want {
			t.Errorf("IsUnsplashImageURL(%q) = %v, want %v", raw, got, want)
		}
	}
}
