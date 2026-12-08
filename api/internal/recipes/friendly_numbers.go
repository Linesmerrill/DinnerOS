package recipes

import (
	"math/big"
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// Meal-kit cards convert metric packs to ounces ("13.76 oz crushed
// tomatoes", "10.8 g seasoning", "0.14 thumb ginger"). Nobody measures to a
// hundredth, so an amount with no kitchen fraction reads as a friendly
// number: ounces to the nearest quarter (half above 10 oz), grams and
// milliliters whole, anything counted to the nearest quarter (Hark's
// proofread, Dec 7 2026).

// kitchenFraction reports whether q is a whole number of eighths or thirds,
// which Quantity.Format writes with a fraction glyph.
func kitchenFraction(q ingredients.Quantity) bool {
	r := q.Rat()
	return new(big.Rat).Mul(r, big.NewRat(8, 1)).IsInt() || new(big.Rat).Mul(r, big.NewRat(3, 1)).IsInt()
}

// friendlyRound rounds m to the step its unit is measured in, when it has no
// kitchen fraction. Kitchen amounts and anything exact are untouched.
func friendlyRound(m Measure) Measure {
	if m.Exact || m.Or != "" || m.Quantity.IsZero() || kitchenFraction(m.Quantity) {
		return m
	}
	var per int64
	switch m.Unit {
	case "oz", "floz":
		per = 4
		if m.Quantity.Cmp(ingredients.NewQuantity(10, 1)) >= 0 {
			per = 2
		}
	case "g", "ml":
		if m.Quantity.Cmp(ingredients.NewQuantity(1, 1)) < 0 {
			return m
		}
		per = 1
	case "lb", "kg", "l":
		per = 4
	default:
		u, err := ingredients.LookupUnit(m.Unit)
		if err != nil || !u.Discrete() {
			return m
		}
		per = 4
	}
	f := m.Quantity.Float64() * float64(per)
	n := int64(f + 0.5)
	if n < 1 {
		n = 1
	}
	m.Quantity = ingredients.NewQuantity(n, per)
	return m
}

// smallPiece is the text for less than half a thumb of ginger or
// turmeric: "1 small piece", never "¼ thumb".
func smallPiece(m Measure) (string, bool) {
	if m.Unit != "thumb" || m.Quantity.Cmp(ingredients.NewQuantity(1, 2)) >= 0 {
		return "", false
	}
	return "1 small piece", true
}

// stepWords are words a number after them names, not an amount: "for step
// 3", "Step 5".
var stepWords = map[string]bool{"step": true, "steps": true}

// namesStep reports whether the number ending text[:numStart] belongs to a
// step reference ("set aside ¼ tsp for step 3").
func namesStep(text []rune, numStart int) bool {
	word, _ := lastWord(text, numStart-trailingSpaces(text, numStart))
	return stepWords[strings.ToLower(word)]
}

// wordAmounts end the text before a mention that already says how much in
// words: "Thinly slice one lemon", "one packet sour cream", "Spoon enough
// salsa over". The step keeps its words and no amount goes in front.
var wordAmounts = []string{
	"one", "two", "three", "four", "both", "enough",
	"packet", "packets", "one packet", "two packets",
}

func saysHowMuch(before string) bool {
	for _, w := range wordAmounts {
		if endsWithWord(before, w) {
			return true
		}
	}
	return false
}

// sizeWords sit after a number that is a size, not an amount: "discard
// bottom 1 inch from asparagus".
var sizeWords = map[string]bool{
	"inch": true, "inches": true, "cm": true,
}
