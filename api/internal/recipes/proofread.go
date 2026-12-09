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
		if text := listedContainerText(r, ing.Index, servings); text != "" {
			line = text + " " + ing.Name // as the recipe page shows it: "1 jar"
		} else if ing.Amount != nil && ing.Amount.Text() != "" {
			line = ing.Amount.Text() + " " + ing.Name
		}
		rec.Ingredients = append(rec.Ingredients, line)
		if m := kitSentRe.FindString(line); m != "" {
			rec.Flags = append(rec.Flags, fmt.Sprintf("ingredient %d: meal kit wording: %s", ing.Index+1, m))
		}
	}
	for i, st := range in.Steps {
		rec.Steps = append(rec.Steps, st.Text)
		for _, f := range StepProblems(st.Text) {
			rec.Flags = append(rec.Flags, fmt.Sprintf("step %d: %s", i+1, f))
		}
	}
	// A canned item counted with no unit: "1 Black Beans" is one can.
	for i, line := range r.Ingredients {
		if a, ok := BareCannedCount(line, servings); ok {
			rec.Flags = append(rec.Flags, fmt.Sprintf("ingredient %d: canned item counted with no unit (%s): %s %s",
				i+1, BareCannedSeverity, a.Quantity, line.Name))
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
	// Hark's proofread patterns (Dec 7 2026).
	amountMidNameRe = regexp.MustCompile(`\b([A-Za-z]+)\s+` + proofNum + `(?:\s*` + proofUnit + `)?\s+([a-z][a-z-]*)`)
	stepUnitRe      = regexp.MustCompile(`(?i)\bsteps?\s+\d+\s*` + proofUnit + `\b`)
	inchUnitRe      = regexp.MustCompile(proofNum + `\s*` + proofUnit + `\s+inch`)
	wordAmountRe    = regexp.MustCompile(`(?i)\b(one|two|three|enough|a packet|one packet|a can|one can)\s+` + proofNum + `(?:\s|$)`)
	remainingRe     = regexp.MustCompile(`(?i)\bremaining\s+` + proofNum)
	rawDecimalRe    = regexp.MustCompile(`\b\d+\.\d+\s*(?:` + proofUnit + `|thumbs?|units?)?\b`)
	forFourRe       = regexp.MustCompile(`(?i)\(\s*for \d+\b|\bfor \d+ servings\b`)
	heatMinutesRe   = regexp.MustCompile(`(?i)heat,\s*\d+\s*minutes`)
	spaceCommaRe    = regexp.MustCompile(`\s+,|  +|[a-z]- [a-z]`)
	hyphenAmountRe  = regexp.MustCompile(`[a-z]-` + proofNum + `\s*` + proofUnit + `\b`)
	stepRefRe       = regexp.MustCompile(`(?i)\bstep\s+(\d+)`)
	unitArticleRe   = regexp.MustCompile(`(?i)\b(a|an|another|each|per|one|half a|of a|the|several|few|some|two|three|more)\s+` + proofUnit + `\b`)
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
	for _, m := range amountMidNameRe.FindAllStringSubmatch(text, -1) {
		if amountSlot[strings.ToLower(m[1])] || notAmountWord[strings.ToLower(m[2])] {
			continue
		}
		out = append(out, "amount inside a name: "+m[0])
		break
	}
	if m := stepUnitRe.FindString(text); m != "" {
		out = append(out, "unit on a step number: "+m)
	} else if m := inchUnitRe.FindString(text); m != "" {
		out = append(out, "unit on a size: "+m)
	} else if m := wordAmountRe.FindString(text); m != "" {
		out = append(out, "amount after a word amount: "+m)
	} else if m := hyphenAmountRe.FindString(text); m != "" {
		out = append(out, "amount inside a hyphenated word: "+m)
	}
	if m := remainingRe.FindString(text); m != "" {
		out = append(out, "count after remaining: "+m)
	}
	if m := rawDecimalRe.FindString(text); m != "" {
		out = append(out, "raw decimal: "+m)
	}
	if !servingsNoteRe.MatchString(text) {
		if m := forFourRe.FindString(text); m != "" {
			out = append(out, "servings note left in: "+m)
		}
	}
	if m := heatMinutesRe.FindString(text); m != "" {
		out = append(out, "minutes after heat: "+m)
	}
	if m := spaceCommaRe.FindString(text); m != "" {
		out = append(out, "spacing: "+strings.ReplaceAll(m, " ", "·"))
	}
	if m := kitSentRe.FindString(text); m != "" {
		out = append(out, "meal kit wording: "+m)
	}
	return out
}

// StepNumbers lists the "Step N" numbers a step names, so a check can see
// whether scaling changed them.
func StepNumbers(text string) []string {
	var out []string
	for _, m := range stepRefRe.FindAllStringSubmatch(text, -1) {
		out = append(out, m[1])
	}
	return out
}

// amountSlot are the words an amount may follow: verbs, joins and
// prepositions. After any other word an amount splits a name in two.
var amountSlot = map[string]bool{}

func init() {
	for _, w := range strings.Fields(`and or with of in into to onto over on plus then from for by about
		add adding added stir stirring combine melt whisk toss season sprinkle sprinkle drizzle pour place top
		mix heat use using reserve spread fold cook bake roast boil simmer measure keep set leave save divide
		blend beat cream rub coat brush mash squeeze zest juice grate shred chop dice mince slice cut halve
		quarter trim peel crush serve garnish dollop spoon scoop transfer arrange layer fill stuff wrap
		dissolve warm microwave bring cover soak rinse drain pat dry sear brown fry saute sauté grill broil
		toast steam whip knead roll shape form press dust spray grease line oil butter
		thinly finely roughly coarsely remaining reserved about approximately another additional extra
		the a an each together remove removing strip have has least within at take grab need needs
		about only just all both lay sit rest stand let wait drop pinch dash cool chill marinate
		than between peeling reduce increase double halve scale make makes yields yield is are be`) {
		amountSlot[w] = true
	}
}

// notAmountWord follow a number that counts time, heat or size, not food.
var notAmountWord = map[string]bool{"minutes": true, "minute": true, "seconds": true, "hours": true, "hour": true,
	"days": true, "day": true, "degrees": true, "inch": true, "inches": true, "times": true, "more": true,
	"to": true, "or": true, "and": true, "servings": true, "people": true, "pieces": true, "piece": true, "at": true, "a": true, "each": true, "per": true}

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

// listedContainerText is the recipe page's "1 jar" or "2 packets" for a
// counted packed line at servings, or "" for any other line.
func listedContainerText(r Recipe, index, servings int) string {
	if index < 0 || index >= len(r.Ingredients) {
		return ""
	}
	line := r.Ingredients[index]
	for _, a := range line.Amounts {
		if a.Servings == servings {
			listed, bare := NewIngredientAmountResponse(a, line.Name).Text, NewAmountResponse(a).Text
			if listed != bare {
				return listed
			}
			return ""
		}
	}
	return ""
}
