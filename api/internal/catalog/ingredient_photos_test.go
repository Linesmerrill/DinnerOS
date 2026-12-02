package catalog

import (
	"context"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// photoLibrary is a library that also fills ingredient photos from the
// ingredient catalog, as *recipes.Service does.
type photoLibrary struct {
	*fakeLibrary
	photos map[string]string
}

func (p photoLibrary) FillIngredients(_ context.Context, r *recipes.Recipe) error {
	for i := range r.Ingredients {
		r.Ingredients[i].ImageURL = p.photos[r.Ingredients[i].IngredientID]
	}
	return nil
}

// Hark's build 124 review: a Shared Recipes recipe's rows had no ingredient
// photos, where the same recipe in a library shows them. The recipe Shared
// Recipes opens has them, from the ingredient catalog, and the stored entry
// is left without (photos are filled on read, never stored).
func TestASharedRecipeShowsItsIngredientPhotos(t *testing.T) {
	const photo = "https://img.example.test/olive-oil.png"
	h := newHarness(t, nil)
	library := photoLibrary{fakeLibrary: h.library, photos: map[string]string{"66e5a1f2c3b4a5d6e7f8ff01": photo}}
	h.service.SetLibrary(library)
	id := publish(t, h, "src-photos", "Olive Oil Toast")

	got, err := h.service.Get(t.Context(), hhBob, id)
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Content.Ingredients) == 0 || got.Content.Ingredients[0].ImageURL != photo {
		t.Fatalf("ingredients = %+v, want the olive oil photo", got.Content.Ingredients)
	}
	resp := recipeResponse(got)
	if len(resp.Ingredients) == 0 || resp.Ingredients[0].ImageURL != photo {
		t.Errorf("response ingredients = %+v, want imageUrl", resp.Ingredients)
	}
	stored, err := h.store.Get(t.Context(), id)
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range stored.Content.Ingredients {
		if line.ImageURL != "" {
			t.Errorf("the stored entry kept a photo: %+v", line)
		}
	}
}
