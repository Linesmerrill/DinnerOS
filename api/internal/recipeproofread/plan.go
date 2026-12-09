// Package recipeproofread holds the Dec 8 2026 recipe proofread data fixes
// (plan.json) and the code that works them out and writes them. The
// recipe-proofread migration runs it; cmd/proofreadfix reports it read-only.
package recipeproofread

import (
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// planJSON is the fix plan made from the Dec 8 2026 proofread fix list
// (cmd/proofread fixlist), re-checked against build 135's rendering. Its
// words are starter recipe text; no household data is in it.
//
//go:embed plan.json
var planJSON []byte

// Plan is every data fix, by starter recipe, plus the list's data items that
// are left alone on purpose and the ones a person has to decide.
type Plan struct {
	Name        string       `json:"name"`
	Recipes     []PlanRecipe `json:"recipes"`
	LeftAlone   []PlanNote   `json:"leftAlone"`
	NeedsPerson []PlanNote   `json:"needsPerson"`
}

// PlanRecipe is the fixes for one starter, named by its catalog key, which
// is the same on the starter, its copies and its Shared Recipes entry.
type PlanRecipe struct {
	CatalogKey string `json:"catalogKey"`
	Title      string `json:"title"`
	Ops        []Op   `json:"ops"`
}

// PlanNote is a fix list item the plan doesn't change, and why.
type PlanNote struct {
	Items      []int  `json:"items"`
	Title      string `json:"title"`
	CatalogKey string `json:"catalogKey"`
	Pattern    string `json:"pattern"`
	Why        string `json:"why"`
}

// Op kinds.
const (
	OpSetAmount     = "setAmount"
	OpSetUnit       = "setUnit"
	OpEditStep      = "editStep"
	OpAddIngredient = "addIngredient"
	OpCountToWeight = "countToWeight"
)

// Op is one fix. Each names the state it changes from, and changes a recipe
// only while the recipe is still in that state:
//
//   - setAmount: the ingredient's amount for Servings has Unit and no
//     quantity; it gets Quantity (and RawText, when its raw text is still
//     RawTextFrom).
//   - setUnit: each of the ingredient's amounts in unit From gets unit To.
//   - editStep: the step numbered Step whose text is exactly From gets To.
//   - addIngredient: a recipe with no line named Ingredient gets one, with
//     Amounts, linked to the catalog ingredient of that name.
//   - countToWeight: each of the ingredient's amounts in unit From with a
//     quantity gets unit Unit and that quantity times Quantity (one can is
//     Quantity oz), and its raw text says the new amount.
type Op struct {
	Op      string `json:"op"`
	Items   []int  `json:"items"`
	Pattern string `json:"pattern"`
	Why     string `json:"why,omitempty"`

	Ingredient  string `json:"ingredient,omitempty"`
	Servings    int    `json:"servings,omitempty"`
	Unit        string `json:"unit,omitempty"`
	Quantity    string `json:"quantity,omitempty"`
	RawText     string `json:"rawText,omitempty"`
	RawTextFrom string `json:"rawTextFrom,omitempty"`

	Step int    `json:"step,omitempty"`
	From string `json:"from,omitempty"`
	To   string `json:"to,omitempty"`

	PantryStaple bool        `json:"pantryStaple,omitempty"`
	Amounts      []AddAmount `json:"amounts,omitempty"`
}

// AddAmount is an added line's amount for one serving size.
type AddAmount struct {
	Servings int    `json:"servings"`
	Quantity string `json:"quantity"`
	Unit     string `json:"unit,omitempty"`
}

// MerrillHouseholdID is Merrill's household: the one holding his own recipe
// (a typed one, not from the meal kit). On production it is also the starter
// household (STARTER_RECIPES_HOUSEHOLD_ID). Only these households' recipes,
// and the Shared Recipes entries of their recipes, are in the plan's scope.
const MerrillHouseholdID = "6aa940907895ff325b652912"

// Load reads and checks the embedded plan, and returns it with its hash.
func Load() (Plan, string, error) { return loadPlan(planJSON) }

// loadPlan reads and checks a plan.
func loadPlan(raw []byte) (Plan, string, error) {
	var p Plan
	if err := json.Unmarshal(raw, &p); err != nil {
		return p, "", err
	}
	sum := sha256.Sum256(raw)
	if err := p.validate(); err != nil {
		return p, "", err
	}
	return p, hex.EncodeToString(sum[:]), nil
}

// Validate checks a plan built in code, as Load checks the shipped one.
func (p Plan) Validate() error { return p.validate() }

func (p Plan) validate() error {
	if p.Name == "" || len(p.Recipes) == 0 {
		return errors.New("plan: needs a name and recipes")
	}
	seen := map[string]bool{}
	for _, r := range p.Recipes {
		if r.CatalogKey == "" || seen[r.CatalogKey] {
			return fmt.Errorf("plan: %q: missing or repeated catalog key", r.Title)
		}
		seen[r.CatalogKey] = true
		steps := map[int]bool{}
		for i, op := range r.Ops {
			if err := op.validate(); err != nil {
				return fmt.Errorf("plan: %s op %d: %w", r.CatalogKey, i+1, err)
			}
			if op.Op == OpEditStep {
				if steps[op.Step] {
					return fmt.Errorf("plan: %s: step %d edited twice", r.CatalogKey, op.Step)
				}
				steps[op.Step] = true
			}
		}
	}
	return nil
}

func validUnit(u string) bool {
	_, err := ingredients.LookupUnit(u)
	return err == nil
}

func validQuantity(q string) bool {
	v, err := ingredients.ParseQuantity(q)
	return err == nil && v.Float64() > 0
}

func (op Op) validate() error {
	switch op.Op {
	case OpSetAmount:
		if op.Ingredient == "" || op.Servings <= 0 || !validUnit(op.Unit) || !validQuantity(op.Quantity) {
			return fmt.Errorf("setAmount needs an ingredient, servings, a known unit and a quantity: %+v", op)
		}
		if (op.RawText == "") != (op.RawTextFrom == "") {
			return errors.New("setAmount: rawText and rawTextFrom go together")
		}
	case OpSetUnit:
		if op.Ingredient == "" || !validUnit(op.From) || !validUnit(op.To) || op.From == op.To {
			return fmt.Errorf("setUnit needs an ingredient and two known units: %+v", op)
		}
	case OpEditStep:
		if op.Step <= 0 || strings.TrimSpace(op.From) == "" || strings.TrimSpace(op.To) == "" || op.From == op.To {
			return errors.New("editStep needs a step and two different texts")
		}
	case OpAddIngredient:
		if op.Ingredient == "" || len(op.Amounts) == 0 {
			return errors.New("addIngredient needs a name and amounts")
		}
		for _, a := range op.Amounts {
			if a.Servings <= 0 || !validQuantity(a.Quantity) || (a.Unit != "" && !validUnit(a.Unit)) {
				return fmt.Errorf("addIngredient: bad amount %+v", a)
			}
		}
	case OpCountToWeight:
		if op.Ingredient == "" || !validUnit(op.From) || !validUnit(op.Unit) || op.From == op.Unit || !validQuantity(op.Quantity) {
			return fmt.Errorf("countToWeight needs an ingredient, two known units and a size: %+v", op)
		}
	default:
		return fmt.Errorf("unknown op %q", op.Op)
	}
	return nil
}
