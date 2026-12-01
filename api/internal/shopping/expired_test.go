package shopping

import (
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
)

// A line bought because the pantry's sour cream expired says so, on a line
// with a product (in its coverage text) and on one still waiting for a
// product (after its amount): the 1.0 app shows both fields as they are, so
// the note reaches it with an API deploy alone (Merrill's 1.0 report).
func TestExpiredLineSaysWhy(t *testing.T) {
	cup, _ := ingredients.LookupUnit("cup")
	item := grocery.Item{
		IngredientKey: "sour-cream", Name: "Sour Cream", Status: grocery.StatusToBuy,
		Amounts: []grocery.Amount{{Quantity: ingredients.NewQuantity(1, 1), Unit: cup}},
		Expired: &grocery.Expired{Name: "Sour Cream"},
	}
	src := lineSource("dairy-eggs", item)
	if src.ExpiredNote != "Your sour cream expired." {
		t.Fatalf("ExpiredNote = %q", src.ExpiredNote)
	}
	if src := lineSource("dairy-eggs", grocery.Item{Name: "Milk"}); src.ExpiredNote != "" {
		t.Errorf("a line nothing expired for has a note: %q", src.ExpiredNote)
	}
	if got := newSourceDoc(src).source().ExpiredNote; got != src.ExpiredNote {
		t.Errorf("stored note = %q, want %q", got, src.ExpiredNote)
	}

	walmart := providers.NewWalmart(providers.WalmartOptions{})
	v := &responseView{h: &Handler{}, resolved: map[providers.Key]providers.GroceryProvider{walmart.Key(): walmart}}
	line := HandoffLine{
		ID: "l1", LineSource: src, ProductID: "123", ProductName: "Daisy Sour Cream",
		PackageSize: &PackageSize{Quantity: "16", Unit: "oz"}, ComputedPackages: 1, Packages: 1,
	}
	resp := v.proposalResponse(Proposal{
		Provider: walmart.Key(), Lines: []HandoffLine{line},
		Excluded: []Excluded{{LineSource: src, Reason: ExcludedNoProduct}},
	}, false)
	if got := resp.Lines[0].CoverageText; got != "1 × 16 oz covers 1 cup. Your sour cream expired." {
		t.Errorf("line coverage = %q", got)
	}
	if got := resp.Excluded[0].QuantityText; got != "1 cup. Your sour cream expired." {
		t.Errorf("waiting line amount = %q", got)
	}
	if got := joinNote("", "Your sour cream expired."); got != "Your sour cream expired." {
		t.Errorf("joinNote with no amount = %q", got)
	}
}
