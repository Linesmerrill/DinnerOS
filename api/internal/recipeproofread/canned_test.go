package recipeproofread

import (
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
)

func cannedRecipe() target {
	return target{
		ID: bson.NewObjectID(), CatalogKey: "hellofresh:beans", Name: "Black Bean Tacos",
		Ingredients: []tIngredient{
			{Name: "Black Beans", Amounts: []tAmount{
				{Servings: 2, Quantity: "1", Unit: "count", RawText: "1 unit Black Beans"},
				{Servings: 3, Quantity: "3/2", Unit: "count", RawText: "1 ½ unit Black Beans"},
				{Servings: 4, Quantity: "2", Unit: "count", RawText: "2 unit Black Beans"},
				{Servings: 6, Unit: "count", RawText: "unit Black Beans"},
			}},
		},
		Steps: []tStep{{Index: 1, Text: "Drain 1 can black beans."}},
	}
}

var opCanned = Op{Op: OpCountToWeight, Pattern: PatternCannedCount, Ingredient: "Black Beans", From: "count", Unit: "oz", Quantity: "67/5"}

func TestCountToWeightScalesEachSize(t *testing.T) {
	doc := cannedRecipe()
	cs, skips := changesFor(doc, []Op{opCanned}, recipeOpts())
	if len(cs) != 3 || len(skips) != 0 {
		t.Fatalf("changes %d (want 2, 3 and 4 servings; 6 has no count), skips %v", len(cs), skips)
	}
	want := map[int][3]string{2: {"67/5", "13.4 ounce Black Beans", "13.4 oz"}, 3: {"201/10", "20.1 ounce Black Beans", "20.1 oz"}, 4: {"134/5", "26.8 ounce Black Beans", "26.8 oz"}}
	for k, c := range cs {
		w := want[c.Servings]
		base := "ingredients.0.amounts." + string(rune('0'+k)) + "."
		if v, _ := setValue(c.Set, base+"quantity"); v != w[0] {
			t.Errorf("at %d quantity = %v", c.Servings, v)
		}
		if v, _ := setValue(c.Set, base+"unit"); v != "oz" {
			t.Errorf("at %d unit = %v", c.Servings, v)
		}
		if v, _ := setValue(c.Set, base+"rawText"); v != w[1] {
			t.Errorf("at %d rawText = %v", c.Servings, v)
		}
		if _, ok := setValue(c.Set, base+"quantityValue"); !ok {
			t.Errorf("at %d recipes keep a quantityValue", c.Servings)
		}
		if c.After != w[2] {
			t.Errorf("at %d after = %q", c.Servings, c.After)
		}
		// Each write checks the old value.
		if v, _ := setValue(c.Filter, base+"unit"); v != "count" {
			t.Errorf("filter = %v", c.Filter)
		}
		if v, _ := setValue(c.Filter, base+"quantity"); v != doc.Ingredients[0].Amounts[k].Quantity {
			t.Errorf("filter = %v", c.Filter)
		}
	}
	// A Shared Recipes entry keeps no quantityValue.
	cs, _ = changesFor(doc, []Op{opCanned}, docOptions{})
	if _, ok := setValue(cs[0].Set, "ingredients.0.amounts.0.quantityValue"); ok {
		t.Error("entries keep no quantityValue")
	}
	// Once in ounces it's done, so a rerun changes nothing.
	applyAll(&doc, cs)
	cs, skips = changesFor(doc, []Op{opCanned}, recipeOpts())
	if len(cs) != 0 || len(skips) != 1 || skips[0].Outcome != outcomeDone {
		t.Errorf("rerun: %d changes, skips %v", len(cs), skips)
	}
}

func TestCountToWeightValidates(t *testing.T) {
	if err := opCanned.validate(); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []Op{
		{Op: OpCountToWeight, Ingredient: "Black Beans", From: "count", Unit: "count", Quantity: "67/5"},
		{Op: OpCountToWeight, Ingredient: "Black Beans", From: "count", Unit: "oz"},
		{Op: OpCountToWeight, From: "count", Unit: "oz", Quantity: "67/5"},
	} {
		if bad.validate() == nil {
			t.Errorf("%+v should not validate", bad)
		}
	}
}

func TestCannedStepOpsSayTheOunces(t *testing.T) {
	steps := []tStep{
		{Index: 1, Text: "Drain 1 can black beans and 2 cans of Corn."},
		{Index: 2, Text: "Mash half the beans (all for 4 servings)."},
		{Index: 3, Text: "Stir in 1 ½ units crushed tomatoes."},
	}
	ops := cannedStepOps(steps, []string{"Black Beans", "Corn", "Crushed Tomatoes"})
	if len(ops) != 2 {
		t.Fatalf("ops = %+v", ops)
	}
	if ops[0].Step != 1 || ops[0].To != "Drain 13.4 oz black beans and 26.8 oz Corn." {
		t.Errorf("step 1 = %+v", ops[0])
	}
	if ops[1].Step != 3 || ops[1].To != "Stir in 20.64 oz crushed tomatoes." {
		t.Errorf("step 3 = %+v", ops[1])
	}
	for _, op := range ops {
		if err := op.validate(); err != nil {
			t.Error(err)
		}
	}
}

func TestCornAsEarsIsLeftAlone(t *testing.T) {
	if !meansEars([]tStep{{Text: "Shuck corn and cut kernels off the cob."}}) {
		t.Error("ears of corn")
	}
	if meansEars([]tStep{{Text: "Drain corn."}, {Text: "Heat a large pan."}}) {
		t.Error("drained corn is a can")
	}
}

func TestCountCanned(t *testing.T) {
	doc := cannedRecipe()
	cs, _ := changesFor(doc, []Op{opCanned}, recipeOpts())
	docs := []Doc{
		{Kind: KindStarter, Recipe: &PlanRecipe{}, Target: doc, Changes: cs},
		{Kind: KindCopy, Recipe: &PlanRecipe{}, Target: doc, Changes: cs[:1]},
	}
	c := CountCanned(docs)
	if c.LineTotal(KindStarter) != 3 || c.Lines[KindStarter]["Black Beans"][3] != 1 || c.Docs[KindCopy] != 1 || c.LineTotal(KindCopy) != 1 {
		t.Errorf("counts = %+v", c)
	}
	var b strings.Builder
	plan := Plan{Name: CannedPlanName}
	WriteCannedReport(&b, &plan, []CannedNote{{Item: "Kidney Beans", Title: "Chili", CatalogKey: "k", Why: "no size", Lines: 4}}, docs, "db", "dry run", "now")
	for _, want := range []string{"| Black Beans | 1 | 1 | 1 | 3 |", "Black Beans at 4: 2 with no unit → 26.8 oz (shown as 27 oz) [starter]", "## Needs a person (1)", "| crushed tomatoes | 13.76 oz (`344/25`) | 14 oz |"} {
		if !strings.Contains(b.String(), want) {
			t.Errorf("report lacks %q:\n%s", want, b.String())
		}
	}
}
