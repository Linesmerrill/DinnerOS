package ingredients

import "testing"

// Hark's build 123 review: "You have 6.08 oz of the 10 oz needed." What's at
// home reads as a kitchen amount: 6 oz, ⅓ cup, 1 ½ lb.
func TestKitchenAmountText(t *testing.T) {
	for _, tc := range []struct {
		q    Quantity
		unit string
		want string
	}{
		{NewQuantity(152, 25), "oz", "6 oz"}, // 6.08
		{NewQuantity(63, 10), "oz", "6 ½ oz"},
		{NewQuantity(13, 2), "oz", "6 ½ oz"},
		{NewQuantity(1, 3), "oz", "¼ oz"},
		{NewQuantity(3, 4), "oz", "¾ oz"},
		{NewQuantity(1, 20), "oz", "¼ oz"},
		{NewQuantity(1253, 100), "oz", "13 oz"}, // 12.53
		{NewQuantity(97, 10), "floz", "9 ½ fl oz"},
		{NewQuantity(33, 100), "cup", "⅓ cup"},
		{NewQuantity(3, 2), "cup", "1 ½ cups"},
		{NewQuantity(16, 1), "tsp", "⅓ cup"},
		{NewQuantity(51, 100), "tsp", "½ tsp"},
		{NewQuantity(3, 2), "lb", "1 ½ lb"},
		{NewQuantity(33, 100), "lb", "⅓ lb"},
		{NewQuantity(26, 100), "lb", "¼ lb"},
		{NewQuantity(1, 20), "lb", "¼ lb"},
		{NewQuantity(208, 100), "lb", "2 lb"},
		{NewQuantity(4537, 10), "g", "454 g"},
		{NewQuantity(1, 5), "g", "1 g"},
		{NewQuantity(127, 100), "kg", "1.3 kg"},
		{NewQuantity(3, 2), "kg", "1 ½ kg"},
		{NewQuantity(237, 1), "ml", "1 cup"},
		{NewQuantity(15, 1), "ml", "1 Tbsp"},
		{NewQuantity(52, 25), "count", "2"}, // 2.08 onions
		{NewQuantity(1, 3), "count", "⅓"},
		{NewQuantity(1, 2), "clove", "½ clove"},
		{NewQuantity(21, 10), "can", "2 cans"},
		{NewQuantity(5, 1), "oz", "5 oz"},
	} {
		u, err := LookupUnit(tc.unit)
		if err != nil {
			t.Fatal(err)
		}
		if got := KitchenAmountText(tc.q, u); got != tc.want {
			t.Errorf("KitchenAmountText(%s %s) = %q, want %q", tc.q, tc.unit, got, tc.want)
		}
	}
}
