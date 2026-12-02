package shopping

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// This file is Add to List (Merrill, Nov 30): a recipe's ingredients put on a
// week's list without planning the meal, for households that shop from their
// own list. It rides on added items (usuals.go), so the app's offline queue for
// Add Item carries it too, and a retried add only sets the same record again.
//
// The record is one added item keyed recipeKeyPrefix and the recipe's ID. On
// the list it becomes the recipe's lines at its serving size, measured and
// keyed exactly as a planned meal's are (planning.GroceryLines), so an
// ingredient the list already has merges into one line the way two planned
// meals' do. Each line names the recipe as its source, like a pairing's, and
// carries an extra of origin grocery.OriginListedRecipe so the app can offer
// to take the recipe back off.

// recipeKeyPrefix keys an added recipe among a week's added items.
const recipeKeyPrefix = "recipe:"

// RecipeReader reads a household's recipes for Add to List.
// *recipes.Service implements it.
type RecipeReader interface {
	// Get returns recipes.ErrNotFound for recipes outside the household.
	Get(ctx context.Context, householdID, id string) (recipes.Recipe, error)
}

// IsRecipe reports whether a is a recipe put on the list (Add to List) rather
// than an item added by name.
func (a AddedItem) IsRecipe() bool {
	return a.RecipeID != ""
}

// listedRecipeText is the line under each of an added recipe's items.
func listedRecipeText(name string) string {
	return "For " + name
}

// servingsFor picks the serving size to list a recipe at: want when the
// recipe offers it, else the smallest larger size, else the largest. With
// want 0 it is the smallest. Zero when the recipe has no sizes.
func servingsFor(r recipes.Recipe, want int) int {
	sizes := slices.Clone(r.Servings)
	if len(sizes) == 0 {
		for _, ing := range r.Ingredients {
			for _, a := range ing.Amounts {
				sizes = append(sizes, a.Servings)
			}
		}
	}
	sizes = slices.DeleteFunc(sizes, func(n int) bool { return n <= 0 })
	slices.Sort(sizes)
	sizes = slices.Compact(sizes)
	if len(sizes) == 0 {
		return 0
	}
	for _, n := range sizes {
		if n >= want {
			return n
		}
	}
	return sizes[len(sizes)-1]
}

// resolveRecipe turns an Add to List input into its added item's key, name,
// and serving size.
func (s *Service) resolveRecipe(ctx context.Context, householdID string, in AddItemInput) (resolvedItem, int, error) {
	if s.recipes == nil {
		return resolvedItem{}, 0, invalid("Adding a recipe to the list isn't available.")
	}
	r, err := s.recipes.Get(ctx, householdID, strings.TrimSpace(in.RecipeID))
	switch {
	case errors.Is(err, recipes.ErrNotFound) || (err == nil && !r.DeletedAt.IsZero()):
		return resolvedItem{}, 0, invalid("That recipe isn't in your household anymore.")
	case err != nil:
		return resolvedItem{}, 0, fmt.Errorf("shopping: load recipe: %w", err)
	}
	servings := servingsFor(r, in.Servings)
	if servings == 0 || len(r.Ingredients) == 0 {
		return resolvedItem{}, 0, invalid("%s has no ingredients to add.", r.Name)
	}
	return resolvedItem{key: recipeKeyPrefix + r.ID, name: r.Name}, servings, nil
}

// recipeLines expands an added recipe into its grocery lines. A recipe that
// was deleted since leaves nothing, rather than failing the whole list.
func (s *Service) recipeLines(ctx context.Context, a AddedItem) ([]grocery.Line, error) {
	if s.recipes == nil {
		return nil, nil
	}
	r, err := s.recipes.Get(ctx, a.HouseholdID, a.RecipeID)
	switch {
	case errors.Is(err, recipes.ErrNotFound) || (err == nil && !r.DeletedAt.IsZero()):
		// Deleted since: Restore brings its lines back.
		return nil, nil
	case err != nil:
		return nil, fmt.Errorf("shopping: load listed recipe: %w", err)
	}
	servings := a.Servings
	if !slices.Contains(r.Servings, servings) {
		servings = servingsFor(r, servings)
	}
	lines := planning.GroceryLines(r, servings)
	for i := range lines {
		lines[i].Sources = []grocery.Source{{RecipeID: r.ID, RecipeName: r.Name}}
		lines[i].Extra = &grocery.Extra{ID: a.ID, Origin: grocery.OriginListedRecipe, Text: listedRecipeText(r.Name)}
	}
	return lines, nil
}

// withoutRecipes drops added recipes, which aren't items a household buys
// week after week and so never count toward its usuals.
func withoutRecipes(added []AddedItem) []AddedItem {
	return slices.DeleteFunc(slices.Clone(added), AddedItem.IsRecipe)
}
