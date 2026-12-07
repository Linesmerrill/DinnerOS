package recipes

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strings"
	"unicode/utf8"

	"github.com/Linesmerrill/DinnerOS/api/internal/fuzzy"
)

// Sort orders recipe lists. Ties always break by name, then ID.
type Sort string

// Supported list orders.
const (
	// SortName is alphabetical, case-insensitive.
	SortName Sort = "name"
	// SortRecent is most recently ordered first; never-ordered recipes last.
	SortRecent Sort = "recent"
	// SortPopular is most often ordered first.
	SortPopular Sort = "popular"
)

// List limits.
const (
	DefaultListLimit = 50
	MaxListLimit     = 200
	maxFilterLength  = 100
)

// ListQuery selects a page of recipes.
type ListQuery struct {
	// Search is fuzzy (package fuzzy, decision 774): every word must match
	// the name, headline, an ingredient, a cuisine or a tag, ignoring case,
	// accents, punctuation and word order, with prefixes and small typos
	// allowed. Results are ranked best first (name matches first), ties in
	// Sort order, and paged by offset.
	Search string
	// Addons, when set, keeps only add-ons (true) or only main meals (false).
	Addons  *bool
	Tag     string
	Cuisine string
	Sort    Sort
	// Cursor is the NextCursor of the previous page.
	Cursor string
	// Limit defaults to DefaultListLimit and is capped at MaxListLimit.
	Limit int
}

// ListPage is one page of recipe summaries.
type ListPage struct {
	Items      []RecipeSummary
	NextCursor string
}

// ListFilter is a validated ListQuery as stores receive it.
type ListFilter struct {
	// SearchFields asks for every matching summary (Limit 0 means no limit)
	// with Cuisines and IngredientNames filled, for a fuzzy search in memory.
	SearchFields bool
	Addons       *bool
	// Tag and Cuisine match case-insensitively.
	Tag     string
	Cuisine string
	Sort    Sort
	// After, when set, returns only recipes after this position in Sort order.
	After *Position
	// Limit is the maximum number of summaries to return; 0 is no limit.
	Limit int
	// search is the validated search text, matched in memory by the service.
	search string
	// offset is where a page of ranked search results starts.
	offset int
}

// Position is a recipe's place in a list order.
type Position struct {
	Name            string
	LastOrderedWeek string
	TimesOrdered    int
	ID              string
}

func positionOf(s RecipeSummary) Position {
	return Position{Name: s.Name, LastOrderedWeek: s.LastOrderedWeek, TimesOrdered: s.TimesOrdered, ID: s.ID}
}

// filter validates q. The returned Limit is the page size.
func (q ListQuery) filter() (ListFilter, error) {
	f := ListFilter{
		Addons:  q.Addons,
		Tag:     strings.TrimSpace(q.Tag),
		Cuisine: strings.TrimSpace(q.Cuisine),
		Sort:    q.Sort,
		Limit:   q.Limit,
	}
	if f.Sort == "" {
		f.Sort = SortName
	}
	switch f.Sort {
	case SortName, SortRecent, SortPopular:
	default:
		return ListFilter{}, fmt.Errorf("%w: sort must be name, recent, or popular", ErrInvalidQuery)
	}
	switch {
	case f.Limit < 0:
		return ListFilter{}, fmt.Errorf("%w: limit must not be negative", ErrInvalidQuery)
	case f.Limit == 0:
		f.Limit = DefaultListLimit
	case f.Limit > MaxListLimit:
		f.Limit = MaxListLimit
	}
	search := strings.TrimSpace(q.Search)
	if utf8.RuneCountInString(search) > maxFilterLength || utf8.RuneCountInString(f.Tag) > maxFilterLength || utf8.RuneCountInString(f.Cuisine) > maxFilterLength {
		return ListFilter{}, fmt.Errorf("%w: search, tag, and cuisine must be at most %d characters", ErrInvalidQuery, maxFilterLength)
	}
	if !fuzzy.IsEmpty(search) {
		f.search = search
	}
	if q.Cursor != "" {
		c, err := decodeCursor(q.Cursor, f.Sort)
		if err != nil {
			return ListFilter{}, err
		}
		pos := c.position()
		f.After, f.offset = &pos, c.Offset
	}
	return f, nil
}

// cursorPayload is the opaque cursor. A plain list pages by the last item's
// position in Sort order. Ranked search results have no such key, so their
// cursor also carries Offset, where the next page starts in ranked order.
// Apps pass the cursor back unread, so its shape is free to grow.
type cursorPayload struct {
	Sort   Sort   `json:"s"`
	Name   string `json:"n"`
	Week   string `json:"w,omitempty"`
	Times  int    `json:"t,omitempty"`
	ID     string `json:"i"`
	Offset int    `json:"o,omitempty"`
}

func (c cursorPayload) position() Position {
	return Position{Name: c.Name, LastOrderedWeek: c.Week, TimesOrdered: c.Times, ID: c.ID}
}

func encodeCursor(sort Sort, p Position) string { return encodeCursorAt(sort, p, 0) }

// encodeCursorAt is the cursor after p, with the offset the next page of
// ranked search results starts at.
func encodeCursorAt(sort Sort, p Position, offset int) string {
	b, _ := json.Marshal(cursorPayload{Sort: sort, Name: p.Name, Week: p.LastOrderedWeek, Times: p.TimesOrdered, ID: p.ID, Offset: offset})
	return base64.RawURLEncoding.EncodeToString(b)
}

func decodeCursor(s string, sort Sort) (cursorPayload, error) {
	invalid := fmt.Errorf("%w: cursor is invalid", ErrInvalidQuery)
	b, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil {
		return cursorPayload{}, invalid
	}
	var c cursorPayload
	if err := json.Unmarshal(b, &c); err != nil || c.ID == "" || c.Offset < 0 {
		return cursorPayload{}, invalid
	}
	if c.Sort != sort {
		return cursorPayload{}, fmt.Errorf("%w: cursor belongs to a different sort", ErrInvalidQuery)
	}
	return c, nil
}
