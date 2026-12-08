package recipeproofread

import (
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
)

func sampleRecipe() target {
	return target{
		ID: bson.NewObjectID(), CatalogKey: "hellofresh:abc", Name: "Bacon Buckaroo Burgers",
		Ingredients: []tIngredient{
			{Name: "Bacon", Amounts: []tAmount{
				{Servings: 2, Quantity: "4", Unit: "oz", RawText: "4 ounce Bacon"},
				{Servings: 4, Unit: "oz", RawText: "ounce Bacon"},
			}},
			{Name: "Corn", Amounts: []tAmount{
				{Servings: 2, Quantity: "1", Unit: "count"},
				{Servings: 4, Quantity: "2", Unit: "count"},
			}},
		},
		Steps: []tStep{{Index: 1, Text: "Drain corn."}, {Index: 2, Text: "Pat pork dry. Add pork."}},
	}
}

var (
	opAmount = Op{Op: OpSetAmount, Ingredient: "Bacon", Servings: 4, Unit: "oz", Quantity: "8", RawTextFrom: "ounce Bacon", RawText: "8 ounce Bacon"}
	opUnit   = Op{Op: OpSetUnit, Ingredient: "Corn", From: "count", To: "can"}
	opStep   = Op{Op: OpEditStep, Step: 2, From: "Pat pork dry. Add pork.", To: "Pat chicken dry. Add chicken."}
	opAdd    = Op{Op: OpAddIngredient, Ingredient: "Parsley", Amounts: []AddAmount{{Servings: 2, Quantity: "1/4", Unit: "oz"}, {Servings: 4, Quantity: "1/2", Unit: "oz"}}}
)

var parsleyID = bson.NewObjectID()

func recipeOpts() docOptions {
	return docOptions{quantityValue: true, ingredientID: func(name string) (bson.ObjectID, bool) {
		return parsleyID, strings.EqualFold(name, "Parsley")
	}}
}

func setValue(set bson.D, key string) (any, bool) {
	for _, e := range set {
		if e.Key == key {
			return e.Value, true
		}
	}
	return nil, false
}

func TestSetAmountFillsTheMissingSize(t *testing.T) {
	doc := sampleRecipe()
	cs, skips := changesFor(doc, []Op{opAmount}, recipeOpts())
	if len(cs) != 1 || len(skips) != 0 {
		t.Fatalf("changes %d, skips %v", len(cs), skips)
	}
	c := cs[0]
	if v, _ := setValue(c.Set, "ingredients.0.amounts.1.quantity"); v != "8" {
		t.Errorf("quantity set = %v", c.Set)
	}
	if v, _ := setValue(c.Set, "ingredients.0.amounts.1.quantityValue"); v != 8.0 {
		t.Errorf("quantityValue set = %v", c.Set)
	}
	if v, _ := setValue(c.Set, "ingredients.0.amounts.1.rawText"); v != "8 ounce Bacon" {
		t.Errorf("rawText set = %v", c.Set)
	}
	// The write only lands while the amount still has no quantity.
	if v, ok := setValue(c.Filter, "ingredients.0.amounts.1.quantity"); !ok || v == nil {
		t.Errorf("filter doesn't guard the empty quantity: %v", c.Filter)
	}
	// A Shared Recipes entry has no quantityValue.
	cs, _ = changesFor(doc, []Op{opAmount}, docOptions{})
	if _, ok := setValue(cs[0].Set, "ingredients.0.amounts.1.quantityValue"); ok {
		t.Errorf("entry got a quantityValue: %v", cs[0].Set)
	}
}

func TestSetAmountKeepsRawTextSomeoneChanged(t *testing.T) {
	doc := sampleRecipe()
	doc.Ingredients[0].Amounts[1].RawText = "ounce bacon, thick cut"
	cs, _ := changesFor(doc, []Op{opAmount}, recipeOpts())
	if _, ok := setValue(cs[0].Set, "ingredients.0.amounts.1.rawText"); ok {
		t.Errorf("rawText changed although it isn't the planned one: %v", cs[0].Set)
	}
}

func TestSetUnitChangesEveryCountAmount(t *testing.T) {
	cs, _ := changesFor(sampleRecipe(), []Op{opUnit}, recipeOpts())
	if len(cs) != 2 {
		t.Fatalf("changes = %d, want one per size", len(cs))
	}
	for i, c := range cs {
		if v, _ := setValue(c.Set, "ingredients.1.amounts."+string(rune('0'+i))+".unit"); v != "can" {
			t.Errorf("change %d set = %v", i, c.Set)
		}
	}
}

func TestEditStepReplacesTheExactText(t *testing.T) {
	cs, _ := changesFor(sampleRecipe(), []Op{opStep}, recipeOpts())
	if len(cs) != 1 {
		t.Fatalf("changes = %d", len(cs))
	}
	if v, _ := setValue(cs[0].Set, "steps.1.text"); v != opStep.To {
		t.Errorf("set = %v", cs[0].Set)
	}
	if v, _ := setValue(cs[0].Filter, "steps.1.text"); v != opStep.From {
		t.Errorf("filter = %v", cs[0].Filter)
	}
}

func TestAddIngredientPushesALinkedLine(t *testing.T) {
	cs, _ := changesFor(sampleRecipe(), []Op{opAdd}, recipeOpts())
	if len(cs) != 1 || len(cs[0].Push) != 1 {
		t.Fatalf("changes = %+v", cs)
	}
	line := cs[0].Push[0].Value.(bson.D)
	if v, _ := setValue(line, "ingredientId"); v != parsleyID {
		t.Errorf("line = %v", line)
	}
	// Without a catalog ingredient of that name, nothing is added.
	opt := recipeOpts()
	opt.ingredientID = func(string) (bson.ObjectID, bool) { return bson.ObjectID{}, false }
	if cs, skips := changesFor(sampleRecipe(), []Op{opAdd}, opt); len(cs) != 0 || len(skips) != 1 {
		t.Errorf("no catalog ingredient: changes %v, skips %v", cs, skips)
	}
}

// Every op, applied twice, changes a recipe once: the second run finds it
// already fixed.
func TestEveryOpIsIdempotent(t *testing.T) {
	for _, op := range []Op{opAmount, opUnit, opStep, opAdd} {
		t.Run(op.Op, func(t *testing.T) {
			doc := sampleRecipe()
			first, _ := changesFor(doc, []Op{op}, recipeOpts())
			if len(first) == 0 {
				t.Fatal("first run changed nothing")
			}
			applyAll(&doc, first)
			second, skips := changesFor(doc, []Op{op}, recipeOpts())
			if len(second) != 0 {
				t.Fatalf("second run changes %d", len(second))
			}
			if len(skips) != 1 || skips[0].Outcome != outcomeDone {
				t.Errorf("second run skips = %+v, want already fixed", skips)
			}
		})
	}
}

// A recipe someone changed since the list was made isn't in the op's old
// state, so it is skipped and left as it is.
func TestOpsSkipARecipeNoLongerInItsOldState(t *testing.T) {
	cases := map[string]struct {
		op   Op
		edit func(*target)
	}{
		"setAmount: amount filled in by hand": {opAmount, func(d *target) { d.Ingredients[0].Amounts[1].Quantity = "10" }},
		"setAmount: unit changed":             {opAmount, func(d *target) { d.Ingredients[0].Amounts[1].Unit = "lb" }},
		"setAmount: ingredient gone":          {opAmount, func(d *target) { d.Ingredients[0].Name = "Turkey Bacon" }},
		"setUnit: counted in another unit":    {opUnit, func(d *target) { d.Ingredients[1].Amounts[0].Unit, d.Ingredients[1].Amounts[1].Unit = "oz", "oz" }},
		"editStep: step rewritten":            {opStep, func(d *target) { d.Steps[1].Text = "Pat the pork chops dry." }},
		"editStep: step moved":                {opStep, func(d *target) { d.Steps[1].Index = 3 }},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			doc := sampleRecipe()
			tc.edit(&doc)
			before := doc
			cs, skips := changesFor(doc, []Op{tc.op}, recipeOpts())
			if len(cs) != 0 {
				t.Fatalf("changed a recipe not in the old state: %+v", cs)
			}
			if len(skips) != 1 || skips[0].Outcome != outcomeChanged {
				t.Errorf("skips = %+v", skips)
			}
			if doc.Name != before.Name {
				t.Error("doc modified")
			}
		})
	}
}

func TestPlanIsValidAndCoversEveryOpKindItUses(t *testing.T) {
	p, hash, err := loadPlan(planJSON)
	if err != nil {
		t.Fatal(err)
	}
	if hash == "" || len(p.Recipes) == 0 {
		t.Fatal("empty plan")
	}
	for _, r := range p.Recipes {
		for _, op := range r.Ops {
			if len(op.Items) == 0 || op.Pattern == "" {
				t.Errorf("%s: op without its fix list items: %+v", r.CatalogKey, op)
			}
		}
	}
	for _, n := range append(append([]PlanNote{}, p.LeftAlone...), p.NeedsPerson...) {
		if n.Why == "" || len(n.Items) == 0 {
			t.Errorf("note without a reason: %+v", n)
		}
	}
}

func TestPlanValidationRejectsBadOps(t *testing.T) {
	bad := []Op{
		{Op: OpSetAmount, Ingredient: "Bacon", Servings: 4, Unit: "ounces", Quantity: "8"},
		{Op: OpSetAmount, Ingredient: "Bacon", Servings: 4, Unit: "oz", Quantity: "lots"},
		{Op: OpSetUnit, Ingredient: "Corn", From: "count", To: "packet"},
		{Op: OpEditStep, Step: 1, From: "same", To: "same"},
		{Op: OpAddIngredient, Ingredient: "Parsley"},
		{Op: "rename"},
	}
	for _, op := range bad {
		p := Plan{Name: "x", Recipes: []PlanRecipe{{CatalogKey: "k", Ops: []Op{op}}}}
		if err := p.validate(); err == nil {
			t.Errorf("accepted %+v", op)
		}
	}
}

func TestWordDiffShowsTheChangedWords(t *testing.T) {
	got := wordDiff("<p>Pat <strong>pork*</strong> dry with paper towels.</p>", "<p>Pat <strong>chicken*</strong> dry with paper towels.</p>")
	if len(got) != 1 || got[0][0] != "…Pat pork* dry with paper…" || got[0][1] != "…Pat chicken* dry with paper…" {
		t.Errorf("wordDiff = %q", got)
	}
}
