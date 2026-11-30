package ingredients

import "math/big"

// KitchenAmountText writes an amount the way a person says what's in the
// kitchen, rounded to what they would measure (Hark's build 123 review: "You
// have 6.08 oz of the 10 oz needed" reads "6 oz"). It is for what people read
// about what's at home, never for what a grocery list buys:
//
//   - spoons and cups: as KitchenSpoons ("⅓ cup", "1 ½ Tbsp");
//   - ml and l: as KitchenVolume, then as spoons and cups;
//   - oz and fl oz: the nearest half, or quarter under 1 oz ("6 oz", "6 ½ oz",
//     "¾ oz"); whole ounces from 10 oz;
//   - lb, and counts (onions, cans, cloves): the nearest quarter or third,
//     at least a quarter ("1 ½ lb", "⅓ lb", "2 cans");
//   - g: whole grams, at least 1; kg: the nearest tenth, at least a tenth.
//
// Any other unit is written as it is.
func KitchenAmountText(q Quantity, u Unit) string {
	if spoons, ok := KitchenSpoons(q, u.Code); ok {
		return spoons
	}
	if v, code, ok := KitchenVolume(q, u.Code); ok {
		if spoons, ok := KitchenSpoons(v, code); ok {
			return spoons
		}
	}
	r := q.Rat()
	if r.Sign() > 0 {
		switch {
		case u.Code == "oz" || u.Code == "floz":
			switch {
			case r.Cmp(big.NewRat(1, 1)) < 0:
				r = nearestRat(r, 4, 1)
			case r.Cmp(big.NewRat(10, 1)) >= 0:
				r = nearestRat(r, 1, 1)
			default:
				r = nearestRat(r, 2, 2)
			}
		case u.Code == "lb" || u.Discrete():
			r = nearestCups(r)
		case u.Code == "g":
			r = nearestRat(r, 1, 1)
		case u.Code == "kg":
			r = nearestRat(r, 10, 1)
		}
	}
	rounded := NewQuantity(1, 1).MulRat(r)
	text := rounded.Format()
	if label := u.Label(rounded); label != "" {
		text += " " + label
	}
	return text
}
