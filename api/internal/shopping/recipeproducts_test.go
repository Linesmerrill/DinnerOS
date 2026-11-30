package shopping

import (
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
)

// Recipe IDs are made up.
const (
	tacosID = "66e5a1f2c3b4a5d6e7f80201"
	chiliID = "66e5a1f2c3b4a5d6e7f80202"
	salsaID = "66e5a1f2c3b4a5d6e7f80110"
)

// salsaList is a week with salsa in two meals: 16 oz for Chili, 8 oz for
// Tacos, planned Tacos first.
func salsaList(t *testing.T) planning.GroceryList {
	t.Helper()
	week, err := planning.ParseWeek("2026-W48")
	if err != nil {
		t.Fatal(err)
	}
	tacos := grocery.Source{RecipeID: tacosID, RecipeName: "Tacos"}
	chili := grocery.Source{RecipeID: chiliID, RecipeName: "Chili"}
	return planning.GroceryList{
		Week:  week,
		Meals: []planning.GroceryMeal{{RecipeID: tacosID, RecipeName: "Tacos"}, {RecipeID: chiliID, RecipeName: "Chili"}},
		Categories: []planning.GroceryCategory{{Category: "pantry", Items: []grocery.Item{{
			IngredientKey: salsaID, Name: "Salsa", Status: grocery.StatusToBuy,
			Amounts: []grocery.Amount{groceryAmount(t, "24", "oz")},
			Sources: []grocery.Source{chili, tacos},
			Shares: []grocery.Share{
				{Source: chili, Amounts: []grocery.Amount{groceryAmount(t, "16", "oz")}},
				{Source: tacos, Amounts: []grocery.Amount{groceryAmount(t, "8", "oz")}},
			},
		}}}},
	}
}

func salsaPrefs(extra ...Preference) []Preference {
	return append([]Preference{
		{IngredientKey: salsaID, ProductID: "200000001", DisplayName: "Hot Salsa 16 oz", PackageSize: &PackageSize{Quantity: "16", Unit: "oz"}},
	}, extra...)
}

func TestRecipeProductKey(t *testing.T) {
	key := RecipeProductKey(salsaID, tacosID)
	if key != salsaID+"@"+tacosID {
		t.Fatalf("key = %q", key)
	}
	if base, recipe := splitRecipeKey(key); base != salsaID || recipe != tacosID {
		t.Errorf("split = %q, %q", base, recipe)
	}
	if base, recipe := splitRecipeKey("name:red onion"); base != "name:red onion" || recipe != "" {
		t.Errorf("plain split = %q, %q", base, recipe)
	}
	if catalogID(key) != salsaID {
		t.Errorf("catalogID = %q", catalogID(key))
	}
	if catalogID(RecipeProductKey("name:salsa", tacosID)) != "" {
		t.Error("a named ingredient's per-recipe key has no catalog ID")
	}

	for in, want := range map[string]string{
		key:                              key,
		" " + strings.ToUpper(key) + " ": key,
		"name:salsa verde@" + tacosID:    "name:salsa verde@" + tacosID,
		"name:salsa verde@" + strings.ToUpper(tacosID): "name:salsa verde@" + tacosID,
	} {
		got, err := normalizeIngredientKey(in)
		if err != nil || got != want {
			t.Errorf("normalize(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
	for _, bad := range []string{salsaID + "@", salsaID + "@tacos", "@" + tacosID, salsaID + "@" + tacosID + "@" + chiliID, "name:Salsa@" + tacosID} {
		if _, err := normalizeIngredientKey(bad); err == nil {
			t.Errorf("normalize(%q) accepted", bad)
		}
	}
}

func TestBuildProposalRecipeProduct(t *testing.T) {
	w := providers.NewWalmart(providers.WalmartOptions{})
	tacosKey := RecipeProductKey(salsaID, tacosID)
	mild := Preference{IngredientKey: tacosKey, RecipeName: "Tacos", ProductID: "200000002", DisplayName: "Mild Salsa 12 oz", PackageSize: &PackageSize{Quantity: "12", Unit: "oz"}}

	// Without a product for one recipe: one line, the usual product, both meals.
	p, err := buildProposal(w, Settings{}, salsaList(t), salsaPrefs(), MatchInput{})
	if err != nil {
		t.Fatal(err)
	}
	if len(p.Lines) != 1 || p.Lines[0].IngredientKey != salsaID || p.Lines[0].Packages != 2 || len(p.Lines[0].Shares) != 2 {
		t.Fatalf("lines = %+v", p.Lines)
	}
	if got := p.Lines[0].ProductRecipes; len(got) != 2 || got[0].Name != "Tacos" || got[1].Name != "Chili" {
		t.Errorf("product recipes = %+v, want Tacos then Chili (plan order)", got)
	}
	if p.Lines[0].ForRecipe() != nil || productNote(p.Lines[0].LineSource) != "" {
		t.Errorf("usual line names a recipe: %+v", p.Lines[0].ForRecipe())
	}

	// Tacos's own product splits the line: Chili keeps the usual for its 16 oz
	// (1 × 16 oz), and Tacos buys its own for its 8 oz (1 × 12 oz).
	p, err = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(mild), MatchInput{})
	if err != nil {
		t.Fatal(err)
	}
	if len(p.Lines) != 2 {
		t.Fatalf("lines = %+v", p.Lines)
	}
	usual, tacos := p.Lines[0], p.Lines[1]
	if usual.IngredientKey != salsaID || usual.ProductID != "200000001" || usual.Packages != 1 ||
		usual.Amounts[0] != (Amount{Quantity: "16", Unit: "oz"}) || len(usual.Shares) != 1 || usual.Shares[0].RecipeID != chiliID ||
		len(usual.Recipes) != 1 || usual.Recipes[0].ID != chiliID {
		t.Errorf("usual line = %+v", usual)
	}
	if tacos.IngredientKey != tacosKey || tacos.ProductID != "200000002" || tacos.Packages != 1 || tacos.Name != "Salsa" ||
		tacos.Amounts[0] != (Amount{Quantity: "8", Unit: "oz"}) || len(tacos.Shares) != 1 || tacos.Shares[0].RecipeID != tacosID {
		t.Errorf("tacos line = %+v", tacos)
	}
	if r := tacos.ForRecipe(); r == nil || r.ID != tacosID || r.Name != "Tacos" {
		t.Errorf("tacos for recipe = %+v", r)
	}
	if productNote(tacos.LineSource) != "Just for Tacos" {
		t.Errorf("note = %q", productNote(tacos.LineSource))
	}
	// The usual line says it's the usual product once a meal has its own,
	// so the two Salsa rows tell themselves apart, and not "Every Recipe",
	// which read as covering Tacos too (Hark's build 123 review).
	if !usual.OthersHaveOwn || productNote(usual.LineSource) != "Usual Product" {
		t.Errorf("usual note = %q, want Usual Product", productNote(usual.LineSource))
	}
	// Each line offers only the meals it is bought for: Tacos's own line
	// offers Tacos, and the usual line Chili, never the meal that has a line
	// of its own (Hark's build 123 review).
	if got := usual.ProductRecipes; len(got) != 1 || got[0].ID != chiliID {
		t.Errorf("usual product recipes = %+v, want Chili only", got)
	}
	if got := tacos.ProductRecipes; len(got) != 1 || got[0].ID != tacosID {
		t.Errorf("tacos product recipes = %+v, want Tacos only", got)
	}
	// The cart buys each product in its own amount.
	if len(p.Links) != 1 || p.Links[0].URL != "https://www.walmart.com/sc/cart/addToCart?items=200000001,200000002" {
		t.Errorf("links = %+v", p.Links)
	}

	// A selection and package count for the recipe's line are its own.
	in, err := validateMatchInput(MatchInput{Lines: []LineSelection{{IngredientKey: salsaID}, {IngredientKey: tacosKey, Packages: 3}}})
	if err != nil {
		t.Fatal(err)
	}
	p, _ = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(mild), in)
	if len(p.Lines) != 2 || p.Lines[0].Packages != 1 || p.Lines[1].Packages != 3 ||
		p.Links[0].URL != "https://www.walmart.com/sc/cart/addToCart?items=200000001,200000002_3" {
		t.Errorf("selected = %+v %+v", p.Lines, p.Links)
	}

	// Checking off the ingredient checks off both.
	p, _ = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(mild), MatchInput{CheckedOffKeys: []string{salsaID}})
	if len(p.Lines) != 0 || reasons(p)[tacosKey] != ExcludedCheckedOff || reasons(p)[salsaID] != ExcludedCheckedOff {
		t.Errorf("checked off = %+v %v", p.Lines, reasons(p))
	}

	// Without a usual product, Tacos still buys its own; Chili needs one.
	p, _ = buildProposal(w, Settings{}, salsaList(t), []Preference{mild}, MatchInput{})
	if len(p.Lines) != 1 || p.Lines[0].IngredientKey != tacosKey || reasons(p)[salsaID] != ExcludedNoProduct {
		t.Errorf("no usual = %+v %v", p.Lines, reasons(p))
	}

	// The same product as the usual one changes nothing.
	same := mild
	same.ProductID = "200000001"
	p, _ = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(same), MatchInput{})
	if len(p.Lines) != 1 || p.Lines[0].IngredientKey != salsaID || p.Lines[0].Packages != 2 {
		t.Errorf("same product = %+v", p.Lines)
	}

	// Every meal with its own product: no usual line is left, and the meals'
	// lines are in plan order.
	chiliOwn := Preference{IngredientKey: RecipeProductKey(salsaID, chiliID), ProductID: "200000003", DisplayName: "Verde 16 oz", PackageSize: &PackageSize{Quantity: "16", Unit: "oz"}}
	p, _ = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(mild, chiliOwn), MatchInput{})
	if len(p.Lines) != 2 || p.Lines[0].IngredientKey != tacosKey || p.Lines[1].IngredientKey != RecipeProductKey(salsaID, chiliID) {
		t.Errorf("both own = %+v", p.Lines)
	}
	for _, l := range p.Lines {
		if r := l.ForRecipe(); len(l.ProductRecipes) != 1 || r == nil || l.ProductRecipes[0].ID != r.ID {
			t.Errorf("%s product recipes = %+v, want its own meal only", l.IngredientKey, l.ProductRecipes)
		}
	}

	// The same product as the usual one doesn't split, so the line still
	// offers both meals.
	p, _ = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(same), MatchInput{})
	if got := p.Lines[0].ProductRecipes; len(got) != 2 {
		t.Errorf("unsplit product recipes = %+v, want both meals", got)
	}

	// A recipe that isn't planned this week changes nothing.
	other := Preference{IngredientKey: RecipeProductKey(salsaID, "66e5a1f2c3b4a5d6e7f802ff"), ProductID: "200000009", DisplayName: "Other"}
	p, _ = buildProposal(w, Settings{}, salsaList(t), salsaPrefs(other), MatchInput{})
	if len(p.Lines) != 1 || p.Lines[0].IngredientKey != salsaID {
		t.Errorf("unplanned recipe = %+v", p.Lines)
	}
}

func TestSplitShareCreditsPantryToTheRest(t *testing.T) {
	item := salsaList(t).Categories[0].Items[0]
	// 24 oz needed, 6 oz at home: 18 oz to buy.
	item.Amounts = []grocery.Amount{groceryAmount(t, "18", "oz")}
	have, need := groceryAmount(t, "6", "oz"), groceryAmount(t, "24", "oz")
	item.OnHand, item.Needed = &have, &need
	part, rest, ok := splitShare(item, tacosID)
	if !ok {
		t.Fatal("no split")
	}
	if len(part.Amounts) != 1 || part.Amounts[0].Quantity.String() != "8" || part.OnHand != nil {
		t.Errorf("part = %+v", part)
	}
	if len(rest.Amounts) != 1 || rest.Amounts[0].Quantity.String() != "10" || rest.OnHand != nil || rest.Needed != nil {
		t.Errorf("rest = %+v", rest)
	}
	if len(rest.Sources) != 1 || rest.Sources[0].RecipeID != chiliID {
		t.Errorf("rest sources = %+v", rest.Sources)
	}
	// A batch made for several meals can't be split out.
	item.Shares[1].Combined = true
	if _, _, ok := splitShare(item, tacosID); ok {
		t.Error("a combined share was split")
	}
}

func TestSumAndSubtractAmounts(t *testing.T) {
	sum := grocery.SumAmounts(
		[]grocery.Amount{groceryAmount(t, "8", "oz")},
		[]grocery.Amount{groceryAmount(t, "1", "lb"), groceryAmount(t, "2", "count")},
	)
	if len(sum) != 2 {
		t.Fatalf("sum = %+v", sum)
	}
	rest := grocery.SubtractAmounts(sum, []grocery.Amount{groceryAmount(t, "1", "lb"), groceryAmount(t, "1", "cup")})
	// The count stays, 8 oz is left of the weight, and volume is ignored.
	if len(rest) != 2 {
		t.Fatalf("rest = %+v", rest)
	}
	gone := grocery.SubtractAmounts([]grocery.Amount{groceryAmount(t, "8", "oz")}, []grocery.Amount{groceryAmount(t, "1", "lb")})
	if len(gone) != 0 {
		t.Errorf("negative = %+v", gone)
	}
}
