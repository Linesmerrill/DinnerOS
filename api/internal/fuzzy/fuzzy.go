// Package fuzzy is the API's one search matcher, a port of the app's
// FuzzySearch (ios/DinnerOS/Core/FuzzySearch.swift) with the same rules, so a
// search typed in the app finds the same things whether the app or the API
// does the matching (decision 774).
//
// It ignores case, accents and punctuation ("Liège" finds "liege",
// "shepherds" finds "Shepherd's", "lemon herb" finds "Lemon-Herb"). Query
// words match in any order, as whole words, prefixes or parts of words, with
// a typo allowed: none for words under 4 letters, 1 for 4 to 7, 2 for 8 or
// more. Every query word must match the name or one of the other fields
// (ingredients, cuisine, tags); items whose name matches every word rank
// first, then by score, then in their original order.
package fuzzy

import (
	"slices"
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// Scores one query word earns against one item word (Score).
const (
	ScoreExact  = 4
	ScorePrefix = 3
	ScoreInside = 2
	ScoreTypo   = 1
	// nameBonus is added per query word found in the name, so any name
	// match outweighs any match elsewhere.
	nameBonus = 100
)

// folded maps letters that carry their accent in the letter itself, which
// NFKD does not split, to their plain form.
var folded = map[rune]rune{'ø': 'o', 'Ø': 'o', 'đ': 'd', 'Đ': 'd', 'ł': 'l', 'Ł': 'l', 'ħ': 'h', 'Ħ': 'h', 'ı': 'i'}

// Normalize lowercases text, folds accents and widths, drops apostrophes and
// turns other punctuation into spaces.
func Normalize(text string) string {
	var b strings.Builder
	b.Grow(len(text))
	for _, r := range norm.NFKD.String(text) {
		switch {
		case r == '\'' || r == '’' || r == '‘' || r == '`':
			continue
		case unicode.Is(unicode.Mn, r):
			continue // a combining accent, split off by NFKD
		}
		if f, ok := folded[r]; ok {
			r = f
		}
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			b.WriteRune(unicode.ToLower(r))
		} else {
			b.WriteByte(' ')
		}
	}
	return b.String()
}

// Tokens returns the words of text, normalized.
func Tokens(text string) []string { return strings.Fields(Normalize(text)) }

// QueryWords returns the distinct words of a query, sorted. A query with no
// words (empty, spaces, punctuation) matches everything.
func QueryWords(query string) []string {
	words := Tokens(query)
	slices.Sort(words)
	return slices.Compact(words)
}

// IsEmpty reports whether query has no words to match, so a list should be
// returned unfiltered in its usual order.
func IsEmpty(query string) bool { return len(Tokens(query)) == 0 }

// AllowedEdits is the number of typos allowed in a query word of length
// letters.
func AllowedEdits(length int) int {
	switch {
	case length < 4:
		return 0
	case length <= 7:
		return 1
	default:
		return 2
	}
}

// Score reports how well one query word matches one item word, both
// normalized: ScoreExact, ScorePrefix, ScoreInside (3+ letters inside the
// word), ScoreTypo, or 0 for no match.
func Score(word, token string) int {
	return scoreRunes(word, []rune(word), token, []rune(token))
}

func scoreRunes(word string, w []rune, token string, t []rune) int {
	switch {
	case token == word:
		return ScoreExact
	case strings.HasPrefix(token, word):
		return ScorePrefix
	case len(w) >= 3 && strings.Contains(token, word):
		return ScoreInside
	}
	allowed := AllowedEdits(len(w))
	if allowed == 0 {
		return 0
	}
	if d := len(t) - len(w); d <= allowed && d >= -allowed && EditDistance(w, t, allowed) <= allowed {
		return ScoreTypo
	}
	// A word still being typed, with a typo: "chik" for "chicken".
	if len(t) > len(w) && EditDistance(w, t[:len(w)], allowed) <= allowed {
		return ScoreTypo
	}
	return 0
}

// EditDistance is the optimal string alignment distance between a and b:
// Levenshtein, plus two swapped neighbouring letters counting as one typo
// ("toamto" for "tomato"), as the app counts them. It stops early with
// limit+1 once every path is over limit.
func EditDistance(a, b []rune, limit int) int {
	if len(a) == 0 {
		return len(b)
	}
	if len(b) == 0 {
		return len(a)
	}
	n := len(b) + 1
	rows := make([]int, 3*n)
	prev2, prev, cur := rows[:n], rows[n:2*n], rows[2*n:]
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(a); i++ {
		cur[0] = i
		rowMin := i
		for j := 1; j <= len(b); j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
			if i > 1 && j > 1 && a[i-1] == b[j-2] && a[i-2] == b[j-1] {
				cur[j] = min(cur[j], prev2[j-2]+1)
			}
			rowMin = min(rowMin, cur[j])
		}
		if rowMin > limit {
			return limit + 1
		}
		prev2, prev, cur = prev, cur, prev2
	}
	return prev[len(b)]
}

// Index holds items' words worked out once, so each search only compares
// words. Every distinct word is stored once and scored once per query word,
// which keeps a search over thousands of recipes to a few milliseconds. An
// Index is read-only once built and safe for concurrent searches.
type Index struct {
	vocab map[string]int32
	words []string
	runes [][]rune
	name  [][]int32
	other [][]int32
}

// NewIndex indexes n items: name(i) is item i's name, which ranks first;
// other(i) is everything else worth finding it by (ingredients, cuisine,
// tags, headline). other may be nil.
func NewIndex(n int, name func(i int) string, other func(i int) []string) *Index {
	x := &Index{vocab: map[string]int32{}, name: make([][]int32, n), other: make([][]int32, n)}
	for i := range n {
		x.name[i] = x.intern(x.name[i], name(i))
		if other != nil {
			for _, field := range other(i) {
				x.other[i] = x.intern(x.other[i], field)
			}
		}
	}
	return x
}

func (x *Index) intern(ids []int32, text string) []int32 {
	for _, tok := range Tokens(text) {
		id, ok := x.vocab[tok]
		if !ok {
			id = int32(len(x.words))
			x.vocab[tok] = id
			x.words = append(x.words, tok)
			x.runes = append(x.runes, []rune(tok))
		}
		if !slices.Contains(ids, id) {
			ids = append(ids, id)
		}
	}
	return ids
}

// Len is the number of items indexed.
func (x *Index) Len() int { return len(x.name) }

// Match is one item a search found.
type Match struct {
	// Index is the item's position as given to NewIndex.
	Index int
	// InName reports that every query word matched the name.
	InName bool
	// Score adds 100 plus the word score for each query word in the name,
	// and the word score for each found only elsewhere.
	Score int
}

// Search returns the items matching every word of query, best first: items
// whose name matches every word, then higher scores, then index order. A
// query with no words returns every item in index order.
func (x *Index) Search(query string) []Match {
	return x.SearchFunc(query, nil)
}

// SearchFunc is Search over the items keep allows (nil keeps all), so exact
// filters are applied without a second pass.
func (x *Index) SearchFunc(query string, keep func(i int) bool) []Match {
	words := QueryWords(query)
	out := make([]Match, 0)
	if len(words) == 0 {
		for i := range x.name {
			if keep == nil || keep(i) {
				out = append(out, Match{Index: i, InName: true})
			}
		}
		return out
	}
	// scores[w][v] is query word w against vocabulary word v.
	scores := make([][]int8, len(words))
	for wi, word := range words {
		w := []rune(word)
		row := make([]int8, len(x.words))
		for v, tok := range x.words {
			row[v] = int8(scoreRunes(word, w, tok, x.runes[v]))
		}
		scores[wi] = row
	}
	for i := range x.name {
		if keep != nil && !keep(i) {
			continue
		}
		m, ok := x.match(i, scores)
		if ok {
			out = append(out, m)
		}
	}
	slices.SortStableFunc(out, func(a, b Match) int {
		if a.InName != b.InName {
			if a.InName {
				return -1
			}
			return 1
		}
		return b.Score - a.Score
	})
	return out
}

func (x *Index) match(i int, scores [][]int8) (Match, bool) {
	m := Match{Index: i, InName: true}
	for _, row := range scores {
		best := bestOf(row, x.name[i])
		if best > 0 {
			m.Score += nameBonus + best
			continue
		}
		m.InName = false
		best = bestOf(row, x.other[i])
		if best == 0 {
			return Match{}, false
		}
		m.Score += best
	}
	return m, true
}

func bestOf(row []int8, ids []int32) int {
	best := int8(0)
	for _, id := range ids {
		best = max(best, row[id])
	}
	return int(best)
}

// Filter returns the items matching every word of query, best first, for a
// list small enough to index per request (a household's library or pantry).
// A query with no words returns items unchanged.
func Filter[T any](items []T, query string, name func(T) string, other func(T) []string) []T {
	if IsEmpty(query) {
		return items
	}
	var otherAt func(int) []string
	if other != nil {
		otherAt = func(i int) []string { return other(items[i]) }
	}
	x := NewIndex(len(items), func(i int) string { return name(items[i]) }, otherAt)
	matches := x.Search(query)
	out := make([]T, 0, len(matches))
	for _, m := range matches {
		out = append(out, items[m.Index])
	}
	return out
}
