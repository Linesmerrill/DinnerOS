package recipes

import (
	"regexp"
	"slices"
	"strings"
)

// The Recipe Card in the app reads like a printed recipe card (issue 33): each
// step has a short title over it ("Prep", "Cook Pasta", "Make Sauce"), and
// beside the steps are the tools to get out, the pantry staples with their
// amounts, and one tip. Fixed rules make all of them from the recipe's own
// words, so the same recipe always reads the same.

// Card is what the Recipe Card shows beside the steps.
type Card struct {
	// Tip is one short line worth knowing before starting, or "".
	Tip string
	// Tools are the pots, pans and other things to get out: the recipe's own
	// list, or the ones its steps name.
	Tools []string
	// Staples are the pantry ingredients to have out.
	Staples []CardStaple
}

// CardStaple is one pantry staple and how much of it: "Butter", "2 Tbsp".
type CardStaple struct {
	Name   string
	Amount string
}

// maxTitleWords keeps a step's title on one line of its box.
const maxTitleWords = 3

var (
	// "PREP: Wash the produce." or "Cook the pasta\nBring a pot…": the
	// recipe's own title for the step.
	ownTitleRe = regexp.MustCompile(`^\s*([\p{L}][\p{L}&' -]{1,28}?)\s*(?::[ \t]+|:?[ \t]*\n)`)

	serveRe     = regexp.MustCompile(`(?i)\b(?:serve|divide\b[^.]*\bbetween|plate up|garnish)\b`)
	finishingRe = regexp.MustCompile(`(?i)\b(?:stir|toss|fold|mix|season|cook|simmer|heat|return|slice|fluff|whisk|combine|drain)\b`)
	prepRe      = regexp.MustCompile(`(?i)\b(?:wash|peel|dice|chop|mince|trim|halve|slice|zest|quarter|grate|cut|core|cube|shred|preheat|thaw)\b`)
	// Something mixed or cooked down into a new thing, and what it's called.
	madeRe = regexp.MustCompile(`(?i)\b(gravy|sauce|dressing|vinaigrette|glaze|slaw|salsa|crema|guacamole|pesto|marinade|aioli|batter|dough|meatballs|patties|broth|soup)\b`)
	makeRe = regexp.MustCompile(`(?i)\b(?:whisk|combine|mix|stir in|stir together|form|simmer|thicken(?:s|ed)?|blend|mash)\b`)
	// What comes right before a thing the step makes, not one it only uses
	// ("with half the sauce"): "until gravy is smooth", "to make the dressing",
	// "form into meatballs".
	madeBeforeRe = regexp.MustCompile(`(?i)\b(?:until|to make|make)\s+(?:an? |the )?$`)
	formedRe     = regexp.MustCompile(`(?i)\b(?:form|shape|roll)\b[^.]*\s(?:into\s+)?(?:\d+(?:-\d+)?\s+)?$`)

	addRe      = regexp.MustCompile(`(?i)\b(?:add|pour|pile|put|place|arrange)\b`)
	assembleRe = regexp.MustCompile(`(?i)\b(?:assemble|build|fill|stuff|roll up|layer|spread)\b`)
)

// cookVerbs are what a step's time is spent doing, most telling first.
var cookVerbs = []struct {
	re    *regexp.Regexp
	title string
	// alone leaves out what's worked on: several things go in at once, so
	// naming one would mislead.
	alone bool
}{
	{regexp.MustCompile(`(?i)\broast(?:ed)?\b`), "Roast", false},
	{regexp.MustCompile(`(?i)\bbake\b`), "Bake", false},
	{regexp.MustCompile(`(?i)\bgrill\b`), "Grill", false},
	{regexp.MustCompile(`(?i)\bbroil\b`), "Broil", false},
	{regexp.MustCompile(`(?i)\bsear\b`), "Sear", false},
	{regexp.MustCompile(`(?i)\btoast\b`), "Toast", false},
	{regexp.MustCompile(`(?i)\bpickle\b`), "Pickle", false},
	{regexp.MustCompile(`(?i)\b(?:marinate|marinade)\b`), "Marinate", true},
	{regexp.MustCompile(`(?i)\b(?:cook|boil|simmer|saut[eé]|fry|brown|steam|scramble)\b`), "Cook", false},
	{regexp.MustCompile(`(?i)\bwarm\b`), "Warm", false},
	// "Cover and let it sit off the heat": the step is the wait, whatever is stirred after.
	{regexp.MustCompile(`(?i)^\W*(?:cover|remove|let|leave)\b[^.]*\b(?:rest|sit|stand)\b`), "Rest", false},
	{regexp.MustCompile(`(?i)\b(?:toss|combine|mix|whisk|stir)\b`), "Mix", true},
	{regexp.MustCompile(`(?i)\bblend\b`), "Blend", true},
	{regexp.MustCompile(`(?i)\b(?:chill|refrigerate)\b`), "Chill", true},
	{regexp.MustCompile(`(?i)\bheat\b`), "Heat", true},
}

// stepTitle is a step's title in one to three words, or "" when nothing in it
// says what it's for. `first` and `last` are its place in the recipe.
func stepTitle(st InstructionStep, first, last bool) string {
	text := st.Text
	if own := ownTitle(text); own != "" {
		return own
	}
	if last && serveRe.MatchString(text) {
		if finishingRe.MatchString(text) {
			return "Finish & Serve"
		}
		return "Serve"
	}
	subject := stepSubject(st)
	prep := len(prepRe.FindAllString(text, -1))
	if first && prep >= 1 || prep >= 3 && subject == "" {
		return "Prep"
	}
	if made := madeThing(text); made != "" {
		if made == "Meatballs" || made == "Patties" {
			return "Form " + made
		}
		return "Make " + made
	}
	for _, v := range cookVerbs {
		if !v.re.MatchString(text) {
			continue
		}
		switch {
		case v.alone || subject == "":
			return v.title
		case strings.Contains(strings.ToLower(subject), strings.ToLower(v.title)):
			// "Cook Chuck Roast", not "Roast Chuck Roast".
			return shortTitle("Cook", subject)
		}
		return shortTitle(v.title, subject)
	}
	switch {
	case assembleRe.MatchString(text):
		return "Assemble"
	case last:
		return "Finish"
	case prep > 0:
		return "Prep"
	case serveRe.MatchString(text):
		return "Serve"
	case subject != "" && addRe.MatchString(text):
		return shortTitle("Add", subject)
	}
	return ""
}

// ownTitle is the title the recipe itself gives the step, written before it.
func ownTitle(text string) string {
	m := ownTitleRe.FindStringSubmatch(text)
	if m == nil {
		return ""
	}
	title := strings.TrimSpace(m[1])
	if len(strings.Fields(title)) > maxTitleWords+1 {
		return ""
	}
	switch strings.ToLower(title) {
	case "tip", "note", "step", "optional", "meanwhile", "pro tip", "chef's tip":
		return ""
	}
	return cardWords(strings.ToLower(title))
}

// cardWords capitalizes every word of a title but the small ones: "Make the
// Filling".
func cardWords(text string) string {
	words := strings.Fields(text)
	for i, w := range words {
		if i == 0 || !slices.Contains([]string{"a", "an", "and", "the", "of", "with", "to"}, w) {
			words[i] = titleWords(w)
		}
	}
	return strings.Join(words, " ")
}

// madeThing is what the step makes ("Gravy", "Sauce"), when it mixes or cooks
// something down into one, not when it only uses one made before.
func madeThing(text string) string {
	if !makeRe.MatchString(text) {
		return ""
	}
	for _, m := range madeRe.FindAllStringIndex(text, -1) {
		word, before := strings.ToLower(text[m[0]:m[1]]), text[:m[0]]
		formed := strings.HasPrefix(word, "meatball") || word == "patties"
		if formed && formedRe.MatchString(before) || !formed && madeBeforeRe.MatchString(before) {
			return titleWords(word)
		}
	}
	return ""
}

// titleNouns are the plain names a title uses for what's cooked: "Rice" for
// jasmine rice, "Chicken" for chicken breast strips.
var titleNouns = append(append([]string{}, timerProteins...),
	"meatballs", "shrimp", "scallops", "tofu", "pasta", "rice", "noodles", "couscous", "quinoa", "farro", "potatoes",
	"sweet potatoes", "green beans", "brussels sprouts", "asparagus", "cauliflower", "broccoli", "carrots", "zucchini",
	"mushrooms", "peppers", "tomatoes", "onion", "onions", "corn", "beans", "tortillas", "buns", "bread", "eggs", "bacon")

// notSubjectRe are things a step adds along the way, never what it's about.
var notSubjectRe = regexp.MustCompile(`(?i)\b(?:stock|concentrate|broth|sauce|sugar|paprika|cumin|powder|seasoning|spice|blend|flakes|nutmeg|cinnamon|cheese|parmesan|basil|parsley|cilantro|thyme|rosemary|oregano|dill|chives|garlic|ginger|salt|oil|butter|cream|flour|cornstarch|vinegar|soda|juice|zest|mustard|honey|syrup|ketchup|mayonnaise|chips|crumbs|panko|taste|water|cup)\b|^(?:black |ground )*pepper$|^(?:of|for|to)\b|:`)

// titleNoun is the short name a title uses for an ingredient or a timer's
// subject, or "" when it isn't what a step is about.
func titleNoun(name string) string {
	lower := strings.ToLower(strings.TrimSpace(name))
	if lower == "" || notSubjectRe.MatchString(lower) || timerSeasonings[lower] {
		return ""
	}
	// The longest one: "sweet potatoes" before "potatoes".
	best := ""
	for _, noun := range titleNouns {
		if len(noun) > len(best) && (strings.HasSuffix(lower, noun) || strings.HasPrefix(lower, noun+" ") || strings.Contains(lower, " "+noun+" ")) {
			best = noun
		}
	}
	if best != "" {
		return best
	}
	return lower
}

// stepSubject is what the step mostly cooks: what its longest time is for,
// else the first thing it names that a title can be about.
func stepSubject(st InstructionStep) string {
	longest, subject := 0, ""
	for _, t := range st.Timers {
		if noun := titleNoun(t.Subject); noun != "" && t.Subject != heatPanSubject && noun != "meat" && t.HighSeconds > longest {
			longest, subject = t.HighSeconds, noun
		}
	}
	if subject != "" {
		return subject
	}
	for _, seg := range st.Segments {
		if noun := titleNoun(seg.Name); seg.Kind == SegmentIngredient && noun != "" {
			return noun
		}
	}
	return ""
}

// shortTitle joins the verb and what it's done to in at most three words. A
// long name keeps its last words: "Cook Chicken Breasts", not "Cook Boneless
// Skinless Chicken Breasts".
func shortTitle(verb, subject string) string {
	words := strings.Fields(strings.Map(func(r rune) rune {
		if r == ',' || r == '(' || r == ')' {
			return ' '
		}
		return r
	}, subject))
	if keep := maxTitleWords - 1; len(words) > keep {
		words = words[len(words)-keep:]
	}
	return verb + " " + cardWords(strings.Join(words, " "))
}

// toolRe finds the cookware a step names, with its size.
var toolRe = regexp.MustCompile(`(?i)\b(?:(large|medium|small)[- ](?:sized\s+)?)?(?:(?:nonstick|heavy|heavy-bottomed|ovenproof|microwave-safe|rimmed|mixing|deep|shallow)\s+)*(baking sheet|sheet pan|baking dish|casserole dish|dutch oven|slow cooker|pressure cooker|air fryer|stand mixer|food processor|blender|frying pan|saucepan|skillet|wok|pot|pan|bowl|strainer|colander|peeler|zester|grater|potato masher|rolling pin|meat thermometer|cutting board|plastic wrap|paper towels?|aluminum foil|foil|parchment paper|parchment)\b`)

// toolNames are the names the card uses for a tool written several ways.
var toolNames = map[string]string{
	"sheet pan": "Baking Sheet", "colander": "Strainer", "paper towel": "Paper Towels", "aluminum foil": "Foil",
	"parchment": "Parchment Paper", "frying pan": "Pan",
}

// cardTools are the recipe's own tools, or the ones its steps name in order.
// A plain "pan" after "large pan" is the same pan.
func cardTools(r Recipe) []string {
	var out []string
	for _, tool := range r.Utensils {
		if tool = strings.TrimSpace(tool); tool != "" && !slices.ContainsFunc(out, func(t string) bool { return strings.EqualFold(t, tool) }) {
			out = append(out, cardWords(strings.ToLower(tool)))
		}
	}
	if len(out) > 0 {
		return out
	}
	sized := map[string]bool{}
	type found struct{ size, name string }
	var all []found
	for _, step := range r.Steps {
		for _, m := range toolRe.FindAllStringSubmatch(step.Text, -1) {
			name := strings.ToLower(m[2])
			if known, ok := toolNames[name]; ok {
				name = known
			} else {
				name = cardWords(name)
			}
			size := ""
			if m[1] != "" {
				size, sized[name] = titleWords(strings.ToLower(m[1])), true
			}
			all = append(all, found{size, name})
		}
	}
	for _, f := range all {
		if f.size == "" && sized[f.name] {
			continue
		}
		tool := strings.TrimSpace(f.size + " " + f.name)
		if !slices.Contains(out, tool) {
			out = append(out, tool)
		}
	}
	return out
}

// cardStapleRe is the pantry the card lists beside the steps, for a recipe
// whose lines don't say what's a staple.
var cardStapleRe = regexp.MustCompile(`(?i)^(?:kosher |sea |table )?salt$|^(?:black |ground black )?pepper$|^(?:olive |cooking |vegetable |canola )?oil$|^(?:unsalted |salted )?butter$|^(?:granulated |white )?sugar$|^(?:all-purpose )?flour$`)

// cardStaples are the pantry staples the household uses in this recipe, in the
// recipe's order, each once.
func cardStaples(r Recipe, states []IngredientState) []CardStaple {
	var out []CardStaple
	for _, st := range states {
		if st.LeftOut != nil || st.Index >= len(r.Ingredients) {
			continue
		}
		line := r.Ingredients[st.Index]
		if !line.PantryStaple && !cardStapleRe.MatchString(strings.TrimSpace(line.Name)) {
			continue
		}
		name, amount, _ := cookedAs(st)
		if slices.ContainsFunc(out, func(s CardStaple) bool { return strings.EqualFold(s.Name, name) }) {
			continue
		}
		staple := CardStaple{Name: name}
		if amount != nil {
			staple.Amount = amount.Text()
		}
		out = append(out, staple)
	}
	return out
}

// tipRe is a tip a step gives in its own words: "TIP: Lower the heat…".
var tipRe = regexp.MustCompile(`(?i)\b(?:pro |chef['’]s )?tip:\s*([^\n•]+?[.!])(?:\s|$)`)

// cardTip is the recipe's first own tip, else how hot to cook its meat.
func cardTip(r Recipe, temps []SafeTemp) string {
	for _, step := range r.Steps {
		if m := tipRe.FindStringSubmatch(step.Text); m != nil {
			tip := strings.TrimSpace(m[1])
			return strings.ToUpper(tip[:1]) + tip[1:]
		}
	}
	if len(temps) == 0 {
		return ""
	}
	lines := make([]string, 0, len(temps))
	for _, t := range temps {
		lines = append(lines, t.Text)
	}
	return "Cook to these temperatures. " + strings.Join(lines, ", ") + "."
}

// withCard adds the step titles and what the card shows beside the steps.
func withCard(r Recipe, out *Instructions) {
	for i := range out.Steps {
		out.Steps[i].Title = stepTitle(out.Steps[i], i == 0, i == len(out.Steps)-1 && i > 0)
	}
	out.Card = Card{Tip: cardTip(r, out.SafeTemps), Tools: cardTools(r), Staples: cardStaples(r, out.Ingredients)}
}
