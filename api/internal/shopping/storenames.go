package shopping

import "strings"

// Sauces, pastes, blends and stock concentrates are bought by their recipe
// name (substitutes, buy first), but a meal-kit name like "Szechuan Paste"
// isn't what a store calls the bottle, so a store search for it finds nothing
// (Merrill, Dec 6: Walmart didn't find his Szechuan sauce). storeNames is what
// to search for instead, keyed by the lower-case recipe name.
var storeNames = map[string]string{
	"szechuan paste":                "szechuan stir fry sauce",
	"sichuan paste":                 "szechuan stir fry sauce",
	"garlic-ginger scallion paste":  "ginger garlic paste",
	"miso sauce concentrate":        "white miso paste",
	"umami ginger sauce":            "ginger stir fry sauce",
	"ponzu sauce":                   "ponzu",
	"sesame dressing":               "toasted sesame dressing",
	"sweet thai chili sauce":        "sweet chili sauce",
	"chicken stock concentrate":     "chicken bouillon base",
	"beef stock concentrate":        "beef bouillon base",
	"veggie stock concentrate":      "vegetable bouillon base",
	"mushroom stock concentrate":    "mushroom bouillon base",
	"pork ramen stock concentrate":  "ramen soup base",
	"blackening spice":              "blackened seasoning",
	"cuban spice blend":             "cuban seasoning",
	"fajita spice blend":            "fajita seasoning",
	"mexican spice blend":           "taco seasoning",
	"shawarma spice blend":          "shawarma seasoning",
	"southwest spice blend":         "southwest seasoning",
	"sweet and smoky bbq seasoning": "bbq rub",
	"tuscan heat spice":             "tuscan seasoning",
}

// storeName returns what a store calls name, or "" when it goes by its own.
func storeName(name string) string {
	return storeNames[strings.ToLower(strings.TrimSpace(name))]
}
