package recipes

import (
	"math/big"
	"regexp"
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

// tablespoonThirds writes a whole number of teaspoons from 1 Tbsp to ¼ cup
// that isn't a whole or half tablespoon in exact thirds: 5 tsp is "1 ⅔
// Tbsp" and 10 tsp "3 ⅓ Tbsp", so doubling a recipe doubles what it reads.
// Rounded to the nearest half they read "1 ½" and "3 ½" (Hark's proofread,
// Dec 7 2026).
func tablespoonThirds(m Measure) (string, bool) {
	tsp := m.Quantity.Rat()
	if m.Unit == "tbsp" {
		tsp.Mul(tsp, big.NewRat(3, 1))
	} else if m.Unit != "tsp" {
		return "", false
	}
	if !tsp.IsInt() || tsp.Cmp(big.NewRat(3, 1)) <= 0 || tsp.Cmp(big.NewRat(12, 1)) >= 0 {
		return "", false
	}
	tbsp := new(big.Rat).Quo(tsp, big.NewRat(3, 1))
	if new(big.Rat).Mul(tbsp, big.NewRat(2, 1)).IsInt() {
		return "", false
	}
	return Measure{Quantity: ingredients.NewQuantity(1, 1).MulRat(tbsp), Unit: "tbsp", Exact: true}.Text(), true
}

// mlToSpoons writes a small milliliter amount in teaspoons a cook can
// measure: to the nearest quarter under 3 tsp, whole teaspoons above, so 6 ml
// is "1 ¼ tsp" and 12 ml "2 ½ tsp", never "2 ⅜ tsp".
func mlToSpoons(m Measure) Measure {
	if m.Unit != "ml" || m.Exact || m.Or != "" || m.Quantity.IsZero() || m.Quantity.Cmp(ingredients.NewQuantity(90, 1)) > 0 {
		return m
	}
	tsp := m.Quantity.Float64() / 5
	if tsp < 3 {
		n := int64(tsp*4 + 0.5)
		if n < 1 {
			return Measure{Quantity: ingredients.NewQuantity(1, 8), Unit: "tsp"}
		}
		return Measure{Quantity: ingredients.NewQuantity(n, 4), Unit: "tsp"}
	}
	return Measure{Quantity: ingredients.NewQuantity(int64(tsp+0.5), 1), Unit: "tsp"}
}

// An amount is for one piece when "each" follows the name ("1 TBSP glaze
// each", "2 slices gouda on each patty", "⅓ cup rice ... of each tortilla")
// or the name is what each piece is topped with ("top each patty with
// gouda", "To the bottom third of each tortilla, add ⅓ cup rice"). Not "each side", "each other" or "the rest of each".
var (
	eachAfterRe  = regexp.MustCompile(`(?i)^(?:\s+\p{L}+)?\s*(?:each\b|(?:on|onto|to|over|into|in|inside|for|per|across)\b[^,]*?\beach)(?:\s+(\p{L}+))?`)
	eachBeforeRe = regexp.MustCompile(`(?i)\beach\s+(\p{L}+)(?:\s+\p{L}+)?(?:\s+with|,\s*\p{L}+)\s+(?:[\d½¼¾⅓⅔⅛⁄/.]+(?:\s+[\d½¼¾⅓⅔⅛⁄/.]+)?\s+(?:\p{L}+\s+)?)?$`)
	notEachRe    = regexp.MustCompile(`(?i)^\s*(?:side|other|slightly|time|batch|fold|turn)\b`)
)

// onePerServing are pieces a meal kit makes one of per serving: a share of
// the total for each of them is the total over the servings.
var onePerServing = map[string]bool{
	"patty": true, "burger": true, "bun": true, "breast": true, "chop": true, "fillet": true,
	"filet": true, "steak": true, "cutlet": true, "plate": true, "bowl": true, "serving": true, "portion": true,
}

// perPiece reports whether the name at runes[start:end] has an amount per
// piece, and the piece "each" names ("patty").
func perPiece(runes []rune, start, end int) (bool, string) {
	from, to := start, end
	for from > 0 && !clauseEnd(runes[from-1]) {
		from--
	}
	for to < len(runes) && !clauseEnd(runes[to]) {
		to++
	}
	if m := eachAfterRe.FindStringSubmatch(string(runes[end:to])); m != nil && !notEachRe.MatchString(m[1]) {
		return true, strings.ToLower(m[1])
	}
	if m := eachBeforeRe.FindStringSubmatch(string(runes[from:start])); m != nil && !notEachRe.MatchString(m[1]) {
		return true, strings.ToLower(m[1])
	}
	return false, ""
}

func clauseEnd(r rune) bool { return r == '.' || r == ';' || r == '\n' || r == '(' || r == ')' }

// pieceShare is the total for one piece when the pieces are one per serving
// and it divides into whole counts ("2 slices gouda" over 2 patties is 1
// slice), else nil: the step keeps its words and the list has the total.
func pieceShare(total *Measure, item string, servings int) *Measure {
	item = strings.TrimSuffix(strings.TrimSuffix(item, "es"), "s")
	if total == nil || servings <= 0 || !(onePerServing[item] || onePerServing[item+"e"]) {
		return nil
	}
	u, err := ingredients.LookupUnit(total.Unit)
	if err != nil || !u.Discrete() {
		return nil
	}
	share := total.Quantity.MulRat(big.NewRat(1, int64(servings)))
	if !share.Rat().IsInt() || share.IsZero() {
		return nil
	}
	return &Measure{Quantity: share, Unit: total.Unit}
}
