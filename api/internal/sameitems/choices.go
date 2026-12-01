package sameitems

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
)

// Where a choice was found, in the order the picker lists them.
const (
	SourceThisWeek = "thisWeek"
	SourcePastWeek = "pastWeek"
	SourcePantry   = "pantry"
)

// ChoicePastWeeks is how many weeks before the shown one the picker looks
// back over, about three months of lists.
const ChoicePastWeeks = 12

// Choice is something an item on the Shop tab can be marked the same as.
type Choice struct {
	// Key is the grocery line key a link to it is made with.
	Key  string
	Name string
	// Source is SourceThisWeek, SourcePastWeek, or SourcePantry.
	Source string
	// Detail is the line under the name in the picker.
	Detail string
}

// choiceDetail is the plain line the app shows under each kind of choice. A
// past week's item names its week instead (pastWeekDetail); this is for one
// whose week isn't known.
var choiceDetail = map[string]string{
	SourceThisWeek: "On this week’s list",
	SourcePastWeek: "From a past week",
	SourcePantry:   "In your pantry",
}

// pastWeekDetail names the week a past item's list was for, from its first
// day (Hark's build 123 review): "On the list Nov 15–21", "On the list Nov
// 29–Dec 5" across a month. The year is left out: the picker looks back
// about three months.
func pastWeekDetail(start time.Time) string {
	if start.IsZero() {
		return choiceDetail[SourcePastWeek]
	}
	end := start.AddDate(0, 0, 6)
	if end.Month() == start.Month() {
		return fmt.Sprintf("On the list %s–%d", start.Format("Jan 2"), end.Day())
	}
	return fmt.Sprintf("On the list %s–%s", start.Format("Jan 2"), end.Format("Jan 2"))
}

// ListSource says what a week's grocery list and the weeks before it asked
// for. *planning.Service implements it.
type ListSource interface {
	ListedItems(ctx context.Context, householdID, week string, pastWeeks int) (thisWeek, past []planning.ListedItem, err error)
}

// PantrySource lists the household's pantry. *pantry.Service implements it.
type PantrySource interface {
	List(ctx context.Context, householdID string, q pantry.ListQuery) ([]pantry.Item, error)
}

// ErrInvalidWeek means the week asked for isn't one.
var ErrInvalidWeek = errors.New("sameitems: invalid week")

// WithChoices sets where Choices finds items, and returns s.
func (s *Service) WithChoices(lists ListSource, stock PantrySource) *Service {
	s.lists, s.pantry = lists, stock
	return s
}

// Choices returns what an item on week's Shop tab can be marked the same as:
// week's list, then the lists of the ChoicePastWeeks weeks before it (each
// saying which week's list it was on), then the pantry. Each name shows once, under the first of those it was found in,
// so an item on this week's list is always offered as this week's. Within
// each source they are in name order. The app leaves out the item the picker
// was opened for and the names it already goes by.
func (s *Service) Choices(ctx context.Context, householdID, week string) ([]Choice, error) {
	if householdID == "" {
		return nil, errHouseholdRequired
	}
	if _, err := planning.ParseWeek(week); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrInvalidWeek, err)
	}
	var thisWeek, past []planning.ListedItem
	if s.lists != nil {
		var err error
		if thisWeek, past, err = s.lists.ListedItems(ctx, householdID, week, ChoicePastWeeks); err != nil {
			return nil, fmt.Errorf("sameitems: listed items: %w", err)
		}
	}
	var stocked []planning.ListedItem
	if s.pantry != nil {
		items, err := s.pantry.List(ctx, householdID, pantry.ListQuery{})
		if err != nil {
			return nil, fmt.Errorf("sameitems: pantry: %w", err)
		}
		for _, it := range items {
			key := it.IngredientID
			if key == "" {
				key = UnresolvedKeyPrefix + it.Key
			}
			stocked = append(stocked, planning.ListedItem{Key: key, Name: it.DisplayName})
		}
	}
	return mergeChoices([]sourced{
		{SourceThisWeek, thisWeek}, {SourcePastWeek, past}, {SourcePantry, stocked},
	}), nil
}

type sourced struct {
	source string
	items  []planning.ListedItem
}

// mergeChoices lists each key and each normalized name once, under the first
// source that has it.
func mergeChoices(sources []sourced) []Choice {
	keys, names := map[string]bool{}, map[string]bool{}
	var out []Choice
	for _, src := range sources {
		var group []Choice
		for _, it := range src.items {
			key, name := normalizeKey(it.Key), strings.TrimSpace(it.Name)
			folded := ingredients.NormalizeName(name)
			if key == "" || folded == "" || keys[key] || names[folded] {
				continue
			}
			keys[key], names[folded] = true, true
			detail := choiceDetail[src.source]
			if src.source == SourcePastWeek {
				detail = pastWeekDetail(it.Start)
			}
			group = append(group, Choice{Key: key, Name: name, Source: src.source, Detail: detail})
		}
		slices.SortStableFunc(group, func(a, b Choice) int {
			return strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
		})
		out = append(out, group...)
	}
	return out
}
