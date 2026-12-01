package customize

import (
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// Every protein a recipe can be swapped to has a photo even when the catalog
// has none stored for it (build 123 round 9: a swap to Ground Turkey showed
// letters where its photo goes on a catalog copy without that photo).
func TestEverySwapTargetHasAPhoto(t *testing.T) {
	for _, p := range defaultProteins {
		if recipes.IngredientPhotoFor(p.Name, "") == "" {
			t.Errorf("%s has no photo", p.Name)
		}
	}
}
