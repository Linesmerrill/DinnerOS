package fuzzy

import (
	"fmt"
	"math/rand/v2"
	"slices"
	"strings"
	"testing"
	"time"
)

// The same library and cases as ios/DinnerOSTests/FuzzySearchTests.swift, so
// the app and the API agree on what a search finds.
type item struct {
	name  string
	other []string
}

var library = []item{
	{"Lemon-Herb Chicken", []string{"chicken, lemon, thyme", "mediterranean", "quick"}},
	{"Shepherd's Pie", []string{"lamb, potatoes, peas", "british"}},
	{"Liège Waffles", []string{"flour, pearl sugar", "belgian", "breakfast"}},
	{"Beef Tacos", []string{"ground beef, tortillas", "mexican"}},
	{"Spaghetti Carbonara", []string{"pasta, eggs, guanciale", "italian"}},
	{"Asparagus Risotto", []string{"arborio rice, asparagus", "italian", "vegetarian"}},
	{"Tomato Soup", []string{"tomatoes, basil, chicken stock"}},
}

func search(q string) []string {
	got := Filter(library, q, func(it item) string { return it.name }, func(it item) []string { return it.other })
	out := []string{}
	for _, it := range got {
		out = append(out, it.name)
	}
	return out
}

func TestSearchMirrorsTheApp(t *testing.T) {
	all := []string{}
	for _, it := range library {
		all = append(all, it.name)
	}
	cases := []struct {
		group string
		query string
		want  []string
		// first, when set, checks only the top result.
		first bool
	}{
		// wordsInAnyOrder
		{"order", "chicken lemon", []string{"Lemon-Herb Chicken"}, true},
		{"order", "lemon chicken", []string{"Lemon-Herb Chicken"}, true},
		// punctuationAndAccents
		{"punctuation", "liege", []string{"Liège Waffles"}, false},
		{"punctuation", "LIÈGE waffles", []string{"Liège Waffles"}, false},
		{"punctuation", "shepherds pie", []string{"Shepherd's Pie"}, false},
		{"punctuation", "shepherd’s", []string{"Shepherd's Pie"}, false},
		{"punctuation", "lemon herb chicken", []string{"Lemon-Herb Chicken"}, false},
		{"punctuation", "  beef,  tacos!! ", []string{"Beef Tacos"}, false},
		// oneTypoForMidLengthWords
		{"one typo", "chiken", []string{"Lemon-Herb Chicken"}, true},
		{"one typo", "takos", []string{"Beef Tacos"}, false},
		{"one typo", "chkcen", []string{}, false},
		// twoTyposForLongWords
		{"two typos", "spagetti", []string{"Spaghetti Carbonara"}, false},
		{"two typos", "asparagsu", []string{"Asparagus Risotto"}, false},
		{"two typos", "carbonaar", []string{"Spaghetti Carbonara"}, false},
		// noTyposForShortWords
		{"short", "pie", []string{"Shepherd's Pie"}, false},
		{"short", "pye", []string{}, false},
		// prefixesAndPartialWords
		{"prefix", "spag", []string{"Spaghetti Carbonara"}, false},
		{"prefix", "risot", []string{"Asparagus Risotto"}, false},
		{"prefix", "bonara", []string{"Spaghetti Carbonara"}, false},
		// matchesIngredientsCuisineAndTags
		{"other fields", "guanciale", []string{"Spaghetti Carbonara"}, false},
		{"other fields", "mexican", []string{"Beef Tacos"}, false},
		{"other fields", "vegetarian", []string{"Asparagus Risotto"}, false},
		{"other fields", "italian rice", []string{"Asparagus Risotto"}, false},
		// nameMatchesRankFirst
		{"ranking", "chicken", []string{"Lemon-Herb Chicken", "Tomato Soup"}, false},
		{"ranking", "tomato", []string{"Tomato Soup"}, false},
		// everyWordMustMatch
		{"every word", "chicken waffles", []string{}, false},
		{"every word", "zzzz", []string{}, false},
		// emptyQueryKeepsEverythingInOrder
		{"empty", "", all, false},
		{"empty", "   ", all, false},
	}
	for _, c := range cases {
		t.Run(c.group+"/"+c.query, func(t *testing.T) {
			got := search(c.query)
			if c.first {
				if len(got) == 0 || got[0] != c.want[0] {
					t.Fatalf("search(%q) = %v, want %q first", c.query, got, c.want[0])
				}
				return
			}
			if !slices.Equal(got, c.want) {
				t.Fatalf("search(%q) = %v, want %v", c.query, got, c.want)
			}
		})
	}
}

func TestAllowedEdits(t *testing.T) {
	for n, want := range map[int]int{0: 0, 3: 0, 4: 1, 7: 1, 8: 2, 20: 2} {
		if got := AllowedEdits(n); got != want {
			t.Errorf("AllowedEdits(%d) = %d, want %d", n, got, want)
		}
	}
}

func TestCompanionsMatchWhatTheyGoWith(t *testing.T) {
	type companion struct {
		id, name, summary string
		cuisines, meals   []string
	}
	list := []companion{
		{id: "1", name: "Chips and salsa", cuisines: []string{"mexican"}, summary: "Goes with Mexican"},
		{id: "2", name: "Garlic Bread", meals: []string{"pasta"}, summary: "Goes with pasta meals"},
	}
	ids := func(q string) []string {
		var out []string
		for _, c := range Filter(list, q, func(c companion) string { return c.name },
			func(c companion) []string { return append(append([]string{c.summary}, c.cuisines...), c.meals...) }) {
			out = append(out, c.id)
		}
		return out
	}
	for q, want := range map[string][]string{"garlc": {"2"}, "mexican": {"1"}, "salsa chips": {"1"}} {
		if got := ids(q); !slices.Equal(got, want) {
			t.Errorf("%q = %v, want %v", q, got, want)
		}
	}
}

func TestNormalize(t *testing.T) {
	for in, want := range map[string]string{
		"Liège":             "liege",
		"Shepherd's":        "shepherds",
		"Lemon-Herb":        "lemon herb",
		"CRÈME brûlée":      "creme brulee",
		"Smørrebrød":        "smorrebrod",
		"ＡＢＣ":               "abc", // full width
		"Jalapeño & Queso!": "jalapeno   queso ",
	} {
		if got := Normalize(in); got != want {
			t.Errorf("Normalize(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestScore(t *testing.T) {
	for _, c := range []struct {
		word, token string
		want        int
	}{
		{"taco", "taco", ScoreExact},
		{"tac", "tacos", ScorePrefix},
		{"bonara", "carbonara", ScoreInside},
		{"on", "carbonara", 0}, // under 3 letters is not "inside"
		{"takos", "tacos", ScoreTypo},
		{"chik", "chicken", ScoreTypo}, // typed so far, with a typo
		{"pye", "pie", 0},
		{"toamto", "tomato", ScoreTypo}, // swapped letters are one typo
		{"walmrat", "walmart", ScoreTypo},
		{"tmoatoe", "tomato", 0},
	} {
		if got := Score(c.word, c.token); got != c.want {
			t.Errorf("Score(%q, %q) = %d, want %d", c.word, c.token, got, c.want)
		}
	}
}

func TestSearchFuncKeepsOnlyAllowed(t *testing.T) {
	x := NewIndex(len(library), func(i int) string { return library[i].name }, func(i int) []string { return library[i].other })
	got := x.SearchFunc("chicken", func(i int) bool { return library[i].name != "Lemon-Herb Chicken" })
	if len(got) != 1 || library[got[0].Index].name != "Tomato Soup" || got[0].InName {
		t.Fatalf("got %+v", got)
	}
}

// syntheticRecipes builds n recipes from a realistic vocabulary.
func syntheticRecipes(n int) []item {
	r := rand.New(rand.NewPCG(1, 2))
	adjectives := []string{"Lemon-Herb", "Smoky", "Crispy", "Creamy", "Spicy", "Garlic", "Honey", "Sesame", "Roasted", "Grilled", "Shepherd's", "Liège", "Thai", "Korean", "Cajun", "Tuscan"}
	mains := []string{"Chicken", "Salmon", "Beef", "Pork", "Tofu", "Shrimp", "Lamb", "Turkey", "Chickpea", "Mushroom", "Cod", "Halloumi"}
	dishes := []string{"Tacos", "Risotto", "Curry", "Stir-Fry", "Bowls", "Pasta", "Burgers", "Salad", "Soup", "Skewers", "Flatbreads", "Pie", "Noodles", "Bake"}
	ingredients := []string{"asparagus", "basil", "zucchini", "bell pepper", "red onion", "garlic", "ginger", "soy sauce", "coconut milk", "tomato paste", "jasmine rice", "arborio rice", "parmesan", "feta", "spinach", "kale", "cilantro", "lime", "lemon", "chili flakes", "black beans", "corn", "sour cream", "tortillas", "chicken stock concentrate", "butter", "cream", "potatoes", "carrots", "peas", "broccoli", "cauliflower", "sweet potato", "honey", "sesame oil", "panko", "mozzarella", "cheddar", "scallions", "thyme"}
	cuisines := []string{"italian", "mexican", "thai", "korean", "american", "french", "indian", "japanese", "mediterranean", "british"}
	tags := []string{"quick", "family friendly", "vegetarian", "spicy", "high protein", "low carb", "one pot", "calorie smart"}
	out := make([]item, n)
	for i := range out {
		name := fmt.Sprintf("%s %s %s", adjectives[r.IntN(len(adjectives))], mains[r.IntN(len(mains))], dishes[r.IntN(len(dishes))])
		var lines []string
		for range 8 + r.IntN(6) {
			lines = append(lines, ingredients[r.IntN(len(ingredients))])
		}
		out[i] = item{name: name, other: []string{
			"with " + strings.Join(lines[:2], " and "), strings.Join(lines, ", "),
			cuisines[r.IntN(len(cuisines))], tags[r.IntN(len(tags))], tags[r.IntN(len(tags))],
		}}
	}
	return out
}

var benchQueries = []string{"c", "ch", "chi", "chik", "chicken", "chiken tacos", "lemon chicken", "asparagus", "spagetti", "liege", "shepherds pie", "creamy tuscan salmon", "thai curry coconut", "zzzz"}

func BenchmarkSearch5000(b *testing.B) {
	recipes := syntheticRecipes(5000)
	x := NewIndex(len(recipes), func(i int) string { return recipes[i].name }, func(i int) []string { return recipes[i].other })
	b.ResetTimer()
	for i := 0; b.Loop(); i++ {
		x.Search(benchQueries[i%len(benchQueries)])
	}
}

func BenchmarkNewIndex5000(b *testing.B) {
	recipes := syntheticRecipes(5000)
	for b.Loop() {
		NewIndex(len(recipes), func(i int) string { return recipes[i].name }, func(i int) []string { return recipes[i].other })
	}
}

// TestSearch5000IsFast keeps a keystroke search over 5,000 recipes under the
// 100 ms p95 target with plenty of room (it is a few ms on a laptop).
func TestSearch5000IsFast(t *testing.T) {
	if testing.Short() {
		t.Skip("timing")
	}
	recipes := syntheticRecipes(5000)
	x := NewIndex(len(recipes), func(i int) string { return recipes[i].name }, func(i int) []string { return recipes[i].other })
	var took []time.Duration
	for range 10 {
		for _, q := range benchQueries {
			start := time.Now()
			x.Search(q)
			took = append(took, time.Since(start))
		}
	}
	slices.Sort(took)
	p95 := took[len(took)*95/100]
	t.Logf("5,000 recipes: p50 %v, p95 %v, max %v", took[len(took)/2], p95, took[len(took)-1])
	if p95 > 100*time.Millisecond {
		t.Fatalf("p95 %v is over 100ms", p95)
	}
	if got := x.Search("asparagus"); len(got) == 0 {
		t.Fatal("asparagus found nothing")
	}
}
