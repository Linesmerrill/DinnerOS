package recipes

import (
	"regexp"
	"strings"
)

// A step that heats oil in a pan names its time's timer "Heat Pan" when the
// card gives one ("…over medium heat until shimmering, 2 minutes."). A step
// with no time gets none added: the card's words stand (Hark's Dec 7 2026
// review; ", 5 minutes" used to follow the heat in 460 steps).

const heatPanSubject = "Heat Pan"

var (
	heatStartRe = regexp.MustCompile(`(?i)^\s*(?:in an? [^,]{1,40},\s*)?heat\s`)
	panFatRe    = regexp.MustCompile(`(?i)\b(?:oil|butter|ghee)\b`)
	panWordRe   = regexp.MustCompile(`(?i)\b(?:pan|skillet|pot|wok|saucepan)\b`)
)

// heatsPan reports whether a sentence heats fat in a pan: it starts with
// "Heat" (or "In a large pan, heat") and names both. A pot of water or the
// oven isn't a pan heating.
func heatsPan(sentence string) bool {
	return heatStartRe.MatchString(sentence) && panFatRe.MatchString(sentence) && panWordRe.MatchString(sentence) &&
		!strings.Contains(strings.ToLower(sentence), "water")
}
