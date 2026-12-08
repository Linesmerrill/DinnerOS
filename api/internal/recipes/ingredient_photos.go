package recipes

import (
	_ "embed"
	"net/url"
	"path"
	"slices"
	"strings"
)

// An ingredient's thumbnail shows the ingredient, or nothing: the app then
// draws its one fallback. A meal kit's catalog sometimes pictures an
// ingredient as a finished dish (diced chicken thighs in a skillet), and a
// dish beside raw lemons and scallions reads as a mistake. dish_photos.txt
// lists those photos, and they are dropped wherever an ingredient is read.

//go:embed dish_photos.txt
var dishPhotosFile string

var dishPhotoIDs = loadDishPhotos(dishPhotosFile)

func loadDishPhotos(file string) map[string]bool {
	ids := map[string]bool{}
	for line := range strings.SplitSeq(file, "\n") {
		line, _, _ = strings.Cut(line, "#")
		if id := strings.ToLower(strings.TrimSpace(line)); id != "" {
			ids[id] = true
		}
	}
	return ids
}

// photoSwaps are catalog photos that show the right ingredient but read as
// another at thumbnail size, each with the file to show instead (build 122,
// Hark's review item 16). The chopped chicken breast photo is a pile of small
// pink pieces that reads as ground meat beside "Chicken Breasts", so chicken
// breast rows show the raw chicken breasts of the cutlets photo.
var photoSwaps = map[string]string{
	"64e58fc941604e0cb91563c1": "59c2b202c288007f56514711-4f7e3ff4.png", // chopped chicken breast
	"5ab2a22030006c610e61b892": "59c2b202c288007f56514711-4f7e3ff4.png", // chicken breast strips
}

// ownPhotoKeys are ingredients that keep their own catalog photo where
// photoSwaps would show another: the chopped chicken photo reads as ground
// meat beside "Chicken Breasts", but it is the right picture of chopped
// chicken and of strips. Swapping it for them too made Chopped Chicken
// Breast, Chicken Breast Strips, Chicken Breasts and Chicken Cutlets one
// photo (Hark's build 124 review: several chicken items shared a photo).
var ownPhotoKeys = map[string][]string{
	"64e58fc941604e0cb91563c1": {"chopped chicken breast", "chopped chicken breasts", "diced chicken breast", "diced chicken breasts"},
	"5ab2a22030006c610e61b892": {"chicken breast strips", "chicken strips"},
}

// photoFits are catalog photos that don't sit on the thumbnail's plate like
// the rest, each with how the app frames it, carried in the URL's fragment
// (never sent to the photo server): "plate" for one shot with no dish,
// filling its square edge to edge, shown smaller on a drawn plate (Ground
// Turkey); "zoom" for one on a square card, shown closer so the card's
// edges fall outside the circle (Black Pepper). Hark's build 124 review.
var photoFits = map[string]string{
	"5613edecf8b25e003c8b4567": "plate",
	"5566dc00f8b25e5b298b4568": "zoom",
}

// PhotoFitFragment is the URL fragment that carries a photo's framing.
const PhotoFitFragment = "fit="

// fitted is photo with its framing in the fragment, when it has one.
func fitted(photo string) string {
	if photo == "" || strings.Contains(photo, "#") {
		return photo
	}
	if fit, ok := photoFits[photoID(photo)]; ok {
		return photo + "#" + PhotoFitFragment + fit
	}
	return photo
}

// wrongFoodPhotos are catalog photos of another food than the ingredient
// they are filed under, by photo ID and the ingredient keys they are wrong
// for. The photo stays right for any other ingredient that uses it. The
// catalog's Grape Tomatoes photo shows roma tomatoes (Hark's build 121
// review, round 3); the catalog has no grape or cherry tomato photo, so the
// row shows the app's fallback instead.
var wrongFoodPhotos = map[string][]string{
	"64b6744fd4684302b8753e64": {"grape tomato", "grape tomatoes", "cherry tomato", "cherry tomatoes"},
}

// gonePhotos are catalog photos the photo server no longer has: it answers
// with a short XML error instead of an image, so the app drew the row's
// letter. They are dropped like a dish photo, and keyPhotos fills in where it
// can. The catalog's Vegetable Oil file is gone (Hark's build 136 review: the
// starter stir-fry's Vegetable Oil showed a "V").
var gonePhotos = map[string]bool{
	"5566d4f94dab715a078b4568": true, // vegetable oil
}

// catalogPhotoBase is where the meal kit's catalog keeps its ingredient photos.
const catalogPhotoBase = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/ingredient/"

// keyPhotos are catalog photos for common ingredients that some recipes name
// without a photo or with a wrong one (Hark's build 121 review, round 4: the
// starter pesto's basil, pepper flakes and black pepper, and the meal kit's
// tofu and pork chops showed letters). Each is the catalog's own photo of that
// ingredient, or of the same food under its catalog name (black pepper is the
// catalog's Pepper, red pepper flakes its Chili Flakes). A stored photo wins,
// unless it is wrong for the ingredient.
var keyPhotos = map[string]string{
	"grape tomato":      "554a385afd2cb9324b8b456c-344873b8.png",
	"grape tomatoes":    "554a385afd2cb9324b8b456c-344873b8.png",
	"cherry tomato":     "554a385afd2cb9324b8b456c-344873b8.png",
	"cherry tomatoes":   "554a385afd2cb9324b8b456c-344873b8.png",
	"basil":             "64b67452a7c1f8a1e13bae58-dd6aeeec.png",
	"fresh basil":       "64b67452a7c1f8a1e13bae58-dd6aeeec.png",
	"black pepper":      "5566dc00f8b25e5b298b4568-b5daf661.png",
	"red pepper flakes": "554a35f4fd2cb9cf488b4569-6f0638f4.png",
	"chili flakes":      "554a35f4fd2cb9cf488b4569-6f0638f4.png",
	"pork chop":         "554a3a04fd2cb9324b8b456e-d68749c2.png",
	"pork chops":        "554a3a04fd2cb9324b8b456e-d68749c2.png",
	"tofu":              "68d57d91d232ff05cfc441d1-8909ca87.png",
	// The catalog's Vegetable Oil file is gone (gonePhotos): its Cooking Oil
	// photo is a dish of the same plain oil (Hark's build 136 review).
	"vegetable oil": cookingOilPhoto,
	"canola oil":    cookingOilPhoto,
	"neutral oil":   cookingOilPhoto,
	"cooking oil":   cookingOilPhoto,
	// Every protein a recipe can be swapped to (customize's table), so a swap never shows letters
	// where its photo goes (build 123 round 9 sweep: Ground Turkey on a catalog copy without its
	// photo). Production's catalog photos; the catalog has none of sirloin or cod and none stored
	// for salmon fillets, so those show the same food under the catalog's name (Ranch Steak,
	// Tilapia, Salmon, Italian Chicken Sausage Mix).
	"ground beef":            "554a35754dab71d76f8b4568-701b4bc8.png",
	"ground pork":            "64b6744ba7c1f8a1e13bab68-2ee8d35b.png",
	"ground turkey":          "5613edecf8b25e003c8b4567-98a80922.png",
	"ground chicken":         "64b67450d4684302b8753ec4-0fea2ffd.png",
	"chopped chicken breast": "64aee763bf53a3eb58aab739-0eed08c8.png",
	"chicken breast strips":  "5ab2a22030006c610e61b892-5690f4a0.png",
	"chicken cutlets":        "59c2b202c288007f56514711-4f7e3ff4.png",
	// The catalog's raw chicken breasts (its "554a2efa…" file is gone: the server answers 404).
	"chicken breasts":         "59c2b202c288007f56514711-4f7e3ff4.png",
	"diced chicken thighs":    "642c39c6a0dc9f0d1209205f-0ffca9bc.png",
	"pork tenderloin":         "5567235df8b25e472f8b4567-07475c37.png",
	"pork cutlets":            "5a562d47c2880076fb73e771-04ac922b.jpg",
	"sirloin steak":           "5a5fb3c32c3e084568258352-44ec0f84.png",
	"ranch steak":             "5a5fb3c32c3e084568258352-44ec0f84.png",
	"bavette steak":           "5d702b677d730d00082aa80a-bb748105.png",
	"beef tenderloin steak":   "64b67450a7c1f8a1e13bad71-a1b8ba5e.png",
	"italian pork sausage":    "64b67453a7c1f8a1e13baeca-c3c3c5a6.png",
	"italian chicken sausage": "595d109099052d17e837c322-626ae324.png",
	"shrimp":                  "696fc1e7384e652ce6a4ba1d-9d081bf6.png",
	"salmon fillets":          "68d57e85d232ff05cfc441e8-f7e339d4.png",
	"tilapia":                 "64b6744fa7c1f8a1e13bad23-7dd86625.png",
	"barramundi":              "5c1aab73c445fa389b7b1c02-af92a197.png",
	"cod":                     "64b6744fa7c1f8a1e13bad23-7dd86625.png",
	// The catalog has no pine nuts (Hark's build 121 review, round 5): a public domain photo of
	// shelled pine nuts on Wikimedia Commons (File:P_armandii_nuts.jpg, "released into the
	// public domain ... worldwide").
	"pine nuts":         pineNutsPhoto,
	"pine nut":          pineNutsPhoto,
	"toasted pine nuts": pineNutsPhoto,
}

const cookingOilPhoto = "606db3ad4f75e662fe596b59-3600be54.png"

const pineNutsPhoto = "https://upload.wikimedia.org/wikipedia/commons/thumb/6/63/P_armandii_nuts.jpg/500px-P_armandii_nuts.jpg"

// photoID is the catalog's ID for a photo URL: the start of its file name,
// lower case, or "" when raw isn't a URL.
func photoID(raw string) string {
	u, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	base := strings.ToLower(path.Base(u.Path))
	base = strings.TrimSuffix(base, path.Ext(base))
	id, _, _ := strings.Cut(base, "-")
	return id
}

// IngredientPhotoFor is IngredientPhoto for the ingredient keyed key: also
// "" when the photo shows another food than that ingredient.
// When that leaves no photo, a known catalog photo for the key fills in.
func IngredientPhotoFor(key, raw string) string {
	key = strings.ToLower(strings.TrimSpace(key))
	photo := IngredientPhoto(raw)
	if raw = strings.TrimSpace(raw); photo != "" && slices.Contains(ownPhotoKeys[photoID(raw)], key) {
		photo = raw
	}
	for _, k := range wrongFoodPhotos[photoID(photo)] {
		if k == key {
			photo = ""
		}
	}
	if photo == "" {
		if file, ok := keyPhotos[key]; ok {
			if strings.HasPrefix(file, "https://") {
				return fitted(file)
			}
			return fitted(catalogPhotoBase + file)
		}
	}
	return fitted(photo)
}

// IngredientPhoto returns raw, "" when it is a photo of a cooked dish rather
// than of the ingredient, or the photo to show instead of one that reads as
// another ingredient.
func IngredientPhoto(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if _, err := url.Parse(raw); err != nil {
		return raw
	}
	id := photoID(raw)
	if dishPhotoIDs[id] || gonePhotos[id] {
		return ""
	}
	if file, ok := photoSwaps[id]; ok {
		cut := strings.LastIndex(raw, "/")
		return raw[:cut+1] + file
	}
	return raw
}
