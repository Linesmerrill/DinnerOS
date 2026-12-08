package main

import "testing"

func TestPluralOfACountName(t *testing.T) {
	for in, want := range map[string]string{
		"Lime": "Limes", "Tomato": "Tomatoes", "Red Onion": "Red Onions", "Shallot": "Shallots",
		"Scallions": "Scallions", "Long Green Pepper": "Long Green Peppers", "Cherry": "Cherries",
	} {
		if got := plural(in); got != want {
			t.Errorf("plural(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestStemMatchesSingularAndPlural(t *testing.T) {
	for _, pair := range [][2]string{{"potatoes", "potato"}, {"pitas", "pita"}, {"cherries", "cherry"}, {"onions", "onion"}} {
		if stem(pair[0]) != stem(pair[1]) {
			t.Errorf("stem(%q) = %q, stem(%q) = %q", pair[0], stem(pair[0]), pair[1], stem(pair[1]))
		}
	}
}

func TestPackagedFoodNeedsAPackageWord(t *testing.T) {
	if hasNoun("Red Pepper Jam", packetNouns) == "" {
		t.Error("Red Pepper Jam should need a packet")
	}
	if hasNoun("Red Onion", packetNouns) != "" || hasNoun("Red Onion", bagNouns) != "" {
		t.Error("Red Onion is a count, not a package")
	}
}

func TestOptionalSentencesAreSkipped(t *testing.T) {
	if !optionalSentence("if you chose to swap in pork, cook it the same way.") {
		t.Error("a swap note should be skipped")
	}
	if optionalSentence("add pork and sear until browned.") {
		t.Error("a plain step should be checked")
	}
}
