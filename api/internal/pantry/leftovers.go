package pantry

import (
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// This file decides whether the household keeps what's left of an ingredient
// in the pantry (Merrill, build 124): a can of crushed tomatoes that can't be
// sealed again, or something bought for one recipe, shouldn't sit in the
// pantry as "in stock"; a bag of rice should.
//
// The answer for an ingredient is, in order:
//
//  1. the household's own choice for it (LeftoverPreference with a Key);
//  2. an always-have staple in the pantry (isStaple) keeps;
//  3. the household's default (the preference with no Key) when it is Ask or
//     Don't keep: it applies to every item;
//  4. the first matching row of leftoverRules, the suggestions (Keep is the
//     starting default);
//  5. Ask for a one-time item: no rule called it a keeper and only one of the
//     household's recipes uses it;
//  6. Keep.
//
// Steps 4 and 5 never answer Don't keep, so everything that changes what
// happens to the pantry (Don't keep) is decided by the household's own
// choices; the suggestions only decide what the app asks. They live here so
// an API deploy can change them.

// LeftoverChoice is what happens to what's left of an ingredient.
type LeftoverChoice string

// Leftover choices.
const (
	// LeftoversKeep: what's left goes in (or stays in) the pantry.
	LeftoversKeep LeftoverChoice = "keep"
	// LeftoversAsk: the app asks each time; with no answer it's kept.
	LeftoversAsk LeftoverChoice = "ask"
	// LeftoversDontKeep: what's left is tossed. It never goes in the
	// pantry, cooking removes it, and planning never counts it as at home.
	LeftoversDontKeep LeftoverChoice = "dont_keep"
)

// Valid reports whether c is a known choice.
func (c LeftoverChoice) Valid() bool {
	switch c {
	case LeftoversKeep, LeftoversAsk, LeftoversDontKeep:
		return true
	}
	return false
}

// LeftoverSource says which step decided an ingredient's choice.
type LeftoverSource string

// Leftover sources.
const (
	// SourceYours: the household chose it for this ingredient.
	SourceYours LeftoverSource = "yours"
	// SourceHousehold: the household's default (Ask or Don't keep).
	SourceHousehold LeftoverSource = "household"
	// SourceSuggested: a rule, a one-time item, or the starting Keep.
	SourceSuggested LeftoverSource = "suggested"
)

// LeftoverReason names the rule behind a suggestion, for tests and logs.
type LeftoverReason string

// Leftover reasons.
const (
	ReasonChosen   LeftoverReason = "chosen"
	ReasonStaple   LeftoverReason = "staple"
	ReasonDefault  LeftoverReason = "household_default"
	ReasonCanned   LeftoverReason = "canned"
	ReasonKeeps    LeftoverReason = "keeps"
	ReasonFreezer  LeftoverReason = "freezer"
	ReasonOneTime  LeftoverReason = "one_time"
	ReasonFallback LeftoverReason = "fallback"
)

// leftoverRule is one row of the suggestion table. A rule matches a name
// (normalized) when any phrase is a whole-word part of it, or its category is
// one of categories, or the ingredient is measured in one of units; and none
// of unless is part of it.
type leftoverRule struct {
	choice     LeftoverChoice
	reason     LeftoverReason
	phrases    []string
	categories []string
	units      []string
	unless     []string
}

// leftoverRules are the suggestions, first match wins (Merrill's build 124
// list). Ask comes first: a can that can't be sealed again isn't kept even
// when its aisle is a keeper's.
var leftoverRules = []leftoverRule{
	// Cans that can't be sealed again: tomatoes, tomato paste in a can,
	// coconut milk, beans, chiles, and broth bought in a can.
	{
		choice: LeftoversAsk, reason: ReasonCanned,
		phrases: []string{
			"canned", "crushed tomatoes", "diced tomatoes", "whole peeled tomatoes", "peeled tomatoes",
			"stewed tomatoes", "fire roasted tomatoes", "tomato puree", "tomato paste",
			"coconut milk", "coconut cream",
			"black beans", "kidney beans", "pinto beans", "cannellini beans", "white beans", "navy beans",
			"great northern beans", "garbanzo beans", "chickpeas", "refried beans", "baked beans",
			"green chiles", "green chilies", "diced chiles", "chipotle in adobo", "chipotles in adobo",
			"chipotle peppers in adobo", "adobo sauce",
		},
		unless: []string{"dried", "dry", "tube", "carton", "powder", "beverage"},
	},
	{choice: LeftoversAsk, reason: ReasonCanned, units: []string{"can"}, unless: []string{"dried", "tube", "carton"}},
	// Dried spices and herbs.
	{choice: LeftoversKeep, reason: ReasonKeeps, phrases: []string{"dried"}, categories: []string{ingredients.CategorySpices}},
	// Frozen food, and meat, poultry, and fish: they can go in the freezer.
	{choice: LeftoversKeep, reason: ReasonFreezer, categories: []string{ingredients.CategoryFrozen, ingredients.CategoryMeatSeafood}},
	// Staples: oils, vinegars, sauces and condiments in bottles or jars,
	// flour, sugar, rice, pasta, grains, dried beans, baking items.
	{choice: LeftoversKeep, reason: ReasonKeeps, categories: []string{ingredients.CategoryPantry, ingredients.CategoryCondiments}},
	// Dairy in containers that close again.
	{choice: LeftoversKeep, reason: ReasonKeeps, categories: []string{ingredients.CategoryDairyEggs}},
	// Produce that keeps for weeks.
	{
		choice: LeftoversKeep, reason: ReasonKeeps,
		phrases: []string{"onion", "onions", "yellow onion", "red onion", "white onion", "garlic", "shallot", "shallots", "potato", "potatoes", "sweet potato", "sweet potatoes"},
		unless:  []string{"green onion", "green onions", "spring onion", "spring onions"},
	},
}

type compiledLeftoverRule struct {
	leftoverRule
	phrases []*regexp.Regexp
	unless  []*regexp.Regexp
}

var compiledLeftoverRules = func() []compiledLeftoverRule {
	words := func(list []string) []*regexp.Regexp {
		var out []*regexp.Regexp
		for _, p := range list {
			out = append(out, regexp.MustCompile(`(^| )`+regexp.QuoteMeta(ingredients.NormalizeName(p))+`( |$)`))
		}
		return out
	}
	out := make([]compiledLeftoverRule, 0, len(leftoverRules))
	for _, r := range leftoverRules {
		out = append(out, compiledLeftoverRule{leftoverRule: r, phrases: words(r.phrases), unless: words(r.unless)})
	}
	return out
}()

// LeftoverFacts is what the suggestions know about one ingredient.
type LeftoverFacts struct {
	// Name is the ingredient's name as shown; Key is
	// ingredients.NormalizeName of it (filled from Name when empty).
	Name string
	Key  string
	// Category is the grocery category; ingredients.Categorize of the name
	// when empty.
	Category string
	// Units are the units the household's recipes measure it in.
	Units []string
	// Recipes is how many of the household's recipes use it; -1 when
	// unknown (no one-time check).
	Recipes int
	// Staple is true for an always-have pantry item (isStaple).
	Staple bool
}

// LeftoverDecision is an ingredient's choice and why.
type LeftoverDecision struct {
	Choice LeftoverChoice
	Source LeftoverSource
	Reason LeftoverReason
}

// suggestLeftovers applies steps 4 to 6: the rule table, the one-time check,
// and Keep.
func suggestLeftovers(f LeftoverFacts) LeftoverDecision {
	key := f.Key
	if key == "" {
		key = ingredients.NormalizeName(f.Name)
	}
	category := f.Category
	if category == "" {
		category, _ = ingredients.Categorize(key)
	}
	if isDefaultStaple(key) {
		return LeftoverDecision{Choice: LeftoversKeep, Source: SourceSuggested, Reason: ReasonStaple}
	}
	for _, r := range compiledLeftoverRules {
		if r.matches(key, category, f.Units) {
			return LeftoverDecision{Choice: r.choice, Source: SourceSuggested, Reason: r.reason}
		}
	}
	if f.Recipes == 1 {
		return LeftoverDecision{Choice: LeftoversAsk, Source: SourceSuggested, Reason: ReasonOneTime}
	}
	return LeftoverDecision{Choice: LeftoversKeep, Source: SourceSuggested, Reason: ReasonFallback}
}

func (r compiledLeftoverRule) matches(key, category string, units []string) bool {
	for _, u := range r.unless {
		if u.MatchString(key) {
			return false
		}
	}
	for _, p := range r.phrases {
		if p.MatchString(key) {
			return true
		}
	}
	if slices.Contains(r.categories, category) {
		return true
	}
	for _, u := range units {
		if slices.Contains(r.units, strings.ToLower(u)) {
			return true
		}
	}
	return false
}

func isDefaultStaple(key string) bool {
	for _, d := range defaultStaples {
		if slices.Contains(d.keys(), key) {
			return true
		}
	}
	return false
}

// LeftoverPreference is a household's choice: for one ingredient (Key set),
// or its default for every ingredient (Key empty).
type LeftoverPreference struct {
	HouseholdID string
	// Key is ingredients.NormalizeName of the ingredient, like an Item's; ""
	// for the household default.
	Key string
	// Name is the ingredient's name as the household last saw it.
	Name string
	// Choice is the household's choice, or "" when it made none (a row kept
	// only for Once).
	Choice LeftoverChoice
	// Once is a one-time answer for the stock at home now, from putting the
	// groceries away: keep (don't ask again) or toss (use it for this week's
	// meals, then toss it). "" when there's none. A toss is cleared when the
	// item is tossed.
	Once      LeftoverOnce
	UpdatedBy string
	UpdatedAt time.Time
}

// LeftoverOnce is a one-time answer for the stock at home now.
type LeftoverOnce string

// One-time answers.
const (
	OnceKeep LeftoverOnce = "keep"
	OnceToss LeftoverOnce = "toss"
)

// LeftoverRules is a household's preferences, ready to decide ingredients.
type LeftoverRules struct {
	// Default is the household default; LeftoversKeep when it never chose.
	Default LeftoverChoice
	// ByKey holds the household's rows by Key (choices and one-time answers).
	ByKey map[string]LeftoverPreference
	// facts fills in recipe counts and units for the one-time check; nil
	// skips it.
	facts func(key string) (units []string, recipes int)
}

// NewLeftoverRules builds rules from a household's stored rows.
func NewLeftoverRules(rows []LeftoverPreference) LeftoverRules {
	r := LeftoverRules{Default: LeftoversKeep, ByKey: map[string]LeftoverPreference{}}
	for _, p := range rows {
		if p.Key == "" {
			if p.Choice.Valid() {
				r.Default = p.Choice
			}
			continue
		}
		r.ByKey[p.Key] = p
	}
	return r
}

// Decide applies the whole order to one ingredient.
func (r LeftoverRules) Decide(f LeftoverFacts) LeftoverDecision {
	key := f.Key
	if key == "" {
		key = ingredients.NormalizeName(f.Name)
		f.Key = key
	}
	if p, ok := r.ByKey[key]; ok && p.Choice.Valid() {
		return LeftoverDecision{Choice: p.Choice, Source: SourceYours, Reason: ReasonChosen}
	}
	if f.Staple {
		return LeftoverDecision{Choice: LeftoversKeep, Source: SourceSuggested, Reason: ReasonStaple}
	}
	if r.Default == LeftoversAsk || r.Default == LeftoversDontKeep {
		return LeftoverDecision{Choice: r.Default, Source: SourceHousehold, Reason: ReasonDefault}
	}
	if r.facts != nil && f.Recipes == 0 && len(f.Units) == 0 {
		f.Units, f.Recipes = r.facts(key)
	}
	return suggestLeftovers(f)
}

// DontKeep reports whether what's left of the ingredient named name is
// tossed. It never needs the suggestions: they don't answer Don't keep.
func (r LeftoverRules) DontKeep(name string) bool {
	return r.Decide(LeftoverFacts{Name: name, Recipes: -1}).Choice == LeftoversDontKeep
}

// Held reports whether the stock at home is held for this week's meals by a
// one-time "use it, then toss it" answer: it still counts as at home until a
// meal uses it.
func (r LeftoverRules) Held(key string) bool {
	return r.ByKey[key].Once == OnceToss
}

// countsAsNone reports whether planning counts item as none at home because
// the household doesn't keep it. An item held for this week's meals still
// counts. It sits beside the expired rule in GroceryPantry: both make an item
// none at home.
func (r LeftoverRules) countsAsNone(item Item) bool {
	if r.Held(item.Key) {
		return false
	}
	return r.Decide(LeftoverFacts{Name: item.DisplayName, Key: item.Key, Category: item.Category, Staple: item.IsStaple, Recipes: -1}).Choice == LeftoversDontKeep
}
