package recipes

import (
	"strings"
	"testing"
)

func TestIngredientPhotoDropsDishPhotos(t *testing.T) {
	const hf = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/ingredient/"
	for _, tc := range []struct{ in, want string }{
		// Diced chicken thighs pictured cooked in a skillet (Hark's build 122 review).
		{hf + "63e2899e70f16f525809c3b0-07d5337c.png", ""},
		{hf + "63E2899E70F16F525809C3B0-07d5337c.png", ""},
		// Chopped chicken breast and breast strips read as ground meat at
		// thumbnail size; they show the raw chicken breasts photo instead.
		{hf + "64e58fc941604e0cb91563c1-63d315d8.png", hf + "59c2b202c288007f56514711-4f7e3ff4.png"},
		{hf + "5ab2a22030006c610e61b892-5690f4a0.png", hf + "59c2b202c288007f56514711-4f7e3ff4.png"},
		// Raw chicken cutlets are the ingredient itself.
		{hf + "59c2b202c288007f56514711-4f7e3ff4.png", hf + "59c2b202c288007f56514711-4f7e3ff4.png"},
		{"https://img.hellofresh.com/hellofresh_s3/image/554a302ffd2cb9324b8b4569.png", "https://img.hellofresh.com/hellofresh_s3/image/554a302ffd2cb9324b8b4569.png"},
		{"", ""},
		{"  ", ""},
	} {
		if got := IngredientPhoto(tc.in); got != tc.want {
			t.Errorf("IngredientPhoto(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
	if len(dishPhotoIDs) == 0 {
		t.Fatal("dish_photos.txt listed nothing")
	}
}

func TestReadIngredientsDropDishPhotos(t *testing.T) {
	d := ingredientDoc{Name: "Diced Chicken Thighs",
		ImageURL: "https://img.hellofresh.com/hellofresh_s3/ingredient/63e2899e70f16f525809c3b0-07d5337c.png"}
	if got := d.toIngredient().ImageURL; got != "" {
		t.Errorf("a dish photo stood in for the ingredient: %q", got)
	}
}

// The catalog's Grape Tomatoes photo shows roma tomatoes (Hark's build 121
// review, round 3): grape and cherry tomato rows show the catalog's grape
// tomato photo instead (round 4), and any other ingredient filed with the roma
// photo keeps it.
func TestAPhotoOfAnotherFoodIsSwappedForThatIngredientOnly(t *testing.T) {
	const roma = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/ingredient/64b6744fd4684302b8753e64-05a2d0c8.png"
	const grape = catalogPhotoBase + "554a385afd2cb9324b8b456c-344873b8.png"
	for _, key := range []string{"grape tomatoes", "Grape Tomatoes", "grape tomato", "cherry tomatoes", " cherry tomato "} {
		if got := IngredientPhotoFor(key, roma); got != grape {
			t.Errorf("IngredientPhotoFor(%q) = %q, want the grape tomato photo", key, got)
		}
	}
	for _, key := range []string{"roma tomatoes", "tomatoes", ""} {
		if got := IngredientPhotoFor(key, roma); got != roma {
			t.Errorf("IngredientPhotoFor(%q) = %q, want the photo", key, got)
		}
	}
	// The other rules still apply.
	const hf = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/ingredient/"
	// A dish photo is dropped; diced chicken thighs, a swap target, fall back to their catalog photo.
	if got := IngredientPhotoFor("diced chicken thighs", hf+"63e2899e70f16f525809c3b0-07d5337c.png"); got != hf+"642c39c6a0dc9f0d1209205f-0ffca9bc.png" {
		t.Errorf("a dish photo came back, or no catalog photo filled in: %q", got)
	}
	if got := IngredientPhotoFor("chicken thigh stew", hf+"63e2899e70f16f525809c3b0-07d5337c.png"); got != "" {
		t.Errorf("a dish photo came back: %q", got)
	}
	if got := IngredientPhotoFor("chicken breasts", hf+"64e58fc941604e0cb91563c1-63d315d8.png"); got != hf+"59c2b202c288007f56514711-4f7e3ff4.png" {
		t.Errorf("the swap was lost: %q", got)
	}

	d := ingredientDoc{Key: "grape tomatoes", Name: "Grape Tomatoes", ImageURL: roma}
	if got := d.toIngredient().ImageURL; got != grape {
		t.Errorf("Grape Tomatoes read with the roma photo: %q", got)
	}
}

// Hark's build 121 review, round 4: the starter pesto's basil and pepper and
// the meal kit's tofu and pork chops had no photo and showed letters. Known
// ingredients get the catalog's photo; a stored photo still wins; an unknown
// one stays without.
func TestKnownIngredientsWithNoPhotoGetTheCatalogs(t *testing.T) {
	for key, file := range map[string]string{
		"fresh basil": "64b67452a7c1f8a1e13bae58-dd6aeeec.png", "black pepper": "5566dc00f8b25e5b298b4568-b5daf661.png",
		"red pepper flakes": "554a35f4fd2cb9cf488b4569-6f0638f4.png", "tofu": "68d57d91d232ff05cfc441d1-8909ca87.png",
		"Pork Chops": "554a3a04fd2cb9324b8b456e-d68749c2.png",
	} {
		if got := IngredientPhotoFor(key, ""); strings.Split(got, "#")[0] != catalogPhotoBase+file {
			t.Errorf("IngredientPhotoFor(%q) = %q", key, got)
		}
	}
	const own = "https://example.org/basil.jpg"
	if got := IngredientPhotoFor("fresh basil", own); got != own {
		t.Errorf("a stored photo was replaced: %q", got)
	}
	if got := IngredientPhotoFor("pine nuts", ""); got != pineNutsPhoto {
		t.Errorf("pine nuts = %q, want the public domain photo", got)
	}
	if got := IngredientPhotoFor("saffron threads", ""); got != "" {
		t.Errorf("an unknown ingredient got a photo: %q", got)
	}
}

// Hark's build 124 review: Ground Turkey filled its tile edge to edge and
// Black Pepper showed a square card inside the circle. Their photos carry how
// the app frames them in the URL's fragment; every other photo carries none.
func TestPhotosThatDontSitOnAPlateSayHowToFrameThem(t *testing.T) {
	if got := IngredientPhotoFor("ground turkey", ""); !strings.HasSuffix(got, "#fit=plate") {
		t.Errorf("ground turkey = %q, want it framed on a plate", got)
	}
	if got := IngredientPhotoFor("black pepper", ""); !strings.HasSuffix(got, "#fit=zoom") {
		t.Errorf("black pepper = %q, want it zoomed past its card", got)
	}
	stored := catalogPhotoBase + "5613edecf8b25e003c8b4567-98a80922.png"
	if got := IngredientPhotoFor("Ground Turkey", stored); got != stored+"#fit=plate" {
		t.Errorf("stored ground turkey = %q", got)
	}
	for _, key := range []string{"ground beef", "fresh basil", "chicken cutlets"} {
		if got := IngredientPhotoFor(key, ""); got == "" || strings.Contains(got, "#") {
			t.Errorf("%s = %q, want a photo with no framing", key, got)
		}
	}
	// Framed once, however often it's read.
	if got := IngredientPhotoFor("ground turkey", IngredientPhotoFor("ground turkey", "")); strings.Count(got, "#") != 1 {
		t.Errorf("framed twice: %q", got)
	}
}

// Hark's build 124 review: several chicken items shared one photo. Chopped
// chicken and strips keep the catalog's chopped photo; whole breasts still
// show the raw breasts (build 122 item 16), so the two read apart.
func TestChickenItemsShowTheirOwnPhotos(t *testing.T) {
	chopped := catalogPhotoBase + "64e58fc941604e0cb91563c1-63d315d8.png"
	cutlets := catalogPhotoBase + "59c2b202c288007f56514711-4f7e3ff4.png"
	strips := catalogPhotoBase + "5ab2a22030006c610e61b892-5690f4a0.png"
	for key, want := range map[string]string{
		"Chopped Chicken Breast": chopped, "chicken breasts": cutlets, "boneless chicken breasts": cutlets,
		"Chicken Breast Strips": strips,
	} {
		raw := chopped
		if strings.Contains(strings.ToLower(key), "strips") {
			raw = strips
		}
		if got := IngredientPhotoFor(key, raw); got != want {
			t.Errorf("%s = %q, want %q", key, got, want)
		}
	}
	if got := IngredientPhotoFor("chicken breasts", ""); got != cutlets {
		t.Errorf("chicken breasts with no photo = %q, want the raw breasts", got)
	}
}

// Hark's build 136 review: the starter stir-fry's Vegetable Oil showed a "V".
// The catalog's Vegetable Oil file is gone (the photo server answers with an
// XML error), so the row shows the catalog's Cooking Oil photo instead.
func TestGonePhotosAreReplacedOrDropped(t *testing.T) {
	gone := catalogPhotoBase + "5566d4f94dab715a078b4568-88b229ec.png"
	oil := catalogPhotoBase + cookingOilPhoto
	for _, key := range []string{"vegetable oil", "Vegetable Oil", "canola oil", "neutral oil"} {
		if got := IngredientPhotoFor(key, gone); got != oil {
			t.Errorf("IngredientPhotoFor(%q, gone) = %q, want %q", key, got, oil)
		}
		if got := IngredientPhotoFor(key, ""); got != oil {
			t.Errorf("IngredientPhotoFor(%q, \"\") = %q, want %q", key, got, oil)
		}
	}
	if got := IngredientPhoto(gone); got != "" {
		t.Errorf("IngredientPhoto(gone) = %q, want none", got)
	}
	// An ingredient with no stand-in shows the app's fallback, not a broken photo.
	if got := IngredientPhotoFor("mystery oil", gone); got != "" {
		t.Errorf("IngredientPhotoFor(mystery oil, gone) = %q, want none", got)
	}
	// Cooking Oil keeps its own stored photo.
	own := catalogPhotoBase + "606db3ad4f75e662fe596b59-3600be54.png"
	if got := IngredientPhotoFor("cooking oil", own); got != own {
		t.Errorf("cooking oil = %q, want its own photo", got)
	}
}
