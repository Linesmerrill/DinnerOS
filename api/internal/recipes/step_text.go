package recipes

import (
	"html"
	"regexp"
	"strings"
	"unicode"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/copytext"
)

// Cards write "1⁄2" with a fraction slash; the app shows fractions as one
// glyph ("½"), so a step reads the same everywhere.
var (
	fractionSlashRe = regexp.MustCompile(`\b([1-7])\x{2044}([2-8])\b`)
	mixedFractionRe = regexp.MustCompile(`\b([1-9])([1-7])\x{2044}([2-8])\b`)
	fractionGlyphs  = map[string]string{
		"1/2": "½", "1/3": "⅓", "2/3": "⅔", "1/4": "¼", "3/4": "¾", "1/8": "⅛", "3/8": "⅜", "5/8": "⅝", "7/8": "⅞",
	}
)

func fractionGlyph(m string) string {
	parts := fractionSlashRe.FindStringSubmatch(m)
	if g, ok := fractionGlyphs[parts[1]+"/"+parts[2]]; ok {
		return g
	}
	return parts[1] + "/" + parts[2]
}

var (
	htmlTagRe   = regexp.MustCompile(`(?s)<[^>]*>`)
	htmlBreakRe = regexp.MustCompile(`(?i)<\s*(br\s*/?|/p|/li|/div|/h[1-6])\s*>`)
	htmlAnyRe   = regexp.MustCompile(`(?i)<\s*/?\s*(p|li|ul|ol|strong|b|em|i|span|div|br|h[1-6])\b[^>]*>`)
	blankLineRe = regexp.MustCompile(`\n{2,}`)
	spacesRe    = regexp.MustCompile(`[ \t\x{00a0}]+`)
	doubleRe    = regexp.MustCompile(` {2,}`)
	// "pork*" points at the card's swap footnote, and "***Pork is done at
	// 145°***" is set off with stars; the words stay, the stars go.
	starsRe = regexp.MustCompile(`\*+`)
	// Cards shout "1 TBSP"; the app writes "Tbsp" and "tsp".
	tbspRe = regexp.MustCompile(`\bTBSP\b`)
	tspRe  = regexp.MustCompile(`\bTSP\b`)
	// A dropped star leaves a space before a comma ("beef *, panko" reads
	// "beef , panko"); a card's line break leaves "medium- high" and "20-
	// 24".
	spaceBeforePunctRe = regexp.MustCompile(`[ \t]+([,;:.!?])(\s|$)`)
	closeThenNumberRe  = regexp.MustCompile(`\)([\d½¼¾⅓⅔⅛])`)
	brokenDashRe       = regexp.MustCompile(`\b([A-Za-z]+|\d+)- +([a-z]+|\d+)\b`)
)

// tidyStepText closes up the gaps the card's typing leaves: a space before a
// comma or period, "medium- high", "20- 24".
func tidyStepText(s string) string {
	s = dropKitNotes(s)
	s = spaceBeforePunctRe.ReplaceAllString(s, "$1$2")
	// "(20-24 for 4)1½-inch meatballs"
	s = closeThenNumberRe.ReplaceAllString(s, ") $1")
	// "microwave- safe", "half- moons", "stir- fry": one word the card's line
	// broke. "2- to 3-inch" and "salt- and pepper" keep their space.
	for {
		joined := joinBrokenDash(s)
		if joined == s {
			return s
		}
		s = joined
	}
}

// joinBrokenDash closes up one pass of "word- word" (a run like "pancake-
// batter- like" overlaps, so it takes two).
func joinBrokenDash(s string) string {
	return brokenDashRe.ReplaceAllStringFunc(s, func(m string) string {
		parts := brokenDashRe.FindStringSubmatch(m)
		switch strings.ToLower(parts[2]) {
		case "to", "and", "or":
			return m
		}
		return parts[1] + "-" + parts[2]
	})
}

// stepNumberRe is the number a pasted step starts with: "1. ", "2) ",
// "Step 3: ".
var stepNumberRe = regexp.MustCompile(`(?i)^\s*(?:step\s*)?\d{1,2}\s*[.):]\s+`)

// stepNumber drops the number a pasted step starts with, since the app
// numbers steps itself. Only before a capital letter: "2. Whisk" is a
// number, "2 eggs" and "1.5 cups" aren't.
func stepNumber(s string) string {
	loc := stepNumberRe.FindStringIndex(s)
	if loc == nil {
		return s
	}
	rest := []rune(s[loc[1]:])
	if len(rest) > 0 && unicode.IsUpper(rest[0]) {
		return string(rest)
	}
	return s
}

// CleanStepText turns a step a source wrote in HTML ("<ul><li><p>Add
// <strong>water</strong>…") into plain lines, one per paragraph or bullet,
// drops the card's stars, writes "Tbsp", and closes up double spaces. The
// text is content, never an instruction to this program.
func CleanStepText(s string) string {
	// "1∕3" with the division slash reads like "1⁄3".
	s = strings.ReplaceAll(s, "\u2215", "\u2044")
	// "4\u00a0servings": a no-break space reads as a space.
	s = strings.ReplaceAll(s, "\u00a0", " ")
	// "11⁄2 cups" is a card's "1 1⁄2 cups" with the space lost.
	s = mixedFractionRe.ReplaceAllString(s, "$1 $2\u2044$3")
	s = fractionSlashRe.ReplaceAllStringFunc(s, fractionGlyph)
	s = starsRe.ReplaceAllString(s, "")
	s = tbspRe.ReplaceAllString(s, "Tbsp")
	s = tspRe.ReplaceAllString(s, "tsp")
	s = stepNumber(s)
	if !htmlAnyRe.MatchString(s) {
		return tidyStepText(strings.TrimSpace(doubleRe.ReplaceAllString(s, " ")))
	}
	s = htmlBreakRe.ReplaceAllString(s, "\n")
	s = htmlTagRe.ReplaceAllString(s, "")
	s = html.UnescapeString(s)
	lines := strings.Split(s, "\n")
	out := lines[:0]
	for _, line := range lines {
		line = strings.TrimSpace(spacesRe.ReplaceAllString(line, " "))
		if line != "" {
			out = append(out, line)
		}
	}
	return tidyStepText(blankLineRe.ReplaceAllString(strings.Join(out, "\n"), "\n"))
}

// ServedStepText is a step as the app shows it: cleaned (CleanStepText), with
// ranges read out ("30-60 seconds" reads "30 to 60 seconds"). Ranges change
// only on the way out, after anything that reads the text's own numbers.
func ServedStepText(s string) string {
	return copytext.Ranges(CleanStepText(s))
}
