package grocery

// SumAmounts adds amount lists the way an item's lines add up: one amount
// per group of convertible units, each in a display unit chosen from the
// units that contributed. A shop line made from some of an item's shares
// (a product chosen for one recipe) gets its amount this way.
func SumAmounts(lists ...[]Amount) []Amount {
	groups := unitGroups{}
	for _, list := range lists {
		for _, a := range list {
			groups.add(a.Quantity, a.Unit)
		}
	}
	return groups.amounts()
}

// SubtractAmounts takes take out of from, group by group of convertible
// units. A group of take that from doesn't have is ignored, and a group
// that ends at zero or less is dropped, so nothing is ever negative.
func SubtractAmounts(from, take []Amount) []Amount {
	groups := unitGroups{}
	for _, a := range from {
		groups.add(a.Quantity, a.Unit)
	}
	for _, a := range take {
		if g, ok := groups[unitGroupKey(a.Unit)]; ok {
			g.baseTotal.Sub(g.baseTotal, inBase(a.Quantity, a.Unit))
		}
	}
	for k, g := range groups {
		if g.baseTotal.Sign() <= 0 {
			delete(groups, k)
		}
	}
	return groups.amounts()
}
