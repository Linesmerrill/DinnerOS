package recipeproofread

import (
	"context"
	"fmt"
	"regexp"
	"sort"
	"strings"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// CannedPlanName names the canned-amounts plan on its migration row.
const CannedPlanName = "canned-amounts-2026-12-08"

// Canned-amount patterns, as the report counts them.
const (
	PatternCannedCount = "canned item counted with no unit"
	PatternCannedStep  = "step states the canned item's count"
)

// CannedNote is a canned line the plan leaves for a person.
type CannedNote struct {
	Item, Title, CatalogKey, Why string
	Lines                        int
}

// CannedPlan builds the canned-amounts fixes from the data (Hark's Dec 8
// 2026 scan): starter cards count some canned food by the can with no unit,
// "1 Black Beans", where other starters write the can in ounces. Each such
// line of an item with a can size (recipes.CanOunces) gets that size times
// its count at every serving size, so 2 cans of black beans are 26.8 oz
// (shown as "27 oz"). A step that states the count ("1 can black beans")
// gets the same amount. Lines of an item no starter writes in ounces are
// left for a person, and so is corn a recipe means as ears.
//
// It only reads, and only the households' recipes and the Shared Recipes
// entries of those recipes, the scope Gather uses. Once the fixes are in, it
// finds nothing, so a rerun plans nothing.
func CannedPlan(ctx context.Context, db *mongo.Database, households []bson.ObjectID) (Plan, []CannedNote, error) {
	hh := bson.A{}
	for _, h := range households {
		hh = append(hh, h)
	}
	type found struct {
		title string
		items map[string]string // lower name → name as written
		steps []tStep
	}
	byKey := map[string]*found{}
	var keys []string
	var notes []CannedNote
	noted := map[string]bool{}
	scan := func(t target, starter bool) {
		f := byKey[t.CatalogKey]
		for _, ing := range t.Ingredients {
			lines := 0
			for _, a := range ing.Amounts {
				if a.Unit == "count" && a.Quantity != "" && recipes.CannedOrPackaged(ing.Name) {
					lines++
				}
			}
			if lines == 0 {
				continue
			}
			lower := strings.ToLower(strings.TrimSpace(ing.Name))
			_, sized := recipes.CanOunces(ing.Name)
			why := ""
			switch {
			case !sized:
				why = "no starter writes " + ing.Name + " in ounces, so there's no can size to use"
			case lower == "corn" && meansEars(t.Steps):
				why = "the steps treat the corn as ears, not a can"
			}
			if why != "" {
				if k := t.CatalogKey + "|" + lower; !noted[k] {
					noted[k] = true
					notes = append(notes, CannedNote{Item: ing.Name, Title: t.Name, CatalogKey: t.CatalogKey, Why: why, Lines: lines})
				}
				continue
			}
			if f == nil {
				f = &found{title: t.Name, items: map[string]string{}}
				byKey[t.CatalogKey] = f
				keys = append(keys, t.CatalogKey)
			}
			if f.items[lower] == "" {
				f.items[lower] = ing.Name
			}
		}
		if f != nil && starter && f.steps == nil {
			f.steps = t.Steps
		}
	}
	read := func(coll string, filter bson.D, starter bool) ([]string, error) {
		cur, err := db.Collection(coll).Find(ctx, filter)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", coll, err)
		}
		defer cur.Close(ctx)
		var seen []string
		for cur.Next(ctx) {
			var t target
			if err := cur.Decode(&t); err != nil {
				return nil, fmt.Errorf("%s: %w", coll, err)
			}
			if t.CatalogKey == "" {
				continue
			}
			seen = append(seen, t.CatalogKey)
			scan(t, starter)
		}
		return seen, cur.Err()
	}
	owned, err := read(recipes.RecipesCollection, bson.D{{Key: "householdId", Value: bson.D{{Key: "$in", Value: hh}}},
		{Key: "catalogKey", Value: bson.D{{Key: "$exists", Value: true}, {Key: "$ne", Value: ""}}}}, true)
	if err != nil {
		return Plan{}, nil, err
	}
	if len(owned) > 0 {
		in := bson.A{}
		for _, k := range owned {
			in = append(in, k)
		}
		if _, err := read(catalog.RecipesCollection, bson.D{{Key: "catalogKey", Value: bson.D{{Key: "$in", Value: in}}}}, false); err != nil {
			return Plan{}, nil, err
		}
	}
	sort.Strings(keys)
	plan := Plan{Name: CannedPlanName}
	for _, k := range keys {
		f := byKey[k]
		pr := PlanRecipe{CatalogKey: k, Title: f.title}
		var names []string
		for _, name := range f.items {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			size, _ := recipes.CanOunces(name)
			pr.Ops = append(pr.Ops, Op{Op: OpCountToWeight, Pattern: PatternCannedCount, Ingredient: name,
				From: "count", Unit: "oz", Quantity: size.String(),
				Why: fmt.Sprintf("one can is %s oz in the other starters", size.Format())})
		}
		pr.Ops = append(pr.Ops, cannedStepOps(f.steps, names)...)
		plan.Recipes = append(plan.Recipes, pr)
	}
	sort.Slice(notes, func(a, b int) bool {
		if notes[a].Item != notes[b].Item {
			return notes[a].Item < notes[b].Item
		}
		return notes[a].Title < notes[b].Title
	})
	if len(plan.Recipes) == 0 {
		return plan, notes, nil
	}
	return plan, notes, plan.Validate()
}

var earsRe = regexp.MustCompile(`(?i)\b(ears?|cobs?|husks?|shuck)\b`)

// meansEars reports steps that handle corn as ears ("Shuck corn", "cut
// kernels off the cob"), where a count is a count.
func meansEars(steps []tStep) bool {
	for _, s := range steps {
		if earsRe.MatchString(s.Text) {
			return true
		}
	}
	return false
}

const stepCount = `(\d+(?:\s*[½¼¾])?|[½¼¾]|one|a|two|three)`

var countWords = map[string]string{"one": "1", "a": "1", "two": "2", "three": "3"}

// stepCountRe finds a step's count of the item: "1 can black beans", "2 cans
// of crushed tomatoes", "1 unit Corn".
func stepCountRe(name string) *regexp.Regexp {
	return regexp.MustCompile(`(?i)\b` + stepCount + `\s+(?:cans?|units?)\s+(?:of\s+)?(` + regexp.QuoteMeta(name) + `)\b`)
}

// cannedStepOps edits a step that states one of the items' count, so it
// says the ounces the list now gives: "Drain 1 can black beans" becomes
// "Drain 13.4 oz black beans". Each step gets one edit with every item in it.
func cannedStepOps(steps []tStep, names []string) []Op {
	var out []Op
	for k, s := range steps {
		text := s.Text
		for _, name := range names {
			size, _ := recipes.CanOunces(name)
			text = stepCountRe(name).ReplaceAllStringFunc(text, func(m string) string {
				sub := stepCountRe(name).FindStringSubmatch(m)
				word := strings.ToLower(strings.ReplaceAll(sub[1], " ", ""))
				if w := countWords[word]; w != "" {
					word = w
				}
				for glyph, frac := range map[string]string{"½": "1/2", "¼": "1/4", "¾": "3/4"} {
					if strings.HasSuffix(word, glyph) {
						whole := strings.TrimSuffix(word, glyph)
						if whole == "" {
							word = frac
						} else {
							q1, _ := ingredients.ParseQuantity(whole)
							q2, _ := ingredients.ParseQuantity(frac)
							word = q1.Add(q2).String()
						}
					}
				}
				n, err := ingredients.ParseQuantity(word)
				if err != nil || n.IsZero() {
					return m
				}
				return n.Mul(size).Format() + " oz " + sub[2]
			})
		}
		if text == s.Text {
			continue
		}
		step := s.Index
		if step == 0 {
			step = k + 1
		}
		out = append(out, Op{Op: OpEditStep, Pattern: PatternCannedStep, Step: step, From: s.Text, To: text})
	}
	return out
}
