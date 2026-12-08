package recipes

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

// Hark's proofread (Dec 7 2026): an amount must never land inside a name
// ("Serve with tortilla 1 ½ oz chips", "sprinkle with white ½ cup cheddar").
// It goes before the whole phrase, or not at all.

// amountSlots are the words an amount may follow: verbs a step starts with,
// joins and prepositions.
var amountSlots = wordSet(`and or with of in into to onto over on plus then from for by about at
	add stir combine melt whisk toss season sprinkle drizzle pour place top mix heat use reserve spread
	fold cook bake roast boil simmer measure keep set leave save divide blend beat cream rub coat brush
	mash squeeze zest juice grate shred chop dice mince slice cut halve quarter trim peel crush serve
	garnish dollop spoon scoop transfer arrange layer fill stuff wrap dissolve warm microwave bring cover
	soak rinse drain pat dry sear brown fry saute sauté grill broil toast steam whip knead roll shape form
	press dust spray grease line tear stretch pierce prepare open empty remove strip break scatter
	together crack let sit rest cool chill scrape wipe swirl smear nestle tuck lay flip turn shake pulse
	puree purée process char blanch poach braise marinate around atop under between among across through
	seed deseed core pick separate wash drop dot nestle sprinkling brushing
	except including like as than plus also some more the`)

// nameWords may come before a name as part of it ("white cheddar",
// "instant rice", "tortilla chips").
var nameWords = wordSet(`white red green yellow black brown orange purple golden
	instant condensed canned roasted toasted cooked dried fresh frozen sweet wooden grape cherry baby
	freshly squeezed shredded sliced chopped diced minced grated crushed ground whole plain unsalted
	salted smoked spicy mild hot light dark extra-virgin virgin low-sodium reduced-fat
	olive sesame vegetable canola coconut soy fish chicken beef pork turkey vegetable tortilla chocolate
	snap snow corn salad tater slider chuck potato burger garlic onion lemon lime honey maple sour cream
	cheddar parmesan mozzarella rice wine apple cider balsamic rice pita naan flour corn bread egg
	leftover tomato pasta curry chili taco enchilada pizza pie hoagie brioche sandwich hamburger hot-dog`)

// leadQuantityWords already say how much of the name after them.
var leadQuantityWords = []string{"drizzle of", "splash of", "dash of", "handful of", "bit of", "sprinkle of",
	"dollop of", "knob of", "pinch of", "squeeze of", "a", "an", "one", "each", "enough", "and", "or"}

// packageAfter are words after a name that make it a package, not food to
// measure ("sealed honey packets", "massage rice in package").
var packageAfter = []string{" packet", " package", " sachet", " in package", " in its package", " in the package"}

func wordSet(s string) map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(s) {
		m[w] = true
	}
	return m
}

// nameLead looks at the words right before a name. moveLen is how many runes
// at the end of plain belong to the name ("white ") and go after the
// amount; drop means no amount fits ("a drizzle of olive oil").
func nameLead(plain []rune, names map[string]bool, sentenceStart func(before []rune) bool) (moveLen int, drop bool) {
	end := len(plain)
	if trailingSpaces(plain, end) == 0 {
		return 0, false
	}
	pos := end - trailingSpaces(plain, end)
	word, start := lastWord(plain, pos)
	lw := strings.ToLower(word)
	if word == "" || !isPlainWord(word) || isSlot(word, plain[:start], sentenceStart) || articles[lw] {
		return 0, false
	}
	if _, unit := unitCodes[lw]; unit || unitWords[lw] {
		return 0, false
	}
	moved := start
	for words := 0; ; words++ {
		if !nameWords[lw] && !names[lw] && !(unicode.IsUpper([]rune(word)[0]) && !sentenceStart(plain[:start])) {
			// A word that isn't a verb and isn't part of a name: leave the
			// step's words alone.
			return 0, true
		}
		moved = start
		gap := trailingSpaces(plain, start)
		if gap == 0 || words == 2 {
			return 0, true
		}
		word, start = lastWord(plain, start-gap)
		lw = strings.ToLower(word)
		if word == "" || !isPlainWord(word) {
			return 0, true
		}
		if isSlot(word, plain[:start], sentenceStart) {
			break
		}
	}
	before := strings.ToLower(strings.TrimRightFunc(string(plain[:moved]), unicode.IsSpace))
	for _, q := range leadQuantityWords {
		if endsWithWord(before, q) {
			return 0, true
		}
	}
	return end - moved, false
}

func isSlot(word string, before []rune, sentenceStart func([]rune) bool) bool {
	// "Bake corn breads": the step's first word is its verb.
	if sentenceStart(before) {
		return true
	}
	// "McCormick Grill Mates": a capital mid-sentence is part of a name.
	if w := []rune(word); len(w) > 0 && unicode.IsUpper(w[0]) {
		return false
	}
	return amountSlots[strings.ToLower(word)]
}

func packageNext(rest string) bool {
	rest = strings.ToLower(rest)
	for _, p := range packageAfter {
		if strings.HasPrefix(rest, p) {
			return true
		}
	}
	return false
}

// verbUse is a name used as a verb: "then oil it", "butter them".
func verbUse(rest string) bool {
	rest = strings.ToLower(rest)
	for _, p := range []string{" it", " them", " the pan", " the dish", " the baking", " a baking", " your"} {
		if strings.HasPrefix(rest, p) && (len(rest) == len(p) || !unicode.IsLetter([]rune(rest[len(p):])[0])) {
			return true
		}
	}
	return false
}

// inParens is whether the text so far is inside a short side note: an open
// parenthesis whose words start in lower case and hold no full sentence
// ("(you'll add pork then)"), not "(If desired, preheat oven. Bake rolls".
func inParens(before []rune) bool {
	open := -1
	for i, r := range before {
		switch r {
		case '(':
			open = i
		case ')':
			open = -1
		}
	}
	if open < 0 {
		return false
	}
	note := strings.TrimSpace(string(before[open+1:]))
	if note == "" || strings.Contains(note, ". ") {
		return false
	}
	first, _ := utf8.DecodeRuneInString(note)
	return unicode.IsLower(first)
}
