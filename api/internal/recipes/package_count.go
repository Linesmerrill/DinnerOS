package recipes

import (
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// A card counts what comes in a packet, can, or jar by the piece: "1 unit
// Ketchup", "2 unit Tex-Mex Paste", "1 unit Black Beans". A step reads that
// as "1 packet ketchup", "2 packets Tex-Mex paste", "1 can black beans",
// never "2 ketchups" (Hark's Dec 7 2026 review). Produce and other things you
// count ("2 limes", "1 red onion") keep their count.

// packageWords name the container for words in an ingredient's name, longest
// match first in packageOf.
var packageWords = []struct{ word, container string }{
	{"black beans", "can"}, {"kidney beans", "can"}, {"pinto beans", "can"}, {"cannellini beans", "can"},
	{"refried beans", "can"}, {"chickpeas", "can"}, {"garbanzo", "can"}, {"diced tomatoes", "can"},
	{"crushed tomatoes", "can"}, {"tomato sauce", "can"}, {"coconut milk", "can"}, {"beans", "can"},
	{"jam", "jar"}, {"jelly", "jar"}, {"preserves", "jar"}, {"marmalade", "jar"},
	{"ketchup", "packet"}, {"mayonnaise", "packet"}, {"mayo", "packet"}, {"mustard", "packet"},
	{"sour cream", "packet"}, {"cream cheese", "packet"}, {"paste", "packet"}, {"sauce", "packet"},
	{"concentrate", "packet"}, {"dressing", "packet"}, {"spread", "packet"}, {"seasoning", "packet"},
	{"spice", "packet"}, {"glaze", "packet"}, {"vinegar", "packet"}, {"syrup", "packet"},
	{"honey", "packet"}, {"oil", "packet"}, {"aioli", "packet"}, {"salsa", "packet"},
	{"hummus", "packet"}, {"pesto", "packet"}, {"chutney", "packet"}, {"broth", "packet"},
	{"stock", "packet"}, {"crema", "packet"}, {"butter", "packet"}, {"sriracha", "packet"},
}

// packageOf is the container a counted ingredient comes in ("packet", "can",
// "jar"), or "" when it's something you count by the piece.
func packageOf(name string) string {
	if word := countWords[strings.ToLower(strings.TrimSpace(name))]; word != "" {
		return word
	}
	lower := " " + strings.ToLower(name) + " "
	for _, p := range packageWords {
		if strings.Contains(lower, " "+p.word+" ") || strings.HasSuffix(strings.TrimSpace(lower), " "+p.word) {
			return p.container
		}
	}
	return ""
}

// packageAmount writes a count in its container: "1 packet", "2 cans".
func packageAmount(m Measure, container string) string {
	if m.Quantity.Cmp(ingredients.NewQuantity(1, 1)) > 0 {
		if strings.HasSuffix(container, "x") || strings.HasSuffix(container, "ch") {
			container += "es" // "2 boxes", "2 bunches"
		} else {
			container += "s"
		}
	}
	return m.Quantity.Format() + " " + container
}

// listedPackageOf is packageOf for an ingredient-list line, where the name
// stands alone: only a name whose last words are the packed thing counts,
// so "Red Pepper Jam" is a jar but "Butter Lettuce" and "Honey Butter Corn
// Bread" are not packets. Words after "with" or a comma don't count ("Bundt
// Cake with Caramel Sauce").
func listedPackageOf(name string) string {
	head := strings.ToLower(name)
	for _, cut := range []string{", ", " with "} {
		if i := strings.Index(head, cut); i >= 0 {
			head = head[:i]
		}
	}
	head = strings.TrimSpace(head)
	if word := countWords[head]; word != "" {
		return word
	}
	if word := listedCountWords[head]; word != "" {
		return word
	}
	for _, fresh := range []string{"green beans", "string beans", "wax beans", "jelly beans"} {
		if head == fresh || strings.HasSuffix(head, " "+fresh) {
			return ""
		}
	}
	for _, p := range append(listedPackageWords, packageWords...) {
		if head == p.word || strings.HasSuffix(head, " "+p.word) {
			return p.container
		}
	}
	return ""
}

// listedPackageWords are packed things a card counts that only the list
// names on its own line ("1 Microwavable Rice", "2 Croutons"). Corn stays a
// bare count: a card's "1 Corn" may be an ear or a can.
var listedPackageWords = []struct{ word, container string }{
	{"microwavable rice", "packet"}, {"microwaveable rice", "packet"}, {"jasmine rice", "packet"},
	{"grain blend", "packet"}, {"herb blend", "packet"}, {"fresh noodles", "packet"}, {"lentils", "packet"},
	{"croutons", "bag"}, {"raisins", "box"}, {"milk", "carton"},
}

// countWords say what a card's bare count of these is, by the whole name:
// "2 heads" of Baby Lettuce, "1 package" of Tofu, "2 packets" of Kimchi,
// never "2 Baby Lettuces" or a bare "2" (recipe proofread fix list, Dec 8
// 2026). Broccoli counted by the unit is a head; by weight it's ounces and
// never reaches here.
var countWords = map[string]string{
	"broccoli":                    "head",
	"baby broccoli":               "bunch",
	"baby lettuce":                "head",
	"baby iceberg lettuce":        "head",
	"chicken demi-glace":          "packet",
	"sesame ginger crunch":        "packet",
	"kimchi":                      "packet",
	"honey butter corn bread":     "piece",
	"tofu":                        "package",
	"sesame ginger chicken gyoza": "package",
	"apple crisp":                 "tray",
}

// listedCountWords are countWords for the ingredient list only: a step
// already reads "Halve 2 ciabattas" or "Warm 2 pitas" well.
var listedCountWords = map[string]string{
	"ciabatta": "roll", "ciabatta bread": "roll",
	"pita bread": "piece", "naan bread": "piece",
}
