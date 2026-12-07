package substitutes

import "testing"

// The older strategy tests use Southwest Spice Blend and Szechuan Paste to show
// how a strategy picks an option. Buy first would keep both by name, so for
// those tests they count as made; the buy-first tests below put them back.
func init() {
	makeOnly["southwest spice blend"] = "test fixture: strategy mechanics"
	makeOnly["szechuan paste"] = "test fixture: strategy mechanics"
}

// buyFirst removes names from the made list for one test.
func buyFirst(t *testing.T, names ...string) {
	t.Helper()
	for _, n := range names {
		reason, ok := makeOnly[n]
		delete(makeOnly, n)
		if ok {
			t.Cleanup(func() { makeOnly[n] = reason })
		}
	}
}

func TestBuyFirstSauces(t *testing.T) {
	buyFirst(t, "szechuan paste")
	szechuan := Specialty{ID: "szechuan-paste", Name: "Szechuan Paste", Category: "condiments", DefaultOptionID: "szechuan-paste.store",
		Options: []Option{
			{ID: "szechuan-paste.store", Type: TypeStoreAlternative},
			{ID: "szechuan-paste.batch", Type: TypeHouseMadeBatch},
		}}
	ponzu := Specialty{ID: "ponzu-sauce", Name: "Ponzu Sauce", Category: "condiments", StoreBought: true, DefaultOptionID: "ponzu-sauce.store",
		Options: []Option{
			{ID: "ponzu-sauce.store", Type: TypeStoreAlternative},
			{ID: "ponzu-sauce.bottled", Type: TypeStoreAlternative},
		}}
	for _, sp := range []Specialty{szechuan, ponzu} {
		// Bought by its own name, never mixed from parts, with or without a
		// strategy and whichever the household set.
		for _, strategy := range []Strategy{DefaultStrategy, StrategySimilar, StrategyClosest} {
			if r := resolve(sp, nil, nil, strategy); !r.AsIs || r.Option != nil {
				t.Errorf("%s under %s = %+v, want bought as is", sp.Name, strategy, r)
			}
		}
	}
	// Make it yourself, for this one sauce only, wins.
	r := resolve(szechuan, &Choice{SpecialtyID: szechuan.ID, OptionID: "szechuan-paste.batch"}, nil, StrategySimilar)
	if r.AsIs || r.Option == nil || r.Option.ID != "szechuan-paste.batch" {
		t.Errorf("Szechuan made at home = %+v, want the house batch", r)
	}
	if r := resolve(ponzu, nil, nil, StrategySimilar); !r.AsIs {
		t.Errorf("ponzu = %+v, want bought", r)
	}
}

func TestOnlyTrulyHomemadeItemsAreMade(t *testing.T) {
	for _, name := range []string{"Cream Sauce Base", "Cheese Roux Concentrate", "Tex-Mex Paste", "Smoky Red Pepper Crema", "Fry Seasoning", "Tunisian Spice Blend"} {
		if MakeOnlyReason(name) == "" {
			t.Errorf("%s should stay homemade", name)
		}
	}
	// Names nobody listed are bought, so a new sauce never falls back to homemade.
	for _, name := range []string{"Szechuan Sauce", "Spicy Szechuan Stir-Fry Sauce", "Teriyaki Glaze", "Bulgogi Sauce", "Red Curry Paste", "Basil Pesto", "Chicken Stock Concentrate", "Fajita Spice Blend"} {
		sp := Specialty{Name: name}
		if !sp.BuyFirst() {
			t.Errorf("%s should be bought", name)
		}
	}
}
