package main

// fixlist: the numbered proofread fix list (Hark, row 15). It reads every starter
// recipe (one copy per HelloFresh recipe) and the listed households' own recipes,
// checks every ingredient line and step line at the default servings and at 4,
// and writes fixlist.jsonl and fixlist.md. Other households' recipes are only
// counted per problem: no titles, text or ids of theirs are written. It only reads.

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"

	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

type migration struct {
	Op          string `json:"op"`
	Ingredient  string `json:"ingredient,omitempty"`
	Step        int    `json:"step,omitempty"`
	Servings    int    `json:"servings,omitempty"`
	From        string `json:"from,omitempty"`
	To          string `json:"to,omitempty"`
	NeedsReview bool   `json:"needsReview,omitempty"`
}

type fixItem struct {
	N          int        `json:"n"`
	Title      string     `json:"title"`
	CatalogKey string     `json:"catalogKey,omitempty"`
	Recipe     string     `json:"recipe"` // starter, or own (Merrill's)
	RecipeID   string     `json:"recipeId,omitempty"`
	Where      string     `json:"where"`
	Servings   []int      `json:"servings,omitempty"`
	Line       string     `json:"line"`
	Pattern    string     `json:"pattern"`
	Problem    string     `json:"problem"`
	Fix        string     `json:"fix"`
	Kind       string     `json:"kind"` // renderer or data
	Severity   string     `json:"severity,omitempty"`
	Migration  *migration `json:"migration,omitempty"`
}

var (
	proteinWords = []string{"chicken", "beef", "pork", "shrimp", "salmon", "tilapia", "cod", "turkey", "sausage",
		"steak", "tofu", "bacon", "chorizo", "scallop", "lamb", "duck", "ham", "prosciutto", "tuna", "catfish",
		"barramundi", "halibut", "trout", "crab", "bratwurst", "sirloin", "ribeye", "pancetta",
		"tempeh", "haddock", "pollock", "swordfish", "mahi", "flank", "brisket", "carnitas", "salami", "pepperoni"}
	notProteinAfter = regexp.MustCompile(`^(?:s|es)?\s*(?:&\s*\w+\s+)?(?:seasoning|sauce|spice|rub|stock|broth|bouillon|concentrate|fries|demi|base|gravy|blend|bones?|fat|drippings|juices|-style|style|knife)`)
	optionalRe      = regexp.MustCompile(`(?i)if you|if using|if you're|swap|instead|chose|choose|customiz|upgrade|double|add-on|\bor\b.*\b(?:protein|chicken|beef|pork|shrimp)\b|^\s*\*|tip:|^\s*tip\b|replace|subbing|in place of|fully cooked|internal temperature|cooked through when|safe to eat`)
	pantrySteps     = map[string]bool{"butter": true, "nonstick cooking spray": true, "cooking spray": true, "sugar": true, "flour": true, "olive oil": true, "vegetable oil": true}
	fineVerbs       = map[string]bool{"pick": true, "used": true, "heaping": true, "core": true, "shake": true, "deseed": true, "seed": true, "put": true, "crumble": true, "break": true, "aside": true, "separate": true, "crack": true, "brushing": true, "reserving": true, "quarter": true, "halve": true, "slice": true, "mince": true}
	leadAmount      = regexp.MustCompile(`^[\d½⅓⅔¼¾⅛⅜⅝⅞ ]+`)
	sentenceSplit   = regexp.MustCompile(`[^.!?•\n]+[.!?]?`)
	pantryNames     = map[string]bool{"salt": true, "pepper": true, "black pepper": true, "kosher salt": true, "oil": true,
		"olive oil": true, "cooking oil": true, "vegetable oil": true, "water": true, "sugar": true, "flour": true,
		"ice": true, "sauce": true, "seasoning": true, "spice": true, "dressing": true, "glaze": true, "mix": true,
		"cheese": true, "cream": true, "stock": true, "broth": true, "juice": true, "zest": true, "rice": false}
	herbNouns    = map[string]bool{"cilantro": true, "parsley": true, "basil": true, "dill": true, "mint": true, "chives": true, "thyme": true, "rosemary": true, "sage": true, "tarragon": true, "oregano": true}
	packetNouns  = []string{"jam", "preserves", "jelly", "sauce", "paste", "seasoning", "spice", "blend", "concentrate", "stock", "broth", "dressing", "mayonnaise", "mayo", "vinegar", "oil", "honey", "syrup", "glaze", "aioli", "ketchup", "mustard", "salsa", "pesto", "chutney", "sriracha", "gochujang", "hoisin", "teriyaki", "ponzu", "tahini", "rub", "mix", "flakes", "powder", "sugar", "cornstarch", "breadcrumbs", "panko", "juice", "wine", "zaatar", "za'atar", "furikake", "relish", "molasses", "nectar", "puree", "purée", "bouillon", "base", "spread", "marinade", "dip", "fond", "chili crisp"}
	containerNou = []string{"sour cream", "cream cheese", "yogurt", "ricotta", "crema", "hummus", "crumbles", "mascarpone", "cottage cheese", "cream", "milk", "butter"}
	bagNouns     = []string{"almonds", "peanuts", "cashews", "pecans", "walnuts", "pistachios", "seeds", "crackers", "croutons", "chips", "crisps", "raisins", "cranberries", "coconut", "pepitas", "rice", "noodles", "pasta", "spaghetti", "penne", "linguine", "orzo", "couscous", "farro", "quinoa", "lentils", "grits", "polenta", "fusilli", "rigatoni", "cavatappi", "gnocchi", "ramen", "udon", "tortellini", "ravioli", "lo mein", "bulgur", "fregola", "shredded cheese", "mozzarella", "parmesan", "cheddar", "monterey jack", "feta", "goat cheese", "pecorino", "gouda", "fontina", "asiago", "gruyère", "gruyere", "provolone", "swiss", "colby", "pepper jack", "spinach", "arugula", "kale", "greens", "lettuce mix", "slaw", "coleslaw mix", "green beans", "snap peas", "snow peas", "edamame", "peas", "corn", "mushrooms", "tomatoes"}
	decimalLine  = regexp.MustCompile(`\b\d+\.\d+\b`)
	unitWords    = regexp.MustCompile(`^(?:oz|tsp|tbsp|Tbsp|cup|cups|clove|cloves|thumb|slice|slices|g|lb|unit|count)\b`)
)

func lower(s string) string { return strings.ToLower(strings.TrimSpace(s)) }

func wordIn(text, word string) bool {
	re := regexp.MustCompile(`\b` + regexp.QuoteMeta(word) + `(?:s|es)?\b`)
	return re.MatchString(text)
}

func optionalSentence(s string) bool { return optionalRe.MatchString(s) }

func plural(name string) string {
	words := strings.Fields(name)
	if len(words) == 0 {
		return name
	}
	last := words[len(words)-1]
	l := strings.ToLower(last)
	switch {
	case strings.HasSuffix(l, "s"):
		return name
	case strings.HasSuffix(l, "y") && !strings.ContainsAny(l[len(l)-2:len(l)-1], "aeiou"):
		last = last[:len(last)-1] + "ies"
	case strings.HasSuffix(l, "o"), strings.HasSuffix(l, "ch"), strings.HasSuffix(l, "sh"), strings.HasSuffix(l, "x"):
		last += "es"
	case strings.HasSuffix(l, "f"):
		last = last[:len(last)-1] + "ves"
	case strings.HasSuffix(l, "fe"):
		last = last[:len(last)-2] + "ves"
	default:
		last += "s"
	}
	words[len(words)-1] = last
	return strings.Join(words, " ")
}

func hasNoun(name string, nouns []string) string {
	l := lower(name)
	for _, n := range nouns {
		if strings.HasSuffix(l, n) || strings.HasSuffix(l, n+"s") {
			return n
		}
	}
	return ""
}

func qtyNumber(q string) (float64, bool) {
	if q == "" {
		return 0, false
	}
	if a, b, ok := strings.Cut(q, "/"); ok {
		x, e1 := strconv.ParseFloat(a, 64)
		y, e2 := strconv.ParseFloat(b, 64)
		if e1 != nil || e2 != nil || y == 0 {
			return 0, false
		}
		return x / y, true
	}
	x, err := strconv.ParseFloat(q, 64)
	return x, err == nil
}

type checker struct {
	vocab map[string]int
}

// recipeItems checks one recipe. Items come back without numbers.
func (c *checker) recipeItems(r recipes.Recipe) []fixItem {
	var out []fixItem
	base := fixItem{Title: r.Name, CatalogKey: r.CatalogKey, Recipe: "starter"}
	if r.Source != "hellofresh" {
		base.Recipe, base.CatalogKey, base.RecipeID = "own", "", r.ID
	}
	add := func(it fixItem) {
		it.Title, it.CatalogKey, it.Recipe, it.RecipeID = base.Title, base.CatalogKey, base.Recipe, base.RecipeID
		out = append(out, it)
	}
	def := recipes.Proof(r)
	sizes := []int{def.Servings}
	if slices.Contains(r.Servings, 4) && def.Servings != 4 {
		sizes = append(sizes, 4)
	}
	proofs := map[int]recipes.ProofRecord{}
	for _, n := range sizes {
		proofs[n] = recipes.ProofAt(r, n)
	}
	shown := func(i, n int) string {
		p := proofs[n]
		if len(p.Ingredients) == len(r.Ingredients) && i < len(p.Ingredients) {
			return p.Ingredients[i]
		}
		return r.Ingredients[i].Name
	}

	// Ingredient lines.
	var names []string
	for _, ing := range r.Ingredients {
		names = append(names, lower(ing.Name))
	}
	for i, ing := range r.Ingredients {
		var noAmount, withAmount []recipes.Amount
		for _, a := range ing.Amounts {
			if a.Quantity == "" && a.Unit != "" {
				noAmount = append(noAmount, a)
			} else if a.Quantity != "" {
				withAmount = append(withAmount, a)
			}
		}
		if len(noAmount) > 0 {
			var sv []int
			for _, a := range noAmount {
				sv = append(sv, a.Servings)
			}
			l := lower(ing.Name)
			line := shown(i, sizes[0])
			if l == "salt" || l == "pepper" || strings.HasSuffix(l, " salt") || strings.HasSuffix(l, " pepper") && strings.Contains(l, "black") {
				continue // the app shows plain "Salt" and "Black Pepper": nothing to fix
			}
			if n := noAmount[0].Servings; proofs[n].Servings == n && len(proofs[n].Ingredients) > 0 {
				line = shown(i, n)
			}
			mig := &migration{Op: "setAmount", Ingredient: ing.Name, NeedsReview: true}
			fix := "fill in the amount from the recipe source, or drop the unit and leave it as \"" + ing.Name + "\""
			if len(withAmount) > 0 {
				w := withAmount[0]
				if q, ok := qtyNumber(w.Quantity); ok && w.Unit == noAmount[0].Unit && w.Servings > 0 {
					scaled := q * float64(noAmount[0].Servings) / float64(w.Servings)
					to := strconv.FormatFloat(scaled, 'f', -1, 64)
					mig = &migration{Op: "setAmount", Ingredient: ing.Name, Servings: noAmount[0].Servings, To: to + " " + w.Unit}
					fix = fmt.Sprintf("set %s %s at %d servings, scaled from %s %s at %d", to, w.Unit, noAmount[0].Servings, w.Quantity, w.Unit, w.Servings)
				}
			}
			add(fixItem{Where: "ingredients", Servings: sv, Line: line, Pattern: "unit but no amount",
				Problem: fmt.Sprintf("the source gives \"%s\": a unit with no amount", noAmount[0].RawText),
				Fix:     fix, Kind: "data", Migration: mig})
			continue
		}
		// A canned item counted with no unit: "1 Black Beans" is one can.
		if it, ok := bareCannedItem(ing, sizes, shown(i, sizes[0])); ok {
			add(it)
		}
		// A count with no unit that reads badly.
		for _, n := range sizes {
			var a *recipes.Amount
			for k := range ing.Amounts {
				if ing.Amounts[k].Servings == n {
					a = &ing.Amounts[k]
				}
			}
			if a == nil || a.Unit != "count" {
				continue
			}
			q, ok := qtyNumber(a.Quantity)
			if !ok {
				continue
			}
			line := shown(i, n)
			l := lower(ing.Name)
			bare := strings.TrimSpace(leadAmount.ReplaceAllString(line, "")) == ing.Name && line != ing.Name
			if !bare {
				continue // the app already says a unit ("1 tsp (or 1 bouillon cube)", "2 Tbsp")
			}
			if noun := hasNoun(ing.Name, containerNou); noun != "" {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "count of a packaged food with no package word",
					Problem: "a number with no unit reads as a count of \"" + ing.Name + "\"",
					Fix:     fmt.Sprintf("say the package: \"%s container%s %s\"", a.Quantity, map[bool]string{true: "s"}[q > 1], ing.Name),
					Kind:    "data", Migration: &migration{Op: "setUnit", Ingredient: ing.Name, From: "count", To: "container"}})
				break
			}
			if noun := hasNoun(ing.Name, packetNouns); noun != "" {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "count of a packaged food with no package word",
					Problem: "a number with no unit reads as a count of \"" + ing.Name + "\"",
					Fix:     fmt.Sprintf("say the package: \"%s packet%s %s\"", a.Quantity, map[bool]string{true: "s"}[q > 1], ing.Name),
					Kind:    "data", Migration: &migration{Op: "setUnit", Ingredient: ing.Name, From: "count", To: "packet"}})
				break
			}
			if noun := hasNoun(ing.Name, bagNouns); noun != "" {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "count of a packaged food with no package word",
					Problem: "a number with no unit reads as a count of \"" + ing.Name + "\"",
					Fix:     fmt.Sprintf("say the package: \"%s bag%s %s\"", a.Quantity, map[bool]string{true: "s"}[q > 1], ing.Name),
					Kind:    "data", Migration: &migration{Op: "setUnit", Ingredient: ing.Name, From: "count", To: "bag"}})
				break
			}
			last := l
			if f := strings.Fields(l); len(f) > 0 {
				last = f[len(f)-1]
			}
			if herbNouns[last] {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "count of an herb with no bunch",
					Problem: "\"" + line + "\" doesn't say how much of the herb",
					Fix:     fmt.Sprintf("say \"%s bunch%s %s\"", a.Quantity, map[bool]string{true: "es"}[q > 1], ing.Name),
					Kind:    "data", Migration: &migration{Op: "setUnit", Ingredient: ing.Name, From: "count", To: "bunch"}})
				break
			}
			if last == "ginger" {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "count of ginger with no thumb",
					Problem: "\"" + line + "\" doesn't say how much ginger",
					Fix:     fmt.Sprintf("say \"%s thumb%s %s\"", a.Quantity, map[bool]string{true: "s"}[q > 1], ing.Name),
					Kind:    "data", Migration: &migration{Op: "setUnit", Ingredient: ing.Name, From: "count", To: "thumb"}})
				break
			}
			if q > 1 && plural(ing.Name) != ing.Name && !strings.HasSuffix(l, "zucchini") && !strings.HasSuffix(l, "broccolini") && !strings.Contains(lower(line), lower(plural(ing.Name))) {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "count above 1 with a singular name",
					Problem: "\"" + line + "\" should be plural",
					Fix:     fmt.Sprintf("show \"%s %s\": make a count's name plural when it's more than 1", a.Quantity, plural(ing.Name)),
					Kind:    "renderer"})
				break
			}
		}
		// Rendered lines: raw decimals or a bare unit.
		for _, n := range sizes {
			line := shown(i, n)
			if m := decimalLine.FindString(line); m != "" {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "raw decimal in an ingredient line",
					Problem: "\"" + m + "\" shows as a decimal", Fix: "show a kitchen fraction", Kind: "renderer"})
				break
			}
			if unitWords.MatchString(line) {
				add(fixItem{Where: "ingredients", Servings: []int{n}, Line: line, Pattern: "unit with no number in an ingredient line",
					Problem: "the line starts with a unit and no amount", Fix: "drop the bare unit", Kind: "renderer"})
				break
			}
		}
	}

	// Step lines: the checker, at every size.
	raw := map[int]string{}
	for i, st := range r.Steps {
		raw[i] = st.Text
	}
	baseSteps := proofs[sizes[0]].Steps
	type key struct {
		step    int
		pattern string
	}
	seen := map[key]bool{}
	for _, n := range sizes {
		for i, step := range proofs[n].Steps {
			if n != sizes[0] && i < len(baseSteps) && !slices.Equal(recipes.StepNumbers(step), recipes.StepNumbers(baseSteps[i])) {
				k := key{i, "step number scaled"}
				if !seen[k] {
					seen[k] = true
					add(fixItem{Where: fmt.Sprintf("step %d", i+1), Servings: []int{n}, Line: step, Pattern: "step number scaled",
						Problem: "a number in the step changed with the servings: " + strings.Join(recipes.StepNumbers(baseSteps[i]), ", ") + " became " + strings.Join(recipes.StepNumbers(step), ", "),
						Fix:     "keep times, temperatures, sizes and step numbers as written at every size", Kind: "renderer"})
				}
			}
			if strings.Contains(step, "<") && regexp.MustCompile(`</?[a-z]+>`).MatchString(step) && !seen[key{i, "html"}] {
				seen[key{i, "html"}] = true
				add(fixItem{Where: fmt.Sprintf("step %d", i+1), Servings: []int{n}, Line: step, Pattern: "HTML tags in a step",
					Problem: "the step shows HTML tags", Fix: "strip the tags", Kind: "renderer"})
			}
			for _, problem := range recipes.StepProblems(step) {
				kind, detail, _ := strings.Cut(problem, ":")
				detail = strings.TrimSpace(detail)
				k := key{i, kind}
				if seen[k] {
					continue
				}
				if kind == "amount inside a name" {
					if f := strings.Fields(detail); len(f) > 0 && fineVerbs[strings.ToLower(f[0])] {
						continue // "Pick ¼ oz cilantro", "we used ½ tsp": reads fine
					}
				}
				seen[k] = true
				it := fixItem{Where: fmt.Sprintf("step %d", i+1), Servings: []int{n}, Line: step, Pattern: "checker: " + kind,
					Problem: kind + ": " + detail, Kind: "renderer", Fix: fixFor(kind)}
				if r, ok := raw[i]; ok && detail != "" && strings.Contains(r, strings.Trim(detail, "· ")) {
					it.Kind = "data"
					it.Fix = "the recipe's own text says this: rewrite the step"
					it.Migration = &migration{Op: "editStep", Step: i + 1, From: strings.Trim(detail, "· "), NeedsReview: true}
				}
				add(it)
			}
		}
	}

	// Steps that name a protein the list doesn't have, and ingredients the steps use that
	// the list doesn't have.
	listText := strings.Join(names, " | ")
	var listProteins []string
	for _, p := range proteinWords {
		if wordIn(listText, p) {
			listProteins = append(listProteins, p)
		}
	}
	type wrongProtein struct {
		line  string
		steps []int
	}
	wrong := map[string]*wrongProtein{}
	var wrongOrder []string
	for i, st := range r.Steps {
		text := lower(st.Text)
		shownStep := st.Text
		if i < len(baseSteps) {
			shownStep = baseSteps[i]
		}
		flagged := map[string]bool{}
		for _, sentence := range sentenceSplit.FindAllString(text, -1) {
			if optionalSentence(sentence) {
				continue
			}
			for _, p := range proteinWords {
				re := regexp.MustCompile(`\b` + p + `(s|es)?\b`)
				for _, loc := range re.FindAllStringIndex(sentence, -1) {
					if notProteinAfter.MatchString(sentence[loc[1]:]) || flagged[p] {
						continue
					}
					if wordIn(listText, p) || wordIn(lower(r.Name), p) && !strings.Contains(listText, p) && len(listProteins) == 0 {
						continue
					}
					if len(listProteins) == 0 {
						continue // no protein on the list at all: a missing ingredient, below
					}
					flagged[p] = true
					if wrong[p] == nil {
						wrong[p] = &wrongProtein{line: shownStep}
						wrongOrder = append(wrongOrder, p)
					}
					wrong[p].steps = append(wrong[p].steps, i+1)
				}
			}
			for name := range c.vocab {
				if flagged[name] || pantryNames[name] || len(name) < 4 {
					continue
				}
				if !wordIn(sentence, name) {
					continue
				}
				if c.listHas(names, name) {
					continue
				}
				if slices.Contains(proteinWords, name) && len(listProteins) > 0 {
					continue // covered above as a wrong protein
				}
				// A longer name that's also there covers this one ("green beans" over "beans").
				covered := false
				for other := range c.vocab {
					if other != name && strings.Contains(other, name) && wordIn(sentence, other) {
						covered = true
						break
					}
				}
				if covered {
					continue
				}
				flagged[name] = true
				pattern := "step uses an ingredient the list doesn't have"
				if pantrySteps[name] {
					pattern = "step uses a pantry item the list doesn't have"
				}
				add(fixItem{Where: fmt.Sprintf("step %d", i+1), Line: shownStep, Pattern: pattern,
					Problem: fmt.Sprintf("the step uses \"%s\", which isn't on the ingredient list", name),
					Fix:     fmt.Sprintf("add %s to the list with its amount, or take it out of the step", name),
					Kind:    "data", Migration: &migration{Op: "addIngredient", Ingredient: name, Step: i + 1, NeedsReview: true}})
			}
		}
	}
	for _, p := range wrongOrder {
		w := wrong[p]
		var where []string
		for _, n := range w.steps {
			where = append(where, strconv.Itoa(n))
		}
		have := strings.Join(listProteins, ", ")
		titleSays := wordIn(lower(r.Name), p)
		titleList := false
		for _, lp := range listProteins {
			if wordIn(lower(r.Name), lp) {
				titleList = true
			}
		}
		it := fixItem{Where: "steps " + strings.Join(where, ", "), Line: w.line, Pattern: "step names a protein the list doesn't have",
			Problem: fmt.Sprintf("the steps say \"%s\"; the list has %s", p, have), Kind: "data"}
		switch {
		case titleSays && !titleList:
			it.Fix = fmt.Sprintf("the title and steps say %s, so the list's %s is the wrong protein: correct the list", p, have)
			it.Migration = &migration{Op: "fixListProtein", From: have, To: p, NeedsReview: true}
		case len(listProteins) == 1:
			it.Fix = fmt.Sprintf("change \"%s\" to \"%s\" in steps %s", p, listProteins[0], strings.Join(where, ", "))
			it.Migration = &migration{Op: "editSteps", From: p, To: listProteins[0]}
		default:
			it.Fix = "check which protein these steps mean and match them to the list (" + have + ")"
			it.Migration = &migration{Op: "editSteps", From: p, NeedsReview: true}
		}
		add(it)
	}
	return out
}

// bareCannedItem is the finding for a canned item counted with no unit at
// any of sizes ("1 Black Beans" for one can), at medium severity. Its fix
// is the can's ounces the other starters use, or a person when none does.
func bareCannedItem(ing recipes.RecipeIngredient, sizes []int, line string) (fixItem, bool) {
	var sv []int
	var first recipes.Amount
	for _, n := range sizes {
		if a, ok := recipes.BareCannedCount(ing, n); ok {
			if len(sv) == 0 {
				first = a
			}
			sv = append(sv, n)
		}
	}
	if len(sv) == 0 {
		return fixItem{}, false
	}
	it := fixItem{Where: "ingredients", Servings: sv, Line: line, Pattern: "canned item counted with no unit",
		Problem: fmt.Sprintf("the card says %s %s with no unit: it means cans", first.Quantity, ing.Name),
		Kind:    "data", Severity: recipes.BareCannedSeverity}
	if size, ok := recipes.CanOunces(ing.Name); ok {
		it.Fix = fmt.Sprintf("give it in ounces: one can is %s oz in the other starters (recipe-canned-amounts migration)", size.Format())
		it.Migration = &migration{Op: "countToWeight", Ingredient: ing.Name, From: "count", To: size.String() + " oz per count"}
	} else {
		it.Fix = "needs a person: no starter gives " + ing.Name + " in ounces"
		it.Migration = &migration{Op: "countToWeight", Ingredient: ing.Name, From: "count", NeedsReview: true}
	}
	return it, true
}

// listHas: the list names this ingredient, or a word for it the step could use.
func (c *checker) listHas(names []string, name string) bool {
	for _, n := range names {
		if strings.Contains(n, name) || wordIn(n, name) || strings.Contains(name, n) || strings.Contains(n, stem(name)) {
			return true
		}
		f := strings.Fields(n)
		nf := strings.Fields(name)
		if len(f) > 0 && len(nf) > 0 {
			ln, lname := stem(f[len(f)-1]), stem(nf[len(nf)-1])
			if ln == lname {
				return true // "red onion" for "yellow onion": the same thing, named a bit differently
			}
		}
	}
	return false
}

func stem(w string) string {
	for _, suf := range []string{"oes", "ies", "es", "s"} {
		if strings.HasSuffix(w, suf) && len(w) > len(suf)+2 {
			if suf == "ies" {
				return strings.TrimSuffix(w, suf) + "y"
			}
			if suf == "oes" {
				return strings.TrimSuffix(w, "es")
			}
			if suf == "es" && !strings.HasSuffix(w, "shes") && !strings.HasSuffix(w, "ches") && !strings.HasSuffix(w, "xes") {
				return strings.TrimSuffix(w, "s")
			}
			return strings.TrimSuffix(w, suf)
		}
	}
	return w
}

func fixFor(kind string) string {
	switch kind {
	case "two amounts":
		return "show one amount for the ingredient"
	case "amount after a describing word":
		return "put the amount before the whole name"
	case "servings note left in":
		return "apply the note at its servings and drop it at the others"
	case "unit without an amount":
		return "drop the unit or add its amount"
	case "amount inside a name":
		return "put the amount before the whole name"
	case "unit on a step number", "unit on a size":
		return "leave numbers that aren't amounts alone"
	case "raw decimal":
		return "show a kitchen fraction"
	case "minutes after heat":
		return "drop the leftover minutes after the heat words"
	case "count after remaining":
		return "no amount after \"remaining\""
	case "spacing":
		return "close the space before the comma"
	}
	return "rewrite so it reads naturally"
}

func fixList(ctx context.Context, coll *mongo.Collection, dir string, households []string) {
	rank := func(h string) int {
		if i := slices.Index(households, h); i >= 0 {
			return i
		}
		return len(households)
	}
	best := map[string]recipes.Recipe{}
	var order []string
	var own, others []recipes.Recipe
	err := recipes.ScanRecipes(ctx, coll, func(r recipes.Recipe) error {
		if r.Source != "hellofresh" || r.SourceRecipeID == "" {
			if slices.Contains(households, r.HouseholdID) {
				own = append(own, r)
			} else {
				others = append(others, r)
			}
			return nil
		}
		prev, ok := best[r.SourceRecipeID]
		if !ok {
			order = append(order, r.SourceRecipeID)
		}
		if !ok || rank(r.HouseholdID) < rank(prev.HouseholdID) {
			best[r.SourceRecipeID] = r
		}
		return nil
	})
	if err != nil {
		log.Fatal(err)
	}
	c := &checker{vocab: map[string]int{}}
	for _, id := range order {
		for _, ing := range best[id].Ingredients {
			c.vocab[lower(ing.Name)]++
		}
	}
	for k, n := range c.vocab {
		if n < 3 {
			delete(c.vocab, k)
		}
	}
	var items []fixItem
	for _, id := range order {
		items = append(items, c.recipeItems(best[id])...)
	}
	for _, r := range own {
		items = append(items, c.recipeItems(r)...)
	}
	// Number them grouped by kind then pattern, so the data items sit together for one migration.
	sort.SliceStable(items, func(a, b int) bool {
		if items[a].Kind != items[b].Kind {
			return items[a].Kind > items[b].Kind // renderer first, then data
		}
		return items[a].Pattern < items[b].Pattern
	})
	for i := range items {
		items[i].N = i + 1
	}
	otherCounts := map[string]int{}
	for _, r := range others {
		for _, it := range c.recipeItems(r) {
			otherCounts[it.Pattern]++
		}
	}
	os.MkdirAll(dir, 0o755)
	jf, err := os.Create(filepath.Join(dir, "fixlist.jsonl"))
	if err != nil {
		log.Fatal(err)
	}
	jw := bufio.NewWriter(jf)
	for _, it := range items {
		b, _ := json.Marshal(it)
		jw.Write(append(b, '\n'))
	}
	jw.Flush()
	jf.Close()

	type pk struct{ kind, pattern string }
	counts := map[pk]int{}
	recipesWith := map[pk]map[string]bool{}
	kinds := map[string]int{}
	for _, it := range items {
		k := pk{it.Kind, it.Pattern}
		counts[k]++
		if recipesWith[k] == nil {
			recipesWith[k] = map[string]bool{}
		}
		recipesWith[k][it.Title+it.CatalogKey] = true
		kinds[it.Kind]++
	}
	var keys []pk
	for k := range counts {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(a, b int) bool {
		if keys[a].kind != keys[b].kind {
			return keys[a].kind > keys[b].kind
		}
		return keys[a].pattern < keys[b].pattern
	})
	mf, err := os.Create(filepath.Join(dir, "fixlist.md"))
	if err != nil {
		log.Fatal(err)
	}
	mw := bufio.NewWriter(mf)
	fmt.Fprintf(mw, "# Recipe proofread fix list\n\n")
	fmt.Fprintf(mw, "%d starter recipes and %d of Merrill's own, every ingredient line and step line, at the default servings and at 4.\n\n", len(order), len(own))
	fmt.Fprintf(mw, "%d items: %d renderer (code), %d data (one migration).\n\n", len(items), kinds["renderer"], kinds["data"])
	fmt.Fprintf(mw, "| Kind | Pattern | Items | Recipes |\n|---|---|---|---|\n")
	for _, k := range keys {
		fmt.Fprintf(mw, "| %s | %s | %d | %d |\n", k.kind, k.pattern, counts[k], len(recipesWith[k]))
	}
	fmt.Fprintf(mw, "\nOther households' own recipes (%d): counts only.\n\n| Pattern | Items |\n|---|---|\n", len(others))
	var op []string
	for p := range otherCounts {
		op = append(op, p)
	}
	sort.Strings(op)
	for _, p := range op {
		fmt.Fprintf(mw, "| %s | %d |\n", p, otherCounts[p])
	}
	last := pk{}
	for _, it := range items {
		k := pk{it.Kind, it.Pattern}
		if k != last {
			fmt.Fprintf(mw, "\n## %s: %s (%d)\n\n", it.Kind, it.Pattern, counts[k])
			last = k
		}
		who := it.CatalogKey
		if it.Recipe == "own" {
			who = "Merrill's recipe"
		}
		sv := ""
		if len(it.Servings) > 0 {
			var s []string
			for _, n := range it.Servings {
				s = append(s, strconv.Itoa(n))
			}
			sv = " at " + strings.Join(s, " and ")
		}
		line := strings.Join(strings.Fields(it.Line), " ")
		if r := []rune(line); len(r) > 260 {
			line = string(r[:260]) + "…"
		}
		sev := ""
		if it.Severity != "" {
			sev = " [" + it.Severity + "]"
		}
		fmt.Fprintf(mw, "%d.%s **%s** (%s), %s%s: \"%s\". %s. Fix: %s.\n", it.N, sev, it.Title, who, it.Where, sv, line, it.Problem, it.Fix)
	}
	mw.Flush()
	mf.Close()
	fmt.Printf("%d items: %d renderer, %d data; %d starters, %d own, %d other recipes counted\n", len(items), kinds["renderer"], kinds["data"], len(order), len(own), len(others))
	for _, k := range keys {
		fmt.Printf("%s | %s | %d items | %d recipes\n", k.kind, k.pattern, counts[k], len(recipesWith[k]))
	}
	fmt.Println("others:")
	for _, p := range op {
		fmt.Printf("  %s: %d\n", p, otherCounts[p])
	}
}
