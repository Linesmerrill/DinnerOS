package recipes

import (
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

func TestCanOuncesComeFromTheStarters(t *testing.T) {
	for name, want := range map[string]string{
		"Black Beans": "67/5", "black beans": "67/5", "Cannellini Beans": "67/5", "Chickpeas": "67/5",
		"Corn": "67/5", "Crushed Tomatoes": "344/25",
	} {
		q, ok := CanOunces(name)
		if !ok || q.String() != want {
			t.Errorf("CanOunces(%q) = %s, %v; want %s", name, q, ok, want)
		}
	}
	for _, name := range []string{"Kidney Beans", "Lentils", "Red Onion"} {
		if _, ok := CanOunces(name); ok {
			t.Errorf("%s has no oz size in the starters", name)
		}
	}
	if !CannedWithoutSize("Kidney Beans") || !CannedWithoutSize("lentils") || CannedWithoutSize("Black Beans") {
		t.Error("kidney beans and lentils have no size; black beans do")
	}
}

func TestCannedOrPackaged(t *testing.T) {
	for name, want := range map[string]bool{
		"Black Beans": true, "Corn": true, "Kidney Beans": true, "Lentils": true, "Pinto Beans": true, "Diced Tomatoes": true,
		"Green Beans": false, "Red Onion": false, "Lime": false, "Honey Butter Corn Bread": false,
	} {
		if got := CannedOrPackaged(name); got != want {
			t.Errorf("CannedOrPackaged(%q) = %v, want %v", name, got, want)
		}
	}
}

func TestBareCannedCount(t *testing.T) {
	line := RecipeIngredient{Name: "Black Beans", Amounts: []Amount{
		{Servings: 2, Quantity: "1", Unit: "count"},
		{Servings: 4, Quantity: "134/5", Unit: "oz"},
		{Servings: 6, Unit: "count"},
	}}
	if a, ok := BareCannedCount(line, 2); !ok || a.Quantity != "1" {
		t.Errorf("1 Black Beans at 2 should be a finding: %+v %v", a, ok)
	}
	if _, ok := BareCannedCount(line, 4); ok {
		t.Error("ounces aren't a bare count")
	}
	if _, ok := BareCannedCount(line, 6); ok {
		t.Error("no quantity isn't a bare count")
	}
	onion := RecipeIngredient{Name: "Red Onion", Amounts: []Amount{{Servings: 2, Quantity: "1", Unit: "count"}}}
	if _, ok := BareCannedCount(onion, 2); ok {
		t.Error("an onion is counted by the piece")
	}
	if BareCannedSeverity != "medium" {
		t.Errorf("severity = %s", BareCannedSeverity)
	}
}

func TestProofFlagsABareCannedCount(t *testing.T) {
	r := Recipe{Name: "Black Bean Tacos", Servings: []int{2, 4}, Ingredients: []RecipeIngredient{
		{Name: "Black Beans", Amounts: []Amount{{Servings: 2, Quantity: "1", Unit: "count"}, {Servings: 4, Quantity: "2", Unit: "count"}}},
		{Name: "Chickpeas", Amounts: []Amount{{Servings: 2, Quantity: "67/5", Unit: "oz"}, {Servings: 4, Quantity: "134/5", Unit: "oz"}}},
	}}
	flags := strings.Join(ProofAt(r, 2).Flags, "\n")
	if !strings.Contains(flags, "ingredient 1: canned item counted with no unit (medium): 1 Black Beans") {
		t.Errorf("flags = %s", flags)
	}
	if strings.Contains(flags, "ingredient 2: canned") {
		t.Errorf("chickpeas in ounces were flagged: %s", flags)
	}
}

func TestShownAmountOfACan(t *testing.T) {
	for q, want := range map[string]string{"67/5": "13 ½ oz", "134/5": "27 oz", "201/5": "40 oz", "344/25": "14 oz", "172/25": "7 oz"} {
		v, _ := ingredients.ParseQuantity(q)
		if got := ShownAmount(v, "oz"); got != want {
			t.Errorf("ShownAmount(%s) = %q, want %q", q, got, want)
		}
	}
}
