package ingredients

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

// properWords keep their capital inside a sentence: they name a place or a
// people ("Greek yogurt", "Dijon mustard").
var properWords = map[string]bool{
	"american": true, "asian": true, "cajun": true, "chinese": true, "dijon": true,
	"english": true, "french": true, "greek": true, "indian": true, "italian": true, "jamaican": true,
	"japanese": true, "kalamata": true, "korean": true, "mexican": true, "parmigiano": true, "reggiano": true,
	"spanish": true, "swiss": true, "thai": true, "vietnamese": true, "worcestershire": true,
}

// InSentence is an ingredient's display name as it reads inside a sentence:
// "Sour Cream" is "sour cream", while "Greek Yogurt" is "Greek yogurt" and an
// all-capitals word ("BBQ") or a brand's inner capital ("McCormick") stays.
func InSentence(name string) string {
	words := strings.Fields(name)
	for i, w := range words {
		first, size := utf8.DecodeRuneInString(w)
		rest := w[size:]
		if !unicode.IsUpper(first) || properWords[strings.ToLower(w)] || strings.ToLower(rest) != rest {
			continue
		}
		words[i] = string(unicode.ToLower(first)) + rest
	}
	return strings.Join(words, " ")
}
