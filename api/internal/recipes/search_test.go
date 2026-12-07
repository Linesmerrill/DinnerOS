package recipes

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"slices"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
)

// searchFixture is a library for the fuzzy search contract (decision 774),
// shared by the memory and MongoDB stores.
func searchFixture() ImportFile {
	recipe := func(id, name string, ingredientNames ...string) ImportRecipe {
		r := testRecipe(id, name)
		r.Headline, r.Cuisines, r.Tags = "", nil, nil
		r.Ingredients = nil
		for i, n := range ingredientNames {
			r.Ingredients = append(r.Ingredients, ImportIngredient{
				SourceIngredientID: id + "-" + string(rune(97+i)), Name: n,
				Amounts: []ImportAmount{{Servings: 2, RawText: n}},
			})
		}
		return r
	}
	tacos := recipe("s-tacos", "Beef Tacos", "ground beef", "tortillas")
	tacos.Cuisines = []string{"Mexican"}
	soup := recipe("s-soup", "Tomato Soup", "tomatoes", "basil")
	soup.Tags = []string{"Vegetarian"}
	return testFile(
		recipe("s-risotto", "Spring Risotto", "arborio rice", "asparagus", "parmesan"),
		recipe("s-tart", "Asparagus Tart", "puff pastry", "asparagus"),
		recipe("s-chicken", "Lemon-Herb Chicken", "chicken breasts", "lemon", "thyme"),
		recipe("s-waffles", "Liège Waffles", "flour", "pearl sugar"),
		recipe("s-pie", "Shepherd's Pie", "ground lamb", "potatoes"),
		tacos, soup,
		recipe("s-stock", "Chicken Stock Rice", "chicken stock concentrate", "jasmine rice"),
		recipe("s-noodles", "Chicken Noodles", "egg noodles", "chicken thighs"),
	)
}

func runSearchContract(t *testing.T, svc *Service, householdID string) {
	t.Helper()
	ctx := context.Background()
	search := func(t *testing.T, q ListQuery) []string {
		t.Helper()
		page, err := svc.List(ctx, householdID, q)
		if err != nil {
			t.Fatalf("List(%+v) error = %v", q, err)
		}
		out := []string{}
		for _, it := range page.Items {
			out = append(out, it.Name)
		}
		return out
	}
	for _, c := range []struct {
		name, q string
		want    []string
	}{
		{"misspelled and reordered", "chiken lemon", []string{"Lemon-Herb Chicken"}},
		{"swapped letters", "lmeon", []string{"Lemon-Herb Chicken"}},
		{"accents", "liege waffels", []string{"Liège Waffles"}},
		{"apostrophes", "shepherds", []string{"Shepherd's Pie"}},
		{"prefix", "risot", []string{"Spring Risotto"}},
		{"ingredient only", "parmesan", []string{"Spring Risotto"}},
		{"name matches rank above ingredient matches", "asparagus", []string{"Asparagus Tart", "Spring Risotto"}},
		{"cuisine", "mexican", []string{"Beef Tacos"}},
		{"tag", "vegetarian", []string{"Tomato Soup"}},
		{"every word must match", "chicken waffles", []string{}},
	} {
		t.Run(c.name, func(t *testing.T) {
			if got := search(t, ListQuery{Search: c.q}); !slices.Equal(got, c.want) {
				t.Errorf("search %q = %v, want %v", c.q, got, c.want)
			}
		})
	}

	t.Run("ranked pages by offset", func(t *testing.T) {
		// Three names say chicken; equal scores keep name order.
		want := []string{"Chicken Noodles", "Chicken Stock Rice", "Lemon-Herb Chicken"}
		var got []string
		q := ListQuery{Search: "chicken", Limit: 2}
		for range 5 {
			page, err := svc.List(ctx, householdID, q)
			if err != nil {
				t.Fatal(err)
			}
			for _, it := range page.Items {
				got = append(got, it.Name)
			}
			if page.NextCursor == "" {
				break
			}
			q.Cursor = page.NextCursor
		}
		if !slices.Equal(got, want) {
			t.Errorf("pages = %v, want %v", got, want)
		}
	})

	t.Run("a cursor from before ranking carries on after its recipe", func(t *testing.T) {
		first, err := svc.List(ctx, householdID, ListQuery{Search: "chicken", Limit: 1})
		if err != nil || len(first.Items) != 1 {
			t.Fatalf("first page = %+v, %v", first, err)
		}
		b, _ := json.Marshal(cursorPayload{Sort: SortName, Name: first.Items[0].Name, ID: first.Items[0].ID})
		old := base64.RawURLEncoding.EncodeToString(b)
		got := search(t, ListQuery{Search: "chicken", Cursor: old})
		if want := []string{"Chicken Stock Rice", "Lemon-Herb Chicken"}; !slices.Equal(got, want) {
			t.Errorf("after old cursor = %v, want %v", got, want)
		}
	})

	t.Run("empty search keeps name order and keyset cursors", func(t *testing.T) {
		page, err := svc.List(ctx, householdID, ListQuery{Limit: 2})
		if err != nil || len(page.Items) != 2 || page.Items[0].Name != "Asparagus Tart" {
			t.Fatalf("page = %+v, %v", page, err)
		}
		c, err := decodeCursor(page.NextCursor, SortName)
		if err != nil || c.Offset != 0 {
			t.Errorf("cursor = %+v, %v; want a keyset cursor", c, err)
		}
		for _, it := range page.Items {
			if it.Cuisines != nil || it.IngredientNames != nil {
				t.Errorf("plain list carries search fields: %+v", it)
			}
		}
	})
}

func TestSearchContract(t *testing.T) {
	svc := NewService(newMemoryStore())
	mustImport(t, svc, "hh", searchFixture())
	mustImport(t, svc, "other-hh", testFile(testRecipe("r-other", "Asparagus Soup Elsewhere")))
	runSearchContract(t, svc, "hh")
}

func TestIntegrationSearchContract(t *testing.T) {
	svc, _, _ := newTestMongoService(t)
	hh := bson.NewObjectID().Hex()
	mustImport(t, svc, hh, searchFixture())
	mustImport(t, svc, bson.NewObjectID().Hex(), testFile(testRecipe("r-other", "Asparagus Soup Elsewhere")))
	runSearchContract(t, svc, hh)
}
