package catalog

import "testing"

// Shared Recipes finds a recipe from a typo or reordered words (Merrill, Dec 6).
func TestSearchFindsATypoOrReorderedName(t *testing.T) {
	h := newHarness(t, nil)
	publish(t, h, "hf-1", "Tikka Masala")
	publish(t, h, "hf-2", "Pad Thai")
	for _, q := range []string{"tika masla", "masala tikka", "tikka"} {
		page, err := h.service.Search(t.Context(), hhAda, Query{Text: q})
		if err != nil {
			t.Fatal(err)
		}
		if len(page.Items) == 0 || page.Items[0].Recipe.Content.Name != "Tikka Masala" {
			t.Errorf("%q found %v; want Tikka Masala first", q, resultNames(page))
		}
	}
	page, err := h.service.Search(t.Context(), hhAda, Query{Text: "thia pad"})
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Items) != 1 || page.Items[0].Recipe.Content.Name != "Pad Thai" {
		t.Errorf("thia pad found %v; want only Pad Thai", resultNames(page))
	}
}
