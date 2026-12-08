package recipes

import (
	"regexp"
	"strings"
)

// Meal-kit cards tell the cook the box held more than the step uses: "(we
// sent more)", "(Be sure to measure the turmeric—we sent more!)". Nobody sent
// anything to a home cook, so the note goes when a step is shown (Hark's
// build 136 review). Stored recipes are never changed.
var (
	// kitSentRe is the meal kit speaking about what it packed.
	kitSentRe = regexp.MustCompile(`(?i)\b(?:we|we['’]ve|we\s+have)\s+(?:sent|send|included|include|packed|given\s+you)\b|\byou['’]ll\s+(?:have|get)\s+(?:extra|leftovers?|more)\b|\byou\s+will\s+(?:have|get)\s+(?:extra|leftovers?|more)\b`)
	// kitNoteRe is one parenthetical holding that wording, with the space before it.
	kitNoteRe = regexp.MustCompile(`[ \t]*\(([^()]*)\)`)
	// kitClauseSplitRe splits a note into its clauses.
	kitClauseSplitRe = regexp.MustCompile(`\s*(?:[—–;]|\s-\s)\s*`)
	// measureTipRe is the "be sure to measure" half that only makes sense
	// beside "we sent more".
	measureTipRe   = regexp.MustCompile(`(?i)^(?:tip:\s*)?(?:be\s+sure\s+to|make\s+sure\s+to|remember\s+to)\s+measure\b`)
	kitLineStartRe = regexp.MustCompile(`(?m)^[ \t]+`)
)

// HasKitSentWording reports whether text says what a meal kit sent.
func HasKitSentWording(text string) bool { return kitSentRe.MatchString(text) }

// dropKitNotes removes "(we sent more)" and the like from a step. A note
// with something else useful keeps that part: "(2 tsp for 4 servings— we
// sent more)" reads "(2 tsp for 4 servings)", and "(we sent more; save the
// rest for another use)" reads "(save the rest for another use)".
func dropKitNotes(s string) string {
	if !kitSentRe.MatchString(s) {
		return s
	}
	s = kitNoteRe.ReplaceAllStringFunc(s, func(m string) string {
		open := strings.Index(m, "(")
		inner := m[open+1 : len(m)-1]
		if !kitSentRe.MatchString(inner) {
			return m
		}
		var keep []string
		for _, clause := range kitClauseSplitRe.Split(inner, -1) {
			clause = strings.TrimSpace(strings.TrimRight(strings.TrimSpace(clause), ".!"))
			if clause == "" || kitSentRe.MatchString(clause) || measureTipRe.MatchString(clause) {
				continue
			}
			keep = append(keep, clause)
		}
		if len(keep) == 0 {
			return ""
		}
		return m[:open] + "(" + strings.Join(keep, "; ") + ")"
	})
	return kitLineStartRe.ReplaceAllString(strings.TrimSpace(s), "")
}
