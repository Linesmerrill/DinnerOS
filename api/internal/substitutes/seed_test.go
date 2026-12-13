package substitutes

import (
	"math/big"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// TestSeedStoreAlternatives is the shopping audit: a household that never
// wants to make a jar must still be able to cook every curated specialty
// ingredient from a normal grocery store. Every entry needs a store
// alternative, or a note saying what to do when there is no honest one.
func TestSeedStoreAlternatives(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatalf("LoadSeed() error = %v", err)
	}
	for _, sp := range seed.Specialties {
		stores := 0
		for _, o := range sp.Options {
			if o.Type == TypeStoreAlternative {
				stores++
			}
		}
		if stores == 0 && sp.Note == "" {
			t.Errorf("%s has no store alternative and no note: a household on the similar strategy has nothing to buy", sp.ID)
		}
		if n := utf8.RuneCountInString(sp.Note); n > MaxNoteLength {
			t.Errorf("%s: note is %d characters, over %d", sp.ID, n, MaxNoteLength)
		}
		// Both strategies must land on something for every curated entry.
		similar := strategyOption(sp, StrategySimilar)
		switch {
		case similar == nil:
			t.Errorf("%s: the similar strategy picks nothing", sp.ID)
		case stores > 0 && similar.Type != TypeStoreAlternative:
			t.Errorf("%s: similar picked a %s though a store alternative exists", sp.ID, similar.Type)
		}
		if closest := strategyOption(sp, StrategyClosest); closest == nil {
			t.Errorf("%s: the closest strategy picks nothing", sp.ID)
		}
		if strategyOption(sp, StrategyAsk) != nil {
			t.Errorf("%s: ask must pick nothing", sp.ID)
		}
	}
}

func TestSlug(t *testing.T) {
	for in, want := range map[string]string{
		"Tex-Mex Paste":                 "tex-mex-paste",
		"Sweet and Smoky BBQ Seasoning": "sweet-and-smoky-bbq-seasoning",
		"Sweet & Smoky BBQ Seasoning":   "sweet-and-smoky-bbq-seasoning",
		"Za'atar Spice":                 "zaatar-spice",
		"  Crème Fraîche ":              "creme-fraiche",
	} {
		if got := Slug(in); got != want {
			t.Errorf("Slug(%q) = %q, want %q", in, got, want)
		}
	}
}

func toGrocerySizes(t *testing.T, sizes []UnitSize) []grocery.UnitSize {
	t.Helper()
	var out []grocery.UnitSize
	for _, s := range sizes {
		q, err := ingredients.ParseQuantity(s.Quantity)
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, grocery.UnitSize{Unit: s.Per, Quantity: q, SizeUnit: s.Unit})
	}
	return out
}

// TestEmbeddedSeed checks the curated data a household gets.
func TestEmbeddedSeed(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatalf("LoadSeed() error = %v", err)
	}
	ids := map[string]Specialty{}
	for _, sp := range seed.Specialties {
		ids[sp.ID] = sp
	}
	// The most frequent specialty ingredients that aren't plain store products.
	for _, id := range []string{
		"chicken-stock-concentrate", "sweet-soy-glaze", "southwest-spice-blend", "sweet-thai-chili-sauce", "tex-mex-paste",
		"beef-stock-concentrate", "veggie-stock-concentrate", "ponzu-sauce", "cream-sauce-base", "smoky-red-pepper-crema",
		"fry-seasoning", "szechuan-paste", "tuscan-heat-spice", "mushroom-stock-concentrate", "pork-ramen-stock-concentrate",
		"mexican-spice-blend", "fajita-spice-blend", "shawarma-spice-blend", "bulgogi-sauce", "umami-ginger-sauce",
		"blackening-spice", "brown-sugar-bourbon-seasoning", "sesame-dressing", "miso-sauce-concentrate",
		"cheese-roux-concentrate", "garlic-ginger-scallion-paste", "sweet-and-smoky-bbq-seasoning",
		"tunisian-spice-blend", "cuban-spice-blend", "garlic-herb-butter", "beef-demi-glace", "chicken-demi-glace",
		"creme-fraiche",
	} {
		if _, ok := ids[id]; !ok {
			t.Errorf("seed is missing %s", id)
		}
	}
	// Ordinary store products and produce mixes are never flagged.
	keys := map[string]bool{}
	for _, sp := range seed.Specialties {
		keys[sp.Key] = true
		for _, k := range sp.AliasKeys {
			keys[k] = true
		}
	}
	for _, plain := range []string{"hoisin sauce", "bbq sauce", "gochujang sauce", "soy sauce", "tomato paste", "hot sauce", "italian seasoning", "coleslaw mix"} {
		if keys[plain] {
			t.Errorf("%q is a store product and must not be a specialty ingredient", plain)
		}
	}

	brands := []string{"hellofresh", "hello fresh", "blue apron", "home chef", "green chef", "everyplate", "every plate", "marley spoon", "dinnerly", "sunbasket", "gousto"}
	batches := 0
	for _, sp := range seed.Specialties {
		sizes := toGrocerySizes(t, sp.UnitSizes)
		if len(sp.UnitSizes) == 0 {
			t.Errorf("%s has no unit sizes, so recipes that count packets can't convert", sp.ID)
		}
		texts := append([]string{sp.Name}, sp.Aliases...)
		for _, o := range sp.Options {
			texts = append(texts, o.Name, o.Notes)
			texts = append(texts, o.Steps...)
			for _, c := range o.Ingredients {
				texts = append(texts, c.Name)
				ck := ingredients.NormalizeName(c.Name)
				if keys[ck] {
					t.Errorf("%s: ingredient %q is itself a specialty ingredient", o.ID, c.Name)
				}
				if c.Category == "" {
					category, confident := ingredients.Categorize(c.Name)
					if !confident || category == ingredients.CategoryMeatSeafood {
						t.Errorf("%s: ingredient %q categorizes as %s (confident %v); give it a category", o.ID, c.Name, category, confident)
					}
				}
			}
			switch o.Type {
			case TypeStoreAlternative:
				// Packet counts and the recipe's usual units convert to Per.
				// A packet sized only by weight is measured in oz, not spoons;
				// one sized both ways converts either through the packet.
				kinds := map[ingredients.Kind]bool{}
				for _, size := range sp.UnitSizes {
					kinds[unitKind(size.Unit)] = true
				}
				for _, from := range append([]string{"tsp", "tbsp", "oz"}, sp.UnitSizes[0].Per) {
					if u, _ := ingredients.LookupUnit(from); !u.Discrete() {
						per, _ := ingredients.LookupUnit(o.Per.Unit)
						if per.Kind != u.Kind && !kinds[u.Kind] {
							continue
						}
					}
					if _, ok := grocery.ConvertMeasure(ingredients.NewQuantity(1, 1).Rat(), from, o.Per.Unit, sizes); !ok {
						t.Errorf("%s: 1 %s doesn't convert to per %s", o.ID, from, o.Per.Unit)
					}
				}
			case TypeHouseMadeBatch:
				batches++
				if len(o.Steps) == 0 {
					t.Errorf("%s: a batch needs steps", o.ID)
				}
				for _, size := range sp.UnitSizes {
					if _, ok := grocery.ConvertMeasure(ingredients.NewQuantity(1, 1).Rat(), size.Per, o.Yield.Unit, sizes); !ok {
						t.Errorf("%s: 1 %s doesn't convert to the yield's %s", o.ID, size.Per, o.Yield.Unit)
					}
				}
			}
		}
		for _, text := range texts {
			lower := strings.ToLower(text)
			for _, b := range brands {
				if strings.Contains(lower, b) {
					t.Errorf("%s: %q names a brand", sp.ID, text)
				}
			}
		}
	}
	if batches < 15 {
		t.Errorf("seed has %d house-made batches, want at least 15", batches)
	}

	again, err := LoadSeed()
	if err != nil || again.Specialties[0].ContentHash != seed.Specialties[0].ContentHash || len(seed.Specialties[0].ContentHash) != 64 {
		t.Errorf("content hash isn't stable: %v", err)
	}
}

func TestParseSeedRejectsBadData(t *testing.T) {
	valid := `{"version": 1, "specialties": [{
		"id": "tex-mex-paste", "name": "Tex-Mex Paste", "aliases": ["Tex Mex Spice Paste"], "category": "condiments",
		"unitSizes": [{"per": "count", "quantity": "2", "unit": "tbsp"}],
		"defaultOptionId": "tex-mex-paste.store",
		"options": [
			{"id": "tex-mex-paste.store", "type": "store_alternative", "name": "Store mix", "per": {"quantity": "1", "unit": "tbsp"},
			 "ingredients": [{"name": "Tomato Paste", "quantity": "2", "unit": "tsp"}]},
			{"id": "tex-mex-paste.batch", "type": "house_made_batch", "name": "House blend", "yield": {"quantity": "10", "unit": "tbsp"},
			 "shelfLifeDays": 14, "steps": ["Stir."], "ingredients": [{"name": "Tomato Paste", "quantity": "6", "unit": "tbsp"}, {"name": "Salt"}]}
		]}]}`
	seed, err := ParseSeed([]byte(valid))
	if err != nil || len(seed.Specialties) != 1 {
		t.Fatalf("valid seed: %+v, %v", seed, err)
	}
	both := strings.Replace(valid, `{"per": "count", "quantity": "2", "unit": "tbsp"}`, `{"per": "count", "quantity": "2", "unit": "tbsp"}, {"per": "count", "quantity": "1", "unit": "oz"}`, 1)
	if s, err := ParseSeed([]byte(both)); err != nil || len(s.Specialties[0].UnitSizes) != 2 {
		t.Errorf("a packet sized in both volume and weight: %+v, %v", s, err)
	}
	sp := seed.Specialties[0]
	if sp.Key != "tex mex paste" || !slices.Equal(sp.AliasKeys, []string{"tex mex spice paste"}) || sp.Options[1].Ingredients[1].Quantity != "" || sp.SeedVersion != 1 {
		t.Errorf("parsed = %+v", sp)
	}
	for name, change := range map[string][2]string{
		"unknown field":      {`"category": "condiments"`, `"category": "condiments", "brand": "x"`},
		"wrong id":           {`"id": "tex-mex-paste", "name"`, `"id": "texmex", "name"`},
		"alias repeats name": {`"Tex Mex Spice Paste"`, `"Tex Mex Paste"`},
		"unknown category":   {`"category": "condiments"`, `"category": "sauces"`},
		"volume unit size":   {`"per": "count"`, `"per": "tbsp"`},
		"repeated unit size": {`{"per": "count", "quantity": "2", "unit": "tbsp"}`, `{"per": "count", "quantity": "2", "unit": "tbsp"}, {"per": "count", "quantity": "6", "unit": "tsp"}`},
		"missing default":    {`"defaultOptionId": "tex-mex-paste.store"`, `"defaultOptionId": "tex-mex-paste.other"`},
		"option prefix":      {`"id": "tex-mex-paste.batch"`, `"id": "batch"`},
		"unknown unit":       {`"quantity": "2", "unit": "tsp"`, `"quantity": "2", "unit": "dollop"`},
		"store no quantity":  {`{"name": "Tomato Paste", "quantity": "2", "unit": "tsp"}`, `{"name": "Tomato Paste"}`},
		"store no per":       {`"per": {"quantity": "1", "unit": "tbsp"},`, ``},
		"batch no yield":     {`"yield": {"quantity": "10", "unit": "tbsp"},`, ``},
		"batch no shelf":     {`"shelfLifeDays": 14,`, ``},
		"zero version":       {`"version": 1`, `"version": 0`},
		"bad fraction":       {`"quantity": "6"`, `"quantity": "six"`},
		"store-bought batch": {`"category": "condiments"`, `"category": "condiments", "storeBought": true`},
	} {
		data := strings.Replace(valid, change[0], change[1], 1)
		if data == valid {
			t.Fatalf("%s: the change didn't apply", name)
		}
		if _, err := ParseSeed([]byte(data)); err == nil {
			t.Errorf("%s: ParseSeed() error = nil", name)
		}
	}
	two := valid[:strings.LastIndex(valid, `}]}`)] + strings.Replace(`}]}`, `}]}`, `}, {"id": "tex-mex-spice-paste", "name": "Tex Mex Spice Paste", "category": "condiments", "defaultOptionId": "tex-mex-spice-paste.a",
		"options": [{"id": "tex-mex-spice-paste.a", "type": "store_alternative", "name": "A", "per": {"quantity": "1", "unit": "tbsp"}, "ingredients": [{"name": "Salt", "quantity": "1", "unit": "tsp"}]}]}]}`, 1)
	if _, err := ParseSeed([]byte(two)); err == nil || !strings.Contains(err.Error(), "already") {
		t.Errorf("a name that is another specialty's alias: error = %v", err)
	}
}

// A packet of any specialty takes at most 1 tsp of a bouillon base, the
// household's measure for a stock concentrate packet: the bases are far
// stronger than a meal-kit packet, and 4 tsp in a Tex-Mex Paste packet is
// several times too salty.
func TestSeedBouillonBaseIsAtMostOneTeaspoonPerPacket(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatal(err)
	}
	checked := 0
	for _, sp := range seed.Specialties {
		packet := map[string]UnitSize{}
		for _, us := range sp.UnitSizes {
			packet[us.Per] = us
		}
		for _, o := range sp.Options {
			if o.Type != TypeStoreAlternative || o.Per == nil {
				continue
			}
			// How many packets the option's "per" amount is.
			per := quantity(t, o.Per.Quantity)
			if o.Per.Unit != "count" && o.Per.Unit != "package" {
				us, ok := packet["count"]
				if !ok || us.Unit != o.Per.Unit {
					continue
				}
				per.Quo(per, quantity(t, us.Quantity))
			}
			for _, c := range o.Ingredients {
				if !strings.HasSuffix(c.Name, "Bouillon Base") {
					continue
				}
				checked++
				if c.Unit != "tsp" {
					t.Errorf("%s: %s is in %s, want tsp", o.ID, c.Name, c.Unit)
					continue
				}
				perPacket := new(big.Rat).Quo(quantity(t, c.Quantity), per)
				if perPacket.Cmp(big.NewRat(1, 1)) > 0 {
					t.Errorf("%s: %s tsp of %s per packet, want at most 1", o.ID, perPacket.RatString(), c.Name)
				}
			}
		}
	}
	if checked < 4 {
		t.Errorf("checked %d bouillon bases, want the stock concentrates and Tex-Mex Paste", checked)
	}
}

// A packet is red chile, onion and salt with a little tomato (its label), so
// the swap is 1 tsp of base, 2 tsp tomato paste and chili spices; 5 tsp of
// tomato paste tasted of tomato, not Tex-Mex.
func TestSeedTexMexPasteIsOneTeaspoonOfBasePerPacket(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatal(err)
	}
	for _, sp := range seed.Specialties {
		if sp.ID != "tex-mex-paste" {
			continue
		}
		o := sp.Options[0]
		if o.ID != "tex-mex-paste.store" || o.Per == nil || o.Per.Quantity != "1" || o.Per.Unit != "count" ||
			len(o.Ingredients) != 7 || o.Ingredients[0].Quantity != "1" || o.Ingredients[0].Unit != "tsp" ||
			o.Ingredients[1].Name != "Tomato Paste" || o.Ingredients[1].Quantity != "2" || o.Ingredients[1].Unit != "tsp" ||
			o.Ingredients[2].Name != "Chili Powder" || o.Ingredients[2].Quantity != "1" {
			t.Errorf("tex-mex store option = %+v per %+v", o.Ingredients, o.Per)
		}
		return
	}
	t.Fatal("no tex-mex-paste in the seed")
}

// Recipes weigh these sauces ("4 ounce" of Cream Sauce Base) while their
// store options are measured in spoons, so each packet is sized both ways and
// an amount in oz scales the option (Hark's review, build 123: the sauce's
// milk and flour had no amount on Shop).
func TestSeedSaucesRecipesWeighConvertToSpoons(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{"cream-sauce-base": "8", "sweet-thai-chili-sauce": "8", "bulgogi-sauce": "8"}
	for _, sp := range seed.Specialties {
		perTbsp, ok := want[sp.ID]
		if !ok {
			continue
		}
		delete(want, sp.ID)
		o := sp.Options[0]
		if o.Type != TypeStoreAlternative || o.Per == nil || o.Per.Unit != "tbsp" {
			t.Errorf("%s: first option %s isn't a store alternative per tbsp", sp.ID, o.ID)
			continue
		}
		got, ok := grocery.ConvertMeasure(ingredients.NewQuantity(4, 1).Rat(), "oz", "tbsp", toGrocerySizes(t, sp.UnitSizes))
		if !ok || got.Cmp(quantity(t, perTbsp)) != 0 {
			t.Errorf("%s: 4 oz = %v tbsp (%v), want %s", sp.ID, got, ok, perTbsp)
		}
	}
	for id := range want {
		t.Errorf("seed is missing %s", id)
	}
}

func quantity(t *testing.T, s string) *big.Rat {
	t.Helper()
	r, ok := new(big.Rat).SetString(s)
	if !ok {
		t.Fatalf("quantity %q", s)
	}
	return r
}

// storeBoughtWords name condiments and bottled sauces people buy ready-made.
// A seed entry whose name or alias contains one must be marked storeBought, so
// it is never suggested as homemade. Add to this list rather than to one entry.
var storeBoughtWords = []string{
	"ponzu", "soy sauce", "hoisin", "teriyaki", "sriracha", "fish sauce", "oyster sauce", "ketchup",
	"mayo", "mustard", "bbq sauce", "barbecue sauce", "salsa", "pesto", "chili sauce", "hot sauce",
	"dressing", "worcestershire", "relish", "aioli", "tahini", "marinara", "enchilada sauce",
}

// TestSeedStoreBoughtCondimentsHaveNoBatch is the rule that keeps the app from
// telling anyone to make ponzu: store-bought condiments and bottled sauces
// carry storeBought, and a storeBought entry has no house-made batch.
func TestSeedStoreBoughtCondimentsHaveNoBatch(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatalf("LoadSeed() error = %v", err)
	}
	flagged := map[string]bool{}
	for _, sp := range seed.Specialties {
		for _, key := range append([]string{sp.Key}, sp.AliasKeys...) {
			for _, word := range storeBoughtWords {
				if strings.Contains(" "+key+" ", " "+word+" ") && !sp.StoreBought {
					t.Errorf("%s names %q, a store-bought condiment: mark it storeBought", sp.ID, word)
				}
			}
		}
		if !sp.StoreBought {
			continue
		}
		flagged[sp.ID] = true
		for _, o := range sp.Options {
			if o.Type == TypeHouseMadeBatch {
				t.Errorf("%s is store-bought but offers the batch %s", sp.ID, o.ID)
			}
		}
		for _, strategy := range []Strategy{StrategySimilar, StrategyClosest} {
			if o := strategyOption(sp, strategy); o == nil || o.Type != TypeStoreAlternative {
				t.Errorf("%s under %s = %+v, want a store alternative", sp.ID, strategy, o)
			}
		}
	}
	for _, id := range []string{"ponzu-sauce", "sweet-thai-chili-sauce", "sesame-dressing"} {
		if !flagged[id] {
			t.Errorf("%s must be storeBought", id)
		}
	}
}

// The roux concentrate is butter and flour in the pan. Cheese is never part
// of it, and grated Parmesan is only a nice to have.
func TestRouxConcentrateIsButterAndFlour(t *testing.T) {
	seed, err := LoadSeed()
	if err != nil {
		t.Fatal(err)
	}
	for _, sp := range seed.Specialties {
		if sp.ID != "cheese-roux-concentrate" {
			continue
		}
		o, ok := sp.option(sp.DefaultOptionID)
		if !ok || o.Name != "Butter and flour roux" {
			t.Fatalf("default option = %+v, want Butter and flour roux", o)
		}
		var required, optional []string
		for _, c := range o.Ingredients {
			if strings.Contains(strings.ToLower(c.Name), "cheddar") {
				t.Errorf("%s must not be in the roux", c.Name)
			}
			if c.Optional {
				optional = append(optional, c.Name)
			} else {
				required = append(required, c.Name+" "+c.Quantity+" "+c.Unit)
			}
		}
		if want := []string{"Butter 1 tsp", "All-Purpose Flour 1 tsp"}; !slices.Equal(required, want) {
			t.Errorf("required = %v, want %v", required, want)
		}
		if want := []string{"Grated Parmesan Cheese"}; !slices.Equal(optional, want) {
			t.Errorf("optional = %v, want %v", optional, want)
		}
		return
	}
	t.Fatal("seed is missing cheese-roux-concentrate")
}
