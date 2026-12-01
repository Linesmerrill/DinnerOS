package cuisine

import (
	"slices"
	"strings"
	"testing"
)

// referenceGuess is Guess as it was before its phrases were prepared once
// (the prep checklist speed fix). It normalized every phrase on every call;
// the answers must not change.
func referenceGuess(name string, tags []string) []string {
	find := func(text, phrase string) int {
		phrase = strings.TrimSpace(words(phrase))
		best := -1
		for _, form := range []string{phrase, phrase + "s", phrase + "es"} {
			if i := strings.Index(text, " "+form+" "); i >= 0 && (best < 0 || i < best) {
				best = i
			}
		}
		return best
	}
	earliest := func(text string, keys map[string]string) string {
		best, bestAt, bestLen := "", -1, 0
		for key, c := range keys {
			at := find(text, key)
			if at < 0 {
				continue
			}
			if bestAt < 0 || at < bestAt || at == bestAt && (len(key) > bestLen || len(key) == bestLen && c < best) {
				best, bestAt, bestLen = c, at, len(key)
			}
		}
		return best
	}
	for _, t := range tags {
		if c := Canonical(t); IsStandard(c) {
			return []string{c}
		}
	}
	text := words(name)
	for _, phrase := range notCuisines {
		text = strings.ReplaceAll(text, " "+strings.TrimSpace(words(phrase))+" ", " ")
	}
	if c := earliest(text, nameKeys); c != "" {
		return []string{c}
	}
	dishes := map[string]string{}
	for c, list := range dishCuisines {
		for _, d := range list {
			dishes[d] = c
		}
	}
	if c := earliest(text, dishes); c != "" {
		return []string{c}
	}
	for _, t := range tags {
		if c := earliest(words(t), dishes); c != "" {
			return []string{c}
		}
	}
	return nil
}

func TestGuessMatchesReference(t *testing.T) {
	var phrases []string
	for key := range nameKeys {
		phrases = append(phrases, key)
	}
	for _, list := range dishCuisines {
		phrases = append(phrases, list...)
	}
	phrases = append(phrases, notCuisines...)
	slices.Sort(phrases)
	var names []string
	for i, p := range phrases {
		q := phrases[(i*7+3)%len(phrases)]
		names = append(names, strings.ToUpper(p)+"s", q+" & "+p+"es with Rice")
	}
	names = append(names, "Thai-Tagged Dinner", "French Fries & Burgers", "Pacific Cod Tacos", "Pad See Ew", "Tex-Mex Chili",
		"Crème Brûlée", "Mom’s Pho", "", "Plain Dinner")
	for _, name := range names {
		for _, tags := range [][]string{nil, {"taco night", "Spicy"}} {
			if got, want := Guess(name, tags), referenceGuess(name, tags); !slices.Equal(got, want) {
				t.Errorf("Guess(%q, %q) = %q, want %q", name, tags, got, want)
			}
		}
	}
}
