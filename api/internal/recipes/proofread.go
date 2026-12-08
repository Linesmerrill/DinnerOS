package recipes

import (
	"context"
	"fmt"
	"regexp"
	"strings"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
)

// ProofRecord is one recipe as the app shows it at its default servings, for
// a person to proofread line by line (Merrill, Dec 7 2026).
type ProofRecord struct {
	ID          string   `json:"id"`
	HouseholdID string   `json:"householdId,omitempty"`
	SourceType  string   `json:"sourceType"`
	Title       string   `json:"title"`
	Servings    int      `json:"servings"`
	Ingredients []string `json:"ingredients"`
	Steps       []string `json:"steps"`
	Flags       []string `json:"flags,omitempty"`
}

// Proof renders a recipe the way the cooking screen does at its smallest
// serving size, with no household choices applied, and checks every line.
func Proof(r Recipe) ProofRecord {
	servings, _ := instructionServings(r, "")
	return ProofAt(r, servings)
}

// ProofAt is Proof at one of the recipe's serving sizes.
func ProofAt(r Recipe, servings int) ProofRecord {
	in := Annotate(r, servings, nil, false)
	rec := ProofRecord{ID: r.ID, HouseholdID: r.HouseholdID, SourceType: r.Source, Title: r.Name, Servings: servings}
	for _, ing := range in.Ingredients {
		line := ing.Name
		if ing.Amount != nil && ing.Amount.Text() != "" {
			line = ing.Amount.Text() + " " + ing.Name
		}
		rec.Ingredients = append(rec.Ingredients, line)
	}
	for i, st := range in.Steps {
		rec.Steps = append(rec.Steps, st.Text)
		for _, f := range StepProblems(st.Text) {
			rec.Flags = append(rec.Flags, fmt.Sprintf("step %d: %s", i+1, f))
		}
	}
	// A line the app shows with no amount though the card measures it.
	for _, ing := range in.Ingredients {
		if ing.Amount != nil || ing.Index >= len(r.Ingredients) || toTaste(ing.Name) {
			continue
		}
		for _, a := range r.Ingredients[ing.Index].Amounts {
			if a.Servings == servings && measuringUnits[a.Unit] {
				rec.Flags = append(rec.Flags, fmt.Sprintf("ingredient %d: %s shows no amount", ing.Index+1, ing.Name))
				break
			}
		}
	}
	return rec
}

const (
	proofNum  = `(?:\d+(?:[.,/⁄]\d+)?(?:\s?[½¼¾⅓⅔⅛⅜⅝⅞])?|[½¼¾⅓⅔⅛⅜⅝⅞])`
	proofUnit = `(?:Tbsp|tbsp|TBSP|tsp|TSP|tablespoons?|teaspoons?|cups?|oz|ounces?|lbs?|pounds?|g|ml|cloves?)`
)

var (
	twoAmountsRe   = regexp.MustCompile(`\b` + proofNum + `\s*` + proofUnit + `\s+(?:[A-Za-z-]+\s+){0,2}` + proofNum + `\s*` + proofUnit + `\b`)
	adjAmountRe    = regexp.MustCompile(`(?i)\b(plain|unsalted|salted|fresh|cold|dried|large|small|medium|whole|extra-virgin|melted|softened|minced|chopped|diced|sliced|grated|shredded)\s+` + proofNum + `\s*` + proofUnit + `?\s+[a-z]`)
	servingsNoteRe = regexp.MustCompile(`(?i)\([^)]*\bfor \d+ servings?\)|\(\s*` + proofNum + `\s*` + proofUnit + `\s*\)`)
	danglingUnitRe = regexp.MustCompile(`(?:^|[^\d½¼¾⅓⅔⅛⅜⅝⅞\s]\s+|[.,;:]\s+)(Tbsp|tbsp|TBSP|tsp|TSP|tablespoons?|teaspoons?|oz)\b`)
	listWordRe     = regexp.MustCompile(`(?i)\b(and|or|then|with|plus|to|into|in|of)\b|[,;]`)
	unitArticleRe  = regexp.MustCompile(`(?i)\b(a|an|another|each|per|one|half a|of a|the|several|few|some|two|three|more)\s+` + proofUnit + `\b`)
)

// toTaste are the lines a card lists without an amount on purpose.
func toTaste(name string) bool {
	n := strings.ToLower(name)
	return strings.Contains(n, "salt") || strings.Contains(n, "pepper") && !strings.Contains(n, "bell")
}

var measuringUnits = map[string]bool{"tsp": true, "tbsp": true, "cup": true, "oz": true, "lb": true, "g": true, "ml": true, "fl oz": true, "kg": true, "l": true}

// StepProblems lists what reads wrong in a rendered step: two amounts for one
// ingredient, an amount between a describing word and its noun, a leftover
// "(X for 4 servings)" note, or a unit with no number before it.
func StepProblems(text string) []string {
	var out []string
	for _, m := range twoAmountsRe.FindAllString(text, -1) {
		if listWordRe.MatchString(m) {
			continue // "1 cup water and ½ tsp salt": two ingredients
		}
		out = append(out, "two amounts: "+strings.TrimSpace(m))
		break
	}
	if m := adjAmountRe.FindString(text); m != "" {
		out = append(out, "amount after a describing word: "+strings.TrimSpace(m))
	}
	if m := servingsNoteRe.FindString(text); m != "" {
		out = append(out, "servings note left in: "+m)
	}
	for _, loc := range danglingUnitRe.FindAllStringSubmatchIndex(text, -1) {
		unit := text[loc[2]:loc[3]]
		if unit == "g" || strings.HasPrefix(strings.ToLower(unit), "clove") {
			continue // "g" and "cloves" stand alone as words too
		}
		before := text[:loc[3]]
		if unitArticleRe.MatchString(before[max(0, len(before)-len(unit)-12):]) {
			continue
		}
		out = append(out, "unit without an amount: "+strings.TrimSpace(text[max(0, loc[2]-15):min(len(text), loc[3]+15)]))
		break
	}
	return out
}

// ScanRecipes calls fn with every recipe in the collection that isn't
// deleted, read only.
func ScanRecipes(ctx context.Context, coll *mongo.Collection, fn func(Recipe) error) error {
	cur, err := coll.Find(ctx, bson.D{{Key: "deletedAt", Value: bson.D{{Key: "$exists", Value: false}}}})
	if err != nil {
		return err
	}
	defer cur.Close(ctx)
	for cur.Next(ctx) {
		var d recipeDoc
		if err := cur.Decode(&d); err != nil {
			return err
		}
		if err := fn(d.toRecipe()); err != nil {
			return err
		}
	}
	return cur.Err()
}
