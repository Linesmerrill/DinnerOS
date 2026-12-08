package recipes

import (
	"math/big"
	"regexp"
	"strconv"
	"strings"
	"unicode"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// Meal-kit cards are written for their smallest box and note the bigger one
// along the way: "(For 4 servings, use a large pan.)", "Form into two patties
// (four patties for 4 servings)", "1 tsp water and 1 ½ tsp salt (2 tsp water
// and 1½ tsp salt for 4 servings)", "(2 tsp for 4 servings— we sent more)".
// The app cooks one size, so no note should be left in the step (Hark's Dec 7
// 2026 review: 460 at 4 servings, 182 at the card's size).
//
// servingNotesFor settles the notes the rest of the renderer can't, before
// ingredient names are found: for the card's size a note goes; for the
// note's size it's applied (its phrase or amounts go in place of the card's)
// or, when it can't be, its words stay as a plain sentence. Single amounts
// after a name ("1 Tbsp butter (2 Tbsp for 4 servings)") are left for the
// mention that reads them (otherServings), and the rest for boxNotes.
//
// forms are the step's ingredient names ("limes", "butter"): a note's words
// that measure one of them are read for the note's size, not grown again.
func servingNotesFor(text string, servings, base int, forms []string) string {
	if lower := strings.ToLower(text); !strings.Contains(lower, "for ") && !strings.Contains(lower, "servings") {
		return text
	}
	original := text
	text = weUsedNames(text)
	text = weUsedWords(text, servings, base)
	text = splitNoteTails(text)
	text = tipClauses(text, servings, base)
	text = useAllAmounts(text, servings, base)
	text = useNotes(text, servings, base, forms)
	text = forNotes(text, servings, base, forms)
	text = phraseNotes(text, servings, base)
	if text == original {
		return text
	}
	return tidyStepText(strings.TrimSpace(doubleRe.ReplaceAllString(text, " ")))
}

// noteSizeCloser reports whether the note for size n is the one that fits
// the size being cooked better than the card's own (base).
func noteSizeCloser(servings, base, n int) bool {
	if base > 0 && base < n {
		return 2*servings >= base+n
	}
	return servings >= n
}

const forServings = ` for (\d+)(?: servings?| people)?`

var (
	// "salt (we used ½ tsp; 1 tsp salt for 4 servings)": the name again
	// inside the note would split it at the name.
	weUsedNoteRe = regexp.MustCompile(`(?i)([A-Za-z]+)(\s*\(we used )([^;()]+?)(;\s*)([^;()]+?)(` + forServings + `\))`)
	// "(2 tsp for 4 servings— we sent more)", "(2 Tbsp for 4 servings; you’ll
	// use the rest in the next step)".
	noteTailRe = regexp.MustCompile(`\(([^()]+?)` + forServings + `\s*(?:;|—|–|,| -)\s*([^()]+?)\)`)
	// "(TIP: … stir in 1 Tbsp butter; 2 Tbsp for 4 servings.)"
	tipClauseRe = regexp.MustCompile(`;\s*(` + noteNumber + `)\s*([A-Za-z]+)` + forServings + `(\.?\)|\.)`)
	// "(Use 1½ tsp salt for 4 servings.)", "(We used 1 tsp salt for 4.)"
	useNoteRe = regexp.MustCompile(`\s*\(((?:[Uu]se|[Ww]e used) [^();]+?)` + forServings + `\.?\)`)
	// "(For 4 servings, spread out across entire sheet.)", "(for 4, zest one
	// lime and quarter both)"
	forParenRe = regexp.MustCompile(`\s*\(\s*[Ff]or (\d+)(?: servings?| people)?,\s*([^()]+?)\s*\)`)
	// "For 4, spread out across entire sheet." as a sentence of its own.
	forSentenceRe = regexp.MustCompile(`(?:^|[.!?)•]\s+|\n)((?:For (\d+)(?: servings?| people)?,|(\d+) SERVINGS?:)\s*([^.!?\n•]+)[.!?]?)`)
	// "(four patties for 4 servings)", "(large pot for 4)"
	phraseNoteRe    = regexp.MustCompile(`\s*\(([^()]{1,90}?)` + forServings + `\)`)
	sentenceEndRe   = regexp.MustCompile(`[.!?](?:\s|$)`)
	noteListSplitRe = regexp.MustCompile(`\s*,\s*(?:and\s+)?|\s+and\s+`)
)

// weUsedNames drops the name a "we used" note repeats from the word before
// it, so the note stays whole: "salt (we used ½ tsp; 1 tsp salt for 4
// servings)" reads as "salt (we used ½ tsp; 1 tsp for 4 servings)".
func weUsedNames(text string) string {
	return weUsedNoteRe.ReplaceAllStringFunc(text, func(m string) string {
		p := weUsedNoteRe.FindStringSubmatch(m)
		name := strings.ToLower(p[1])
		strip := func(s string) string {
			if head, ok := strings.CutSuffix(strings.TrimSpace(s), " "+name); ok {
				return head
			}
			if head, ok := strings.CutSuffix(strings.TrimSpace(s), " "+strings.TrimSuffix(name, "s")); ok {
				return head
			}
			return s
		}
		return p[1] + p[2] + strip(p[3]) + p[4] + strip(p[5]) + p[6]
	})
}

// splitNoteTails parts an amount note from the words after it: "(2 Tbsp for
// 4 servings; you’ll use the rest in the next step)" becomes "(2 Tbsp for 4
// servings) (you’ll use the rest in the next step)", so the amount is read
// like any other. "we sent more" is about the box, so it goes.
func splitNoteTails(text string) string {
	return noteTailRe.ReplaceAllStringFunc(text, func(m string) string {
		p := noteTailRe.FindStringSubmatch(m)
		amount := strings.TrimSpace(p[1])
		if !noteAmountRe.MatchString(amount) {
			return m
		}
		note := "(" + amount + " for " + p[2] + " servings)"
		tail := strings.TrimSpace(p[3])
		if strings.Contains(strings.ToLower(tail), "we sent more") || strings.Contains(strings.ToLower(tail), "we sent extra") {
			return note
		}
		return note + " (" + tail + ")"
	})
}

// tipClauses settles a tip's own note: "(TIP: stir in 1 Tbsp butter; 2 Tbsp
// for 4 servings.)" reads "1 Tbsp" for the card's size and "2 Tbsp" for the
// note's.
func tipClauses(text string, servings, base int) string {
	locs := tipClauseRe.FindAllStringSubmatchIndex(text, -1)
	for j := len(locs) - 1; j >= 0; j-- {
		loc := locs[j]
		before, after := text[:loc[0]], text[loc[8]:]
		open := strings.LastIndexByte(before, '(')
		if !strings.HasSuffix(text[loc[8]:loc[9]], ")") {
			// "TIP: For extra flavor, stir in 1 Tbsp butter; 2 Tbsp for 4
			// servings." as a sentence: the step's own amount grows with the
			// size as any other does, so the clause just goes.
			text = before + after
			continue
		} else if open < 0 || strings.HasPrefix(strings.ToLower(before[open:]), "(we used") {
			// "(we used ½ tsp; 1 tsp for 4)" is the mention's to read.
			continue
		}
		n, _ := strconv.Atoi(text[loc[6]:loc[7]])
		if n > 0 && noteSizeCloser(servings, base, n) {
			amount, unit := strings.TrimSpace(text[loc[2]:loc[3]]), text[loc[4]:loc[5]]
			if swapped, ok := swapLastAmount(before[open:], amount, unit); ok {
				before = before[:open] + swapped
			}
		}
		text = before + after
	}
	return text
}

// swapLastAmount puts amount in place of the last amount in s measured in
// unit ("1 Tbsp" → "2 Tbsp").
func swapLastAmount(s, amount, unit string) (string, bool) {
	unit = strings.TrimSuffix(strings.ToLower(unit), "s")
	re := regexp.MustCompile(`(?i)(` + noteNumber + `)(\s*` + regexp.QuoteMeta(unit) + `s?\b)`)
	all := re.FindAllStringSubmatchIndex(s, -1)
	if len(all) == 0 {
		return s, false
	}
	last := all[len(all)-1]
	return s[:last[2]] + amount + s[last[3]:], true
}

// useNotes settles "(Use 1½ tsp salt for 4 servings.)": gone for the card's
// size; for the note's, each amount goes on the line it measures, or the note
// reads as a sentence.
func useNotes(text string, servings, base int, forms []string) string {
	locs := useNoteRe.FindAllStringSubmatchIndex(text, -1)
	for j := len(locs) - 1; j >= 0; j-- {
		loc := locs[j]
		if useAllNote(text[loc[2]:loc[3]]) {
			continue
		}
		n, _ := strconv.Atoi(text[loc[4]:loc[5]])
		content := text[loc[2]:loc[3]]
		text = settleNote(text, loc[0], loc[1], content, n, servings, base, false, forms)
	}
	return text
}

// useAllNote is "(use all the beans, all the thyme, and 4 cups water for 4
// servings)", which useAllFor reads.
func useAllNote(content string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(content)), "use all")
}

// forNotes settles "(For 4 servings, …)" and "For 4, …." sentences.
func forNotes(text string, servings, base int, forms []string) string {
	for range 12 {
		if loc := forParenRe.FindStringSubmatchIndex(text); loc != nil {
			n, _ := strconv.Atoi(text[loc[2]:loc[3]])
			text = settleNote(text, loc[0], loc[1], text[loc[4]:loc[5]], n, servings, base, false, forms)
			continue
		}
		if loc := forSentenceRe.FindStringSubmatchIndex(text); loc != nil {
			var digits string
			if loc[4] >= 0 {
				digits = text[loc[4]:loc[5]]
			} else {
				digits = text[loc[6]:loc[7]]
			}
			n, _ := strconv.Atoi(digits)
			start := loc[2]
			for start > 0 && (text[start-1] == ' ' || text[start-1] == '\t') {
				start--
			}
			// "• 4 SERVINGS: Use 2 Tbsp butter." goes with its bullet.
			if strings.HasSuffix(text[:start], "•") {
				start -= len("•")
				for start > 0 && (text[start-1] == ' ' || text[start-1] == '\t') {
					start--
				}
			}
			text = settleNote(text, start, loc[3], text[loc[8]:loc[9]], n, servings, base, true, forms)
			continue
		}
		return text
	}
	return text
}

// settleNote handles one note spanning text[start:end] whose words are
// content: drop it for the card's size; for the note's size, put its amounts
// in place, or its words in place of the sentence that says the same thing
// ("Zest and quarter lime (for 4 servings, zest 2 limes and quarter both)"),
// or else its words as a sentence of their own.
func settleNote(text string, start, end int, content string, n, servings, base int, sentence bool, forms []string) string {
	before, after := text[:start], text[end:]
	if n <= 0 || !noteSizeCloser(servings, base, n) {
		return joinAround(before, after)
	}
	content = strings.TrimRight(strings.TrimSpace(content), ".;, ")
	lower := strings.ToLower(content)
	// "use ½ cup water and 2 tsp brown sugar", "we used 1 tsp salt"
	for _, lead := range []string{"use ", "we used "} {
		if items, ok := strings.CutPrefix(lower, lead); ok {
			if placed, ok := placeAmounts(before, content[len(content)-len(items):], n); ok {
				return joinAround(placed, after)
			}
		}
	}
	content = asciiFractions(content)
	lower = strings.ToLower(content)
	// The words stay as text from here: amounts of the step's ingredients go
	// back to the card's size, which the step grows from.
	content = toCardSize(content, n, base, forms)
	if !sentence {
		// "a medium pot (use a large pot for 4 servings)"
		if phrase, ok := strings.CutPrefix(lower, "use "); ok {
			if swapped, ok := swapPhrase(before, content[len(content)-len(phrase):]); ok {
				return swapped + after
			}
		}
		// The sentence it's in says the same thing for the card's size.
		sentenceStart := strings.LastIndexAny(before, ".!?\n") + 1
		head := strings.TrimSpace(before[sentenceStart:])
		if first, _, _ := strings.Cut(head, " "); first != "" {
			if noteFirst, _, _ := strings.Cut(lower, " "); strings.EqualFold(strings.Trim(first, ","), noteFirst) {
				lead := before[:sentenceStart]
				if sentenceStart > 0 {
					lead += " "
				}
				return lead + upperFirst(content) + after
			}
		}
	}
	plain := upperFirst(content) + "."
	trimmed := strings.TrimRight(before, " \t")
	if sentence || trimmed == "" || strings.HasSuffix(trimmed, ".") || strings.HasSuffix(trimmed, "!") ||
		strings.HasSuffix(trimmed, "?") || strings.HasSuffix(trimmed, "\n") {
		sep := " "
		if trimmed == "" || strings.HasSuffix(trimmed, "\n") {
			sep = ""
		}
		return trimmed + sep + plain + after
	}
	// Mid-sentence: the note's words follow the sentence it was in.
	if loc := sentenceEndRe.FindStringIndex(after); loc != nil {
		return before + after[:loc[0]+1] + " " + plain + after[loc[0]+1:]
	}
	return strings.TrimRight(before+after, " .") + ". " + plain
}

// placeAmounts puts each amount in a list ("⅓ cup water, 2 tsp sugar, and 2
// Tbsp butter") after the line it measures as that line's own note for size
// n, where the rest of the renderer reads it. ok is false unless every one
// finds its line.
func placeAmounts(before, list string, n int) (string, bool) {
	items := noteListSplitRe.Split(strings.TrimSpace(list), -1)
	if len(items) == 0 {
		return before, false
	}
	type placement struct {
		at   int
		note string
	}
	var placed []placement
	for _, item := range items {
		item = strings.TrimSpace(item)
		amount, name, ok := noteItem(item)
		if !ok {
			return before, false
		}
		at, weUsedAt, ok := lineFor(before, name)
		if !ok {
			return before, false
		}
		if weUsedAt >= 0 {
			// "salt (we used ¾ tsp)": the note's amount joins it.
			placed = append(placed, placement{at: weUsedAt, note: "; " + amount + " for " + strconv.Itoa(n) + " servings"})
			continue
		}
		placed = append(placed, placement{at: at, note: " (" + amount + " for " + strconv.Itoa(n) + " servings)"})
	}
	// Right to left, so earlier positions hold.
	for i := len(placed) - 1; i >= 0; i-- {
		for j := 0; j < i; j++ {
			if placed[j].at > placed[i].at {
				placed[i], placed[j] = placed[j], placed[i]
			}
		}
	}
	out := before
	for i := len(placed) - 1; i >= 0; i-- {
		out = out[:placed[i].at] + placed[i].note + out[placed[i].at:]
	}
	return out, true
}

// noteItem splits "1½ tsp salt" into "1½ tsp" and "salt".
func noteItem(item string) (amount, name string, ok bool) {
	fields := strings.Fields(item)
	for i := len(fields) - 1; i >= 1; i-- {
		head := strings.Join(fields[:i], " ")
		if !noteAmountRe.MatchString(head) {
			continue
		}
		unit := strings.ToLower(fields[i-1])
		if _, isUnit := unitCodes[unit]; !isUnit {
			continue
		}
		return asciiFractions(head), strings.Join(fields[i:], " "), true
	}
	return "", "", false
}

// asciiFractions writes "1/3 cup" as "⅓ cup".
func asciiFractions(s string) string {
	return asciiFractionRe.ReplaceAllStringFunc(s, func(m string) string {
		if g, ok := fractionGlyphs[m]; ok {
			return g
		}
		return m
	})
}

var asciiFractionRe = regexp.MustCompile(`\b[1-7]/[2-8]\b`)

// lineFor finds where the step last measured name ("2 Tbsp butter"): the
// position right after the name. weUsedAt is where a "we used" note after it
// closes, or -1.
func lineFor(before, name string) (at, weUsedAt int, ok bool) {
	forms := []string{name}
	if s := singularize(name); s != name {
		forms = append(forms, s)
	}
	for _, form := range forms {
		re := regexp.MustCompile(`(?i)\b` + regexp.QuoteMeta(form) + `\b`)
		all := re.FindAllStringIndex(before, -1)
		for i := len(all) - 1; i >= 0; i-- {
			loc := all[i]
			rest := before[loc[1]:]
			if strings.HasPrefix(rest, " (") && !strings.HasPrefix(strings.ToLower(rest), " (we used") {
				continue
			}
			if m := weUsedOnlyRe.FindStringIndex(rest); m != nil {
				return loc[1], loc[1] + m[1] - 1, true
			}
			if _, _, stated := statedAmount([]rune(before[:loc[0]])); stated {
				return loc[1], -1, true
			}
			// "¼ cup reserved pasta cooking water"
			head := strings.TrimRight(before[:loc[0]], " ")
			if sp := strings.LastIndexByte(head, ' '); sp >= 0 {
				word := strings.ToLower(head[sp+1:])
				if _, isUnit := unitCodes[word]; !isUnit && !isNumberWord(word) {
					if _, _, stated := statedAmount([]rune(head[:sp+1])); stated {
						return loc[1], -1, true
					}
				}
			}
		}
	}
	return 0, -1, false
}

// "(we used ¾ tsp)" with nothing for another size yet.
var weUsedOnlyRe = regexp.MustCompile(`(?i)^\s*\(we used [^;()]+\)`)

// phraseNotes settles a note that names the bigger box's version of a thing
// ("Form into two patties (four patties for 4 servings)", "in a medium pot
// (large pot for 4 servings)"): for the note's size its words take the
// thing's place; when they can't, they stay without "for 4 servings".
// Notes for the card's size are left to dropForeignNotes.
func phraseNotes(text string, servings, base int) string {
	locs := phraseNoteRe.FindAllStringSubmatchIndex(text, -1)
	for j := len(locs) - 1; j >= 0; j-- {
		loc := locs[j]
		n, _ := strconv.Atoi(text[loc[4]:loc[5]])
		phrase := strings.TrimSpace(text[loc[2]:loc[3]])
		lower := strings.ToLower(phrase)
		if n <= 0 || !noteSizeCloser(servings, base, n) || strings.HasPrefix(lower, "we used") {
			continue
		}
		before, after := text[:loc[0]], text[loc[1]:]
		// "Reserve 1 tsp maple syrup for sweet potatoes (2 tsp for 4)", "juice
		// from 1 lime wedge (2 wedges for 4 servings)": the step's own amount,
		// a few words back, already grows with the size, so the note goes.
		if amountSaidBefore(before, phrase) {
			text = before + after
			continue
		}
		if measuredNote(phrase) {
			continue
		}
		// "10-12 meatballs (20-24 for 4)", "8-10 1-inch meatballs (16-20
		// meatballs for 4 servings)": a count for the bigger box.
		if swapped, ok := swapCount(before, phrase); ok {
			text = swapped + after
			continue
		}
		// "(2 tsp water and 1½ tsp salt for 4 servings)"
		if placed, ok := placeAmounts(before, phrase, n); ok {
			text = placed + after
			continue
		}
		// "half the beans (all for 4 servings)"
		if lower == "all" || lower == "use all" {
			// "half the curry powder (all for 4 servings)": the mention reads
			// it (allNote).
			continue
		}
		if useAllNote(phrase) {
			continue
		}
		if swapped, ok := swapPhrase(before, phrase); ok {
			text = swapped + after
			continue
		}
		text = before + " (" + phrase + ")" + after
	}
	return text
}

// quantityWords are the words a note changes for the bigger box: counts,
// sizes, shares.
var quantityWords = map[string]bool{
	"one": true, "two": true, "three": true, "four": true, "five": true, "six": true, "eight": true, "ten": true,
	"a": false, "small": true, "medium": true, "large": true, "half": true, "whole": true, "remaining": true,
	"all": true, "one-quarter": true, "one-third": true, "quarter": true, "both": true, "another": true,
}

var cookware = map[string]bool{"pan": true, "pot": true, "skillet": true, "saucepan": true, "wok": true, "sheet": true, "dish": true, "bowl": true}

// fillerWords may go when a note's words replace them: "one-quarter of the
// onion" → "half the onion".
var fillerWords = map[string]bool{"the": true, "of": true}

// swapPhrase puts a note's phrase in place of the words before it that it
// stands for, matching from the last word back: "two patties" + "four
// patties", "a medium pot" + "large pot", "top position" + "top and middle
// positions", "one-quarter of the onion" + "half the onion", "one lime
// wedge" + "two wedges".
func swapPhrase(before, phrase string) (string, bool) {
	// Only the note's own line: words are joined back with single spaces.
	cut := strings.LastIndex(before, "\n") + 1
	swapped, ok := swapPhraseLine(before[cut:], phrase)
	return before[:cut] + swapped, ok
}

func swapPhraseLine(before, phrase string) (string, bool) {
	trimmed := strings.TrimRight(before, " ")
	words := strings.Fields(trimmed)
	note := strings.Fields(phrase)
	if len(words) == 0 || len(note) == 0 {
		return before, false
	}
	same := func(a, b string) bool {
		a, b = strings.ToLower(strings.Trim(a, ",;:")), strings.ToLower(b)
		return a == b || singularize(a) == singularize(b)
	}
	// The note's last word is the thing: it must end the text before it. A
	// pan for a pot is the same thing, bigger.
	lastText, lastNote := strings.ToLower(words[len(words)-1]), strings.ToLower(note[len(note)-1])
	if !same(lastText, lastNote) && !(cookware[lastText] && cookware[lastNote]) {
		return before, false
	}
	if strings.ContainsAny(words[len(words)-1], ",;:") {
		return before, false
	}
	out := make([]string, len(words))
	copy(out, words)
	out[len(out)-1] = note[len(note)-1]
	w := len(words) - 2
	k := len(note) - 2
	// Pair the note's words with the text's, from the end.
	for k >= 0 && w >= 0 {
		nw, tw := strings.ToLower(note[k]), strings.ToLower(words[w])
		switch {
		case same(tw, nw):
			out[w] = matchCase(note[k], words[w])
			k--
			w--
		case quantityWords[nw] && quantityWords[tw]:
			out[w] = matchCase(note[k], words[w])
			k--
			w--
		case quantityWords[nw] && !quantityWords[tw] && w >= 1 && quantityWords[strings.ToLower(words[w-1])] && !fillerWords[tw]:
			// "one lime wedge" + "two wedges": "lime" stays.
			w--
		default:
			goto rest
		}
	}
rest:
	if k >= 0 {
		// The note's leading words take the place of the text's shares and
		// fillers before them ("one-quarter of the" → "half the").
		end := w + 1
		for w >= 0 {
			tw := strings.ToLower(strings.Trim(words[w], ","))
			inNote := false
			for _, nw := range note[:k+1] {
				if strings.EqualFold(nw, tw) {
					inNote = true
				}
			}
			_, isUnit := unitCodes[tw]
			amountWord := isUnit || isNumberWord(tw) || strings.ContainsAny(tw, "½¼¾⅓⅔⅛")
			if (quantityWords[tw] || fillerWords[tw] || inNote || amountWord) && !strings.ContainsAny(words[w], ",;:") {
				w--
				continue
			}
			break
		}
		if w+1 == end && k == len(note)-2 && !allQuantity(note[:k+1]) {
			// Nothing of the text's to replace, and the note's words aren't
			// all sizes or counts to put in front.
			return before, false
		}
		head := append([]string{}, out[:w+1]...)
		head = append(head, note[:k+1]...)
		out = append(head, out[end:]...)
	}
	return strings.Join(out, " ") + before[len(trimmed):], true
}

// countNoteRe is a count note: "20-24", "16-20 meatballs", "12 balls".
var countNoteRe = regexp.MustCompile(`^(\d+(?:\s*[-–]\s*\d+)?)(?:\s+([A-Za-z]+))?$`)

// countBeforeRe finds a count in the words before a note: a number or range
// with a space after it, never "1-inch".
var countBeforeRe = regexp.MustCompile(`(?:^|\s)(\d+(?:[-–]\d+)?)(?:\s|$)`)

// measuredNote reports whether a note is one amount in a measuring unit
// ("2 Tbsp", "7-10 minutes"), which the mention or boxNotes reads.
func measuredNote(phrase string) bool {
	m := noteAmountRe.FindStringSubmatch(phrase)
	if m == nil {
		return false
	}
	if c := countNoteRe.FindStringSubmatch(phrase); c != nil {
		_, isUnit := unitCodes[strings.ToLower(c[2])]
		return isUnit || durationRe.MatchString(phrase)
	}
	return true
}

// swapCount puts a count note's number in place of the count the sentence
// gave: "Form into 10-12 meatballs" + "20-24" → "Form into 20-24 meatballs".
func swapCount(before, phrase string) (string, bool) {
	c := countNoteRe.FindStringSubmatch(strings.TrimSpace(phrase))
	if c == nil {
		return before, false
	}
	if _, isUnit := unitCodes[strings.ToLower(c[2])]; isUnit {
		return before, false
	}
	sentenceStart := strings.LastIndexAny(before, ".!?\n") + 1
	all := countBeforeRe.FindAllStringSubmatchIndex(before[sentenceStart:], -1)
	if len(all) == 0 {
		return before, false
	}
	last := all[len(all)-1]
	from, to := sentenceStart+last[2], sentenceStart+last[3]
	rest := strings.Fields(before[to:])
	if c[2] != "" && !slicesContainsFold(rest, c[2]) {
		return before, false
	}
	if len(rest) > 3 {
		return before, false
	}
	count := strings.ReplaceAll(strings.ReplaceAll(c[1], " ", ""), "–", "-")
	return before[:from] + count + before[to:], true
}

func slicesContainsFold(words []string, w string) bool {
	for _, x := range words {
		if strings.EqualFold(strings.Trim(x, ",;:"), w) || strings.EqualFold(singularize(strings.Trim(x, ",;:")), singularize(w)) {
			return true
		}
	}
	return false
}

func allQuantity(words []string) bool {
	for _, w := range words {
		if !quantityWords[strings.ToLower(w)] {
			return false
		}
	}
	return true
}

// joinAround joins the text either side of a removed note.
func joinAround(before, after string) string {
	before = strings.TrimRight(before, " \t")
	if after == "" || strings.HasPrefix(after, "\n") {
		return before + after
	}
	if before == "" || strings.HasSuffix(before, "\n") {
		return before + strings.TrimLeft(after, " \t")
	}
	if strings.HasPrefix(after, " ") || strings.IndexAny(after[:1], ".,;:!?)") == 0 {
		return before + after
	}
	return before + " " + after
}

func upperFirst(s string) string {
	r := []rune(s)
	if len(r) == 0 {
		return s
	}
	r[0] = unicode.ToUpper(r[0])
	return string(r)
}

// beforeNameRe is an amount at the very end of a step's text, right before
// an ingredient's name.
func beforeNameRe(unit string) *regexp.Regexp {
	unit = strings.TrimSuffix(strings.ToLower(unit), "s")
	return regexp.MustCompile(`(?i)(` + noteNumber + `)(\s*` + regexp.QuoteMeta(unit) + `s?\s+)$`)
}

// swapBeforeName puts amount in place of the amount the step wrote right
// before the last ingredient name in segments ("1 tsp " before "thyme"),
// when the name was shown without one of its own. It reports whether it did.
func swapBeforeName(segments []Segment, amount, unit string) bool {
	j := len(segments) - 1
	if j < 0 || segments[j].Kind != SegmentIngredient {
		return false
	}
	// The name carries the card's amount: "1 tsp thyme".
	if seg := segments[j]; seg.Amount != nil && strings.HasPrefix(seg.Text, seg.Amount.Text()+" ") {
		m, used, ok := statedAmount([]rune(amount + " " + unit + " "))
		if !ok || used == 0 || m.Unit != seg.Amount.Unit {
			return false
		}
		rest := strings.TrimPrefix(seg.Text, seg.Amount.Text())
		segments[j].Amount = &m
		segments[j].Part = true
		segments[j].Text = m.Text() + rest
		return true
	}
	if j < 1 || segments[j-1].Kind != SegmentText {
		return false
	}
	prev := segments[j-1].Text
	loc := beforeNameRe(unit).FindStringSubmatchIndex(prev)
	if loc == nil {
		return swapMeasureBeforeName(segments, j-1, amount, unit)
	}
	segments[j-1].Text = prev[:loc[2]] + amount + prev[loc[3]:]
	return true
}

// measureUnitWords are the measures a card's note can swap for another:
// "3 TBSP reserved bean liquid (⅓ cup for 4 servings)".
const measureUnitWords = `tsp|teaspoons?|tbsp|tablespoons?|cups?|oz|ounces?|ml|g|lbs?|pounds?`

var (
	measureUnitRe = regexp.MustCompile(`(?i)^(?:` + measureUnitWords + `)$`)
	// An amount, then at most two describing words, at the very end of the
	// text before a name: "3 TBSP reserved ".
	measureBeforeNameRe = regexp.MustCompile(`(?i)(?:^|\s)(` + noteNumber + `\s*(?:` + measureUnitWords + `))(\s+(?:[a-z]+\s+){0,2})$`)
)

// swapMeasureBeforeName is swapBeforeName for a note in another measure
// than the step's own, or with a word between the amount and the name: "Add
// 3 TBSP reserved bean liquid (⅓ cup for 4 servings)" reads "Add ⅓ cup
// reserved bean liquid" at 4 (proofread fix list, item 3). Both must be
// measures, so a count or a "1 can" never turns into a cup.
func swapMeasureBeforeName(segments []Segment, at int, amount, unit string) bool {
	if !measureUnitRe.MatchString(unit) {
		return false
	}
	prev := segments[at].Text
	loc := measureBeforeNameRe.FindStringSubmatchIndex(prev)
	if loc == nil {
		return false
	}
	if q, err := ingredients.ParseQuantity(strings.ReplaceAll(amount, "\u2044", "/")); err == nil &&
		q.Cmp(ingredients.NewQuantity(1, 1)) > 0 && countedUnitWords[strings.ToLower(unit)] {
		unit += "s"
	}
	segments[at].Text = prev[:loc[2]] + amount + " " + unit + prev[loc[3]:]
	return true
}

var weUsedPairRe = regexp.MustCompile(`(?i)\(we used ([^;()]+?);\s*([^;()]+?)` + forServings + `\)`)

// weUsedWords settles "(we used half the packet; whole packet for 4)", a
// note with no amounts the mention can read: each size keeps its own words.
func weUsedWords(text string, servings, base int) string {
	return weUsedPairRe.ReplaceAllStringFunc(text, func(m string) string {
		p := weUsedPairRe.FindStringSubmatch(m)
		if strings.ContainsAny(p[1]+p[2], "0123456789½¼¾⅓⅔⅛") {
			return m
		}
		n, _ := strconv.Atoi(p[3])
		if n > 0 && noteSizeCloser(servings, base, n) {
			return "(we used " + strings.TrimSpace(p[2]) + ")"
		}
		return "(we used " + strings.TrimSpace(p[1]) + ")"
	})
}

// toCardSize marks the amounts a note gives for size n of the step's
// ingredients ("zest 2 limes", "Use 2 Tbsp butter") as that size's own
// ("2 limes (2 for 4 servings)"), so the step's scaling reads them for size
// n instead of growing them again.
func toCardSize(content string, n, base int, forms []string) string {
	if base <= 0 || n <= 0 || n == base || len(forms) == 0 {
		return content
	}
	type hit struct {
		at     int
		amount string
		from   int
		count  *Measure
	}
	var hits []hit
	lower := strings.ToLower(content)
	seen := map[int]bool{}
	for _, form := range forms {
		re := regexp.MustCompile(`\b` + regexp.QuoteMeta(strings.ToLower(form)) + `\b`)
		for _, loc := range re.FindAllStringIndex(lower, -1) {
			if seen[loc[1]] || strings.HasPrefix(content[loc[1]:], " (") {
				continue
			}
			head := []rune(content[:loc[0]])
			m, length, ok := statedAmount(head)
			if !ok || length == 0 {
				continue
			}
			seen[loc[1]] = true
			h := hit{at: loc[1], amount: strings.TrimSpace(string(head[len(head)-length:])), from: len(string(head[:len(head)-length]))}
			if m.Unit == "" {
				// A count ("zest 2 limes") grows from the card's size
				// whatever a note says, so it's written at that size.
				m.Quantity = m.Quantity.MulRat(big.NewRat(int64(base), int64(n)))
				h.count = &m
			}
			hits = append(hits, h)
		}
	}
	for i := 0; i < len(hits); i++ {
		for j := i + 1; j < len(hits); j++ {
			if hits[j].at > hits[i].at {
				hits[i], hits[j] = hits[j], hits[i]
			}
		}
	}
	for _, h := range hits {
		if h.count != nil {
			content = content[:h.from] + h.count.Quantity.Format() + content[h.from+len(h.amount):]
			continue
		}
		content = content[:h.at] + " (" + h.amount + " for " + strconv.Itoa(n) + " servings)" + content[h.at:]
	}
	return content
}

var (
	weUsedSplitRe = regexp.MustCompile(`(?i)^we used ([^;]+);\s*(.+)$`)
	halfTheEndRe  = regexp.MustCompile(`(?i)\bhalf (?:of )?the ([A-Za-z][A-Za-z -]{0,30})$`)
	halfTheTailRe = regexp.MustCompile(`(?i)\bhalf (?:of )?the $`)
)

// settleWordNote settles a note with no single amount left in the text by
// the time boxNotes sees it ("(all for 4 servings)", "(we used ⅛ tsp; ¼ tsp
// for 4)", "(use all the chili flakes and 2 tsp oil for 4 servings)"): for
// the card's size it goes, keeping what the card used; for the note's size
// "half the" becomes "all the", or the note's words stay without "for 4".
func settleWordNote(prefix, rest, inner string, useNote bool, earlierHalf func() bool) string {
	if m := weUsedSplitRe.FindStringSubmatch(inner); m != nil {
		used := strings.TrimSpace(m[1])
		if useNote {
			used = strings.TrimSpace(m[2])
		}
		return prefix + " (we used " + used + ")" + rest
	}
	if !useNote {
		return prefix + rest
	}
	if strings.EqualFold(inner, "all") {
		if loc := halfTheEndRe.FindStringSubmatchIndex(prefix); loc != nil {
			return prefix[:loc[0]] + "all the " + prefix[loc[2]:] + rest
		}
		if strings.TrimSpace(prefix) == "" && earlierHalf != nil && earlierHalf() {
			return prefix + rest
		}
	}
	return prefix + " (" + inner + ")" + rest
}

// halfBeforeName turns "half the " right before the last ingredient name in
// segments into "all the ", for the note's size. It reports whether it did.
func halfBeforeName(segments []Segment) bool {
	j := len(segments) - 1
	if j < 1 || segments[j].Kind != SegmentIngredient || segments[j-1].Kind != SegmentText {
		return false
	}
	prev := segments[j-1].Text
	loc := halfTheTailRe.FindStringIndex(prev)
	if loc == nil {
		return false
	}
	segments[j-1].Text = prev[:loc[0]] + "all the "
	return true
}

var useAllSpanRe = regexp.MustCompile(`(?i)\s*\(use all (?:of )?the [^()]*?` + forServings + `\)`)

// dropUseAllNotes settles "(use all the … for 4 servings)" notes in a
// rendered step's segments, for the note's size: each name the note names
// that read "half the" earlier in its sentence now reads "all the", and the
// note goes; when one can't be, the note stays without "for 4 servings".
func dropUseAllNotes(segments []Segment) []Segment {
	var joined strings.Builder
	for _, seg := range segments {
		joined.WriteString(seg.Text)
	}
	text := joined.String()
	locs := useAllSpanRe.FindAllStringIndex(text, -1)
	for j := len(locs) - 1; j >= 0; j-- {
		from, to := locs[j][0], locs[j][1]
		note := strings.ToLower(text[from:to])
		sentence := strings.LastIndexAny(text[:from], ".!?\n") + 1
		all := true
		pos := 0
		for k, seg := range segments {
			start := pos
			pos += len(seg.Text)
			if start < sentence || start >= from || seg.Kind != SegmentIngredient || k == 0 || segments[k-1].Kind != SegmentText {
				continue
			}
			loc := halfTheTailRe.FindStringIndex(segments[k-1].Text)
			if loc == nil {
				continue
			}
			named := false
			for _, w := range strings.Fields(strings.ToLower(seg.Text)) {
				if len(w) > 3 && strings.Contains(note, w) {
					named = true
				}
			}
			if !named {
				all = false
				continue
			}
			segments[k-1].Text = segments[k-1].Text[:loc[0]] + "all the "
		}
		// "all the" is shorter than "half the": find the note again.
		text = joinSegments(segments)
		locs = useAllSpanRe.FindAllStringIndex(text, -1)
		from, to = locs[j][0], locs[j][1]
		if all {
			segments = removeSpan(segments, from, to)
			continue
		}
		// "(use all the curry powder and 2 Tbsp water for 4 servings)" →
		// "(use all the curry powder and 2 Tbsp water)"
		if m := regexp.MustCompile(forServings + `\)$`).FindStringIndex(text[from:to]); m != nil {
			segments = removeSpan(segments, from+m[0], to-1)
		}
	}
	return segments
}

// removeSpan removes bytes [from, to) of the segments' joined text: text
// segments are cut, and ingredient segments inside the span go.
func removeSpan(segments []Segment, from, to int) []Segment {
	out := segments[:0:0]
	pos := 0
	for _, seg := range segments {
		start, end := pos, pos+len(seg.Text)
		pos = end
		switch {
		case end <= from || start >= to:
			out = append(out, seg)
		case seg.Kind != SegmentText:
			// A name inside the note.
		default:
			cutFrom, cutTo := max(from, start)-start, min(to, end)-start
			seg.Text = seg.Text[:cutFrom] + seg.Text[cutTo:]
			if seg.Text != "" {
				out = append(out, seg)
			}
		}
	}
	return out
}

// useAllAmounts gives each measured amount in a "(use all the beans and 4
// cups water for 4 servings)" note its own note after the line it measures,
// for the note's size; the names in it read the rest (useAllFor).
func useAllAmounts(text string, servings, base int) string {
	locs := useAllSpanRe.FindAllStringSubmatchIndex(text, -1)
	for j := len(locs) - 1; j >= 0; j-- {
		loc := locs[j]
		n, _ := strconv.Atoi(text[loc[2]:loc[3]])
		if n <= 0 || !noteSizeCloser(servings, base, n) {
			continue
		}
		note := text[loc[0]:loc[1]]
		open := strings.Index(note, "(")
		inner := note[open+1:]
		inner = inner[:strings.LastIndex(strings.ToLower(inner), " for ")]
		before := text[:loc[0]]
		for _, item := range noteListSplitRe.Split(inner, -1) {
			amount, name, ok := noteItem(strings.TrimSpace(item))
			if !ok {
				continue
			}
			if placed, ok := placeAmounts(before, amount+" "+name, n); ok {
				before = placed
			}
		}
		text = before + text[loc[0]:]
	}
	return text
}

func joinSegments(segments []Segment) string {
	var b strings.Builder
	for _, seg := range segments {
		b.WriteString(seg.Text)
	}
	return b.String()
}

// amountSaidBefore reports whether a note's "2 tsp" or "2 wedges" repeats,
// for the bigger box, an amount in the same unit that the clause before it
// already gives more than a name's length back (right after the name, the
// mention reads the note itself: "1 Tbsp butter (2 Tbsp for 4 servings)").
func amountSaidBefore(before, phrase string) bool {
	m := noteUnitRe.FindStringSubmatch(phrase)
	if m == nil {
		return false
	}
	unit := strings.TrimSuffix(strings.ToLower(m[1]), "s")
	clause := before
	if i := strings.LastIndexAny(clause, ".;!?•\n("); i >= 0 {
		clause = clause[i+1:]
	}
	words := strings.Fields(clause)
	for i := len(words) - 1; i > 0; i-- {
		w := strings.TrimSuffix(strings.ToLower(strings.Trim(words[i], ",")), "s")
		if w != unit && !(unit == "wedge" && w == "wedge") {
			continue
		}
		// The unit after a number: "1 tsp", "1 lime wedge".
		for j := i - 1; j >= 0 && j >= i-2; j-- {
			if noteLeadNumberRe.MatchString(words[j]) {
				return len(words)-1-i >= 2 || unit == "wedge"
			}
		}
	}
	return false
}

var (
	noteUnitRe       = regexp.MustCompile(`(?i)^` + noteNumber + `\s*(tsp|tbsp|teaspoons?|tablespoons?|cups?|oz|wedges?)$`)
	noteLeadNumberRe = regexp.MustCompile(`^[\d½¼¾⅓⅔⅛]`)
)
