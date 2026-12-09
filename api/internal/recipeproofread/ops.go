package recipeproofread

import (
	"fmt"
	"strconv"
	"strings"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// target is the part of a recipe or Shared Recipes entry the ops read. Both
// collections store ingredients and steps the same way.
type target struct {
	ID          bson.ObjectID `bson:"_id"`
	HouseholdID bson.ObjectID `bson:"householdId,omitempty"`
	CatalogKey  string        `bson:"catalogKey"`
	Name        string        `bson:"name"`
	Ingredients []tIngredient `bson:"ingredients"`
	Steps       []tStep       `bson:"steps"`
}

type tIngredient struct {
	Name    string    `bson:"name"`
	Amounts []tAmount `bson:"amounts"`
}

type tAmount struct {
	Servings int    `bson:"servings"`
	Quantity string `bson:"quantity"`
	Unit     string `bson:"unit"`
	RawText  string `bson:"rawText"`
}

type tStep struct {
	Index int    `bson:"index"`
	Text  string `bson:"text"`
}

// change is one op's write to one document: the fields it expects (Filter,
// besides _id), the fields it sets, or the line it pushes. Before and After
// say it for the report.
type change struct {
	Op Op
	// Servings is the serving size an amount change is for, 0 for others.
	Servings int
	Filter   bson.D
	Set      bson.D
	Push     bson.D
	Before   string
	After    string
	apply    func(*target)
}

// Outcomes of an op on a document that it doesn't change.
const (
	outcomeDone    = "already fixed"
	outcomeChanged = "no longer in its old state"
)

// skip is an op that doesn't change a document, and why.
type skip struct {
	Op      Op
	Outcome string
}

// docOptions says how a collection stores amounts: recipes keep a
// quantityValue beside each quantity; Shared Recipes entries don't.
type docOptions struct {
	quantityValue bool
	// ingredientID resolves an added line's catalog ingredient.
	ingredientID func(name string) (bson.ObjectID, bool)
}

func findIngredient(t *target, name string) int {
	for i, ing := range t.Ingredients {
		if strings.EqualFold(strings.TrimSpace(ing.Name), strings.TrimSpace(name)) {
			return i
		}
	}
	return -1
}

// changesFor works out what ops change on t. It never writes: each change
// carries the filter that keeps its write to the state it was planned on.
func changesFor(t target, ops []Op, opt docOptions) ([]change, []skip) {
	var out []change
	var skips []skip
	for _, op := range ops {
		cs, outcome := opChanges(&t, op, opt)
		if len(cs) == 0 {
			skips = append(skips, skip{Op: op, Outcome: outcome})
			continue
		}
		out = append(out, cs...)
	}
	return out, skips
}

func opChanges(t *target, op Op, opt docOptions) ([]change, string) {
	switch op.Op {
	case OpSetAmount:
		i := findIngredient(t, op.Ingredient)
		if i < 0 {
			return nil, outcomeChanged
		}
		ing := t.Ingredients[i]
		for j, a := range ing.Amounts {
			if a.Servings != op.Servings {
				continue
			}
			if a.Unit == op.Unit && a.Quantity == op.Quantity {
				return nil, outcomeDone
			}
			if a.Unit != op.Unit || a.Quantity != "" {
				return nil, outcomeChanged
			}
			base := fmt.Sprintf("ingredients.%d.amounts.%d.", i, j)
			c := change{
				Op: op,
				Filter: bson.D{
					{Key: fmt.Sprintf("ingredients.%d.name", i), Value: ing.Name},
					{Key: base + "servings", Value: a.Servings},
					{Key: base + "unit", Value: a.Unit},
					{Key: base + "quantity", Value: bson.D{{Key: "$in", Value: bson.A{nil, ""}}}},
				},
				Set:    bson.D{{Key: base + "quantity", Value: op.Quantity}},
				Before: fmt.Sprintf("%s at %d: %s with no amount", ing.Name, a.Servings, a.Unit),
				After:  fmt.Sprintf("%s %s", op.Quantity, op.Unit),
			}
			if opt.quantityValue {
				q, _ := ingredients.ParseQuantity(op.Quantity)
				c.Set = append(c.Set, bson.E{Key: base + "quantityValue", Value: q.Float64()})
			}
			raw := op.RawText != "" && a.RawText == op.RawTextFrom
			if raw {
				c.Set = append(c.Set, bson.E{Key: base + "rawText", Value: op.RawText})
			}
			c.apply = func(t *target) {
				t.Ingredients[i].Amounts[j].Quantity = op.Quantity
				if raw {
					t.Ingredients[i].Amounts[j].RawText = op.RawText
				}
			}
			return []change{c}, ""
		}
		return nil, outcomeChanged
	case OpSetUnit:
		i := findIngredient(t, op.Ingredient)
		if i < 0 {
			return nil, outcomeChanged
		}
		ing := t.Ingredients[i]
		var out []change
		done := false
		for j, a := range ing.Amounts {
			if a.Unit == op.To {
				done = true
			}
			if a.Unit != op.From {
				continue
			}
			path := fmt.Sprintf("ingredients.%d.amounts.%d.unit", i, j)
			out = append(out, change{
				Op:     op,
				Filter: bson.D{{Key: fmt.Sprintf("ingredients.%d.name", i), Value: ing.Name}, {Key: path, Value: op.From}},
				Set:    bson.D{{Key: path, Value: op.To}},
				Before: fmt.Sprintf("%s at %d: %s %s", ing.Name, a.Servings, a.Quantity, op.From),
				After:  fmt.Sprintf("%s %s", a.Quantity, op.To),
				apply:  func(t *target) { t.Ingredients[i].Amounts[j].Unit = op.To },
			})
		}
		if len(out) == 0 {
			if done {
				return nil, outcomeDone
			}
			return nil, outcomeChanged
		}
		return out, ""
	case OpEditStep:
		for _, s := range t.Steps {
			if s.Text == op.To {
				return nil, outcomeDone
			}
		}
		for k, s := range t.Steps {
			if s.Text != op.From || (s.Index != 0 && s.Index != op.Step) {
				continue
			}
			path := fmt.Sprintf("steps.%d.text", k)
			return []change{{
				Op:     op,
				Filter: bson.D{{Key: path, Value: op.From}},
				Set:    bson.D{{Key: path, Value: op.To}},
				Before: op.From,
				After:  op.To,
				apply:  func(t *target) { t.Steps[k].Text = op.To },
			}}, ""
		}
		return nil, outcomeChanged
	case OpAddIngredient:
		if findIngredient(t, op.Ingredient) >= 0 {
			return nil, outcomeDone
		}
		if opt.ingredientID == nil {
			return nil, outcomeChanged
		}
		id, ok := opt.ingredientID(op.Ingredient)
		if !ok {
			return nil, "no catalog ingredient named " + op.Ingredient
		}
		amounts := bson.A{}
		var added []tAmount
		for _, a := range op.Amounts {
			ad := bson.D{{Key: "servings", Value: a.Servings}, {Key: "quantity", Value: a.Quantity}}
			if opt.quantityValue {
				q, _ := ingredients.ParseQuantity(a.Quantity)
				ad = append(ad, bson.E{Key: "quantityValue", Value: q.Float64()})
			}
			if a.Unit != "" {
				ad = append(ad, bson.E{Key: "unit", Value: a.Unit})
			}
			amounts = append(amounts, ad)
			added = append(added, tAmount{Servings: a.Servings, Quantity: a.Quantity, Unit: a.Unit})
		}
		line := bson.D{{Key: "ingredientId", Value: id}, {Key: "name", Value: op.Ingredient},
			{Key: "pantryStaple", Value: op.PantryStaple}, {Key: "amounts", Value: amounts}}
		return []change{{
			Op:     op,
			Filter: bson.D{{Key: "ingredients.name", Value: bson.D{{Key: "$ne", Value: op.Ingredient}}}},
			Push:   bson.D{{Key: "ingredients", Value: line}},
			Before: "no " + op.Ingredient + " line",
			After:  op.Ingredient + " " + amountsText(added),
			apply: func(t *target) {
				t.Ingredients = append(t.Ingredients, tIngredient{Name: op.Ingredient, Amounts: added})
			},
		}}, ""
	case OpCountToWeight:
		i := findIngredient(t, op.Ingredient)
		if i < 0 {
			return nil, outcomeChanged
		}
		size, _ := ingredients.ParseQuantity(op.Quantity)
		ing := t.Ingredients[i]
		var out []change
		done := false
		for j, a := range ing.Amounts {
			if a.Unit == op.Unit {
				done = true
			}
			if a.Unit != op.From {
				continue
			}
			n, err := ingredients.ParseQuantity(a.Quantity)
			if err != nil || n.IsZero() {
				continue // no count to scale: left as it is
			}
			q := n.Mul(size)
			base := fmt.Sprintf("ingredients.%d.amounts.%d.", i, j)
			c := change{
				Op:       op,
				Servings: a.Servings,
				Filter: bson.D{
					{Key: fmt.Sprintf("ingredients.%d.name", i), Value: ing.Name},
					{Key: base + "servings", Value: a.Servings},
					{Key: base + "unit", Value: op.From},
					{Key: base + "quantity", Value: a.Quantity},
				},
				Set: bson.D{
					{Key: base + "unit", Value: op.Unit},
					{Key: base + "quantity", Value: q.String()},
				},
				Before: fmt.Sprintf("%s at %d: %s with no unit", ing.Name, a.Servings, a.Quantity),
				After:  fmt.Sprintf("%s %s", q.Format(), op.Unit),
			}
			if opt.quantityValue {
				c.Set = append(c.Set, bson.E{Key: base + "quantityValue", Value: q.Float64()})
			}
			raw := strconv.FormatFloat(q.Float64(), 'f', -1, 64) + " " + rawUnitWord(op.Unit) + " " + ing.Name
			c.Set = append(c.Set, bson.E{Key: base + "rawText", Value: raw})
			unit := op.Unit
			c.apply = func(t *target) {
				t.Ingredients[i].Amounts[j].Unit = unit
				t.Ingredients[i].Amounts[j].Quantity = q.String()
				t.Ingredients[i].Amounts[j].RawText = raw
			}
			out = append(out, c)
		}
		if len(out) == 0 {
			if done {
				return nil, outcomeDone
			}
			return nil, outcomeChanged
		}
		return out, ""
	}
	return nil, "unknown op"
}

// setQuantity is the quantity a change writes, or "".
func (c change) setQuantity() string {
	for _, e := range c.Set {
		if strings.HasSuffix(e.Key, ".quantity") {
			if s, ok := e.Value.(string); ok {
				return s
			}
		}
	}
	return ""
}

// rawUnitWord is a unit as the meal kit's raw text spells it: "13.4 ounce
// Black Beans".
func rawUnitWord(unit string) string {
	if unit == "oz" {
		return "ounce"
	}
	return unit
}

func amountsText(as []tAmount) string {
	var parts []string
	for _, a := range as {
		parts = append(parts, fmt.Sprintf("%d: %s %s", a.Servings, a.Quantity, a.Unit))
	}
	return "(" + strings.Join(parts, ", ") + ")"
}

// applyAll runs changes on t in memory, as the writes would.
func applyAll(t *target, cs []change) {
	for _, c := range cs {
		c.apply(t)
	}
}
