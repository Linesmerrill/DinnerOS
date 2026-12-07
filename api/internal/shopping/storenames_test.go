package shopping

import "testing"

func TestSaucesAreSearchedByTheirStoreName(t *testing.T) {
	for name, want := range map[string]string{
		"Szechuan Paste":            "szechuan stir fry sauce",
		"Ponzu Sauce":               "ponzu",
		"Chicken Stock Concentrate": "chicken bouillon base",
		"Mexican Spice Blend":       "taco seasoning",
	} {
		if got := SearchTermsFor(name, "condiments").Query; got != want {
			t.Errorf("%s searches for %q, want %q", name, got, want)
		}
	}
	// Everything else keeps its own name.
	if got := SearchTermsFor("Bulgogi Sauce", "condiments").Query; got == "" || got == "szechuan stir fry sauce" {
		t.Errorf("Bulgogi Sauce searches for %q", got)
	}
}
