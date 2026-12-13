package substitutes

import "github.com/Linesmerrill/DinnerOS/api/internal/ingredients"

// Buy first (Merrill, Dec 6): a sauce, paste, glaze, dressing, spice blend or
// stock that can be bought, even about 95% close, is bought by default. The
// grocery list keeps it by its own name, as one item to buy, instead of
// listing the parts to mix it from. A household can still choose an option
// for one ingredient (Make it yourself), and that choice wins.
//
// The rule is buy unless listed here: a specialty ingredient missing from this
// list is bought, so a new name never falls back to homemade. This list holds
// only what has no honest store version or is quicker made in the pan.

// makeOnly maps a specialty ingredient's normalized name to why it's made.
var makeOnly = map[string]string{
	"cheese roux concentrate": "butter and flour cooked into a roux in the pan; no store version",
	"cream sauce base":        "a pan sauce of butter, flour and milk",
	"fry seasoning":           "equal paprika and garlic powder, two spices most kitchens have",
	"smoky red pepper crema":  "sour cream stirred with roasted peppers; not sold as such",
	"tex-mex paste":           "a chipotle and tomato paste base with no close store match",
	"tunisian spice blend":    "coriander and caraway; a Tunisian blend is rarely stocked",
}

// MakeOnlyReason returns why a specialty ingredient is made rather than
// bought, or "" when it's bought. Names compare normalized, so "Tex-Mex
// Paste" and "tex mex paste" are the same.
func MakeOnlyReason(name string) string {
	key := ingredients.NormalizeName(name)
	for n, reason := range makeOnly {
		if ingredients.NormalizeName(n) == key {
			return reason
		}
	}
	return ""
}

// BuyFirst reports whether, with no choice of its own, the household buys sp
// ready-made under its own name.
func (s Specialty) BuyFirst() bool {
	return s.StoreBought || MakeOnlyReason(s.Name) == ""
}
