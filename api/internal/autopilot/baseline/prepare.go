package baseline

import (
	"cmp"
	"fmt"
	"hash/fnv"
	"math"
	"slices"
	"strings"
	"time"
	"unicode"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
)

// model is one request, normalized and indexed.
type model struct {
	w       Weights
	version string
	beam    int
	perSlot int
	week    string
	seed    uint64

	prefs prefs
	ctx   weekCtx

	items    []*item // sorted by ID
	byID     map[string]*item
	eligible []*item // items passing the hard constraints, sorted by ID
	rejected map[string]int

	confidence float64
	coldStart  bool
	// dayCounts is how often the household planned meals on each weekday.
	dayCounts [7]int
	// dayThemes are what each weekday's past meals lean on, a dish or a
	// cuisine, when one clearly does (dayTheme); nil when none does.
	dayThemes [7]*dayTheme

	// weekStart is the first day of the week being planned, and firstDay its
	// index in Days (0 for Monday), from Input.WeekStart.
	weekStart time.Time
	firstDay  int
	// learned is what the household's feedback taught (learn.go).
	learned learning
	// disliked are tokenized ingredients a member didn't like in a meal they
	// rated: a soft lean away from other meals with them, never a ban.
	disliked [][]string

	fixed   []fixedMeal
	fixedID map[string]bool
	avoid   map[string]bool
	boosts  map[string]float64
}

type prefs struct {
	planDays     []int
	weeknights   [7]bool
	mealsPerWeek int
	servings     int
	weeknightMax int
	likes        attrs
	dislikes     attrs
	excl         exclusions
	diets        []string
	allergens    []string
	novelty      autopilot.Novelty
	// rules holds the first rule of each day; allRules every rule.
	rules                [7]*rule
	allRules             []*rule
	bands                autopilot.TimeBands
	maxLong              int
	minQuick             int
	avoidConsecutiveLong bool
}

type attrs struct {
	cuisines, tags, proteins []string
}

type exclusions struct {
	ingredients [][]string // tokenized phrases
	cuisines    []string
	proteins    []string
	tags        []string
	spicy       bool
}

type rule struct {
	day   int
	label string
	// cuisines are the rule's own; regions are their broader regions, which a
	// recipe may be labeled with instead ("italian" → "southern european").
	cuisines, regions       []string
	tags, proteins, methods []string
	dishes                  []string
	band                    autopilot.TimeBand
	freq                    autopilot.RuleFrequency
}

type weekCtx struct {
	skip       bool
	busy       bool
	meals      int
	maxMinutes int
	servings   int
	days       [7]dayCtx
	pantryLow  [][]string // tokenized names
	onHand     []onHandItem
	// season and orderDate are week signals; feast names a feast holiday in
	// the week (context.go).
	season    string
	orderDate time.Time
	feast     string
}

type dayCtx struct {
	skip       bool
	maxMinutes int
	servings   int
	sig        daySignals
}

type item struct {
	id string
	// cuisines are the item's own, for variety; withRegions adds their
	// regions, for preferences, exclusions, and rules.
	cuisines, withRegions             []string
	tags, proteins, methods, allergen []string
	// categories are the kinds of dish the item is ("pasta"), for variety.
	categories  []string
	dishes      []string
	dishTypes   []string
	diets       []string
	ingredients [][]string // tokenized names
	minutes     int
	band        autopilot.TimeBand
	// longCook: the caller marked it a long cook, or it takes an hour or
	// more (genuineLongCookMinutes).
	longCook bool
	servings []int
	spicy    bool
	tie      uint64
	isNew    bool
	st       stats
	// last is when the household last had it, and ready how far it has come
	// back up its stacks, 0..1 (rotation.go).
	last  had
	ready float64
}

type stats struct {
	ratingSum, ratingCount int
	makeAgain, neverAgain  int
	kidFavorite            int
	kidsDisliked           int
	tooSpicy, tooBland     int
	tooMuchWork            int
	// tooSalty and the rest are the follow-up to a rating under five.
	tooSalty, tooSweet, tooDry, tooSoggy int
	greatLeftovers                       int
	ordered, planned                     int
	cooked, skipped                      int
	// skippedAside counts the skips whose reason was about the household's
	// week (ate out, missing ingredients, no time) rather than about the
	// meal. Conversion leaves them out: they are evidence of neither.
	skippedAside int
	// nearest is the fewest weeks between the planned week and a week the
	// meal was ordered, planned, or cooked; -1 when never.
	nearest  int
	days     [7]int
	dayTotal int
}

type fixedMeal struct {
	it  *item // nil when the item isn't in the catalog
	day int   // -1 when unscheduled
}

// confidenceSignals is how many ratings and interactions make history fully
// trusted; below coldStartConfidence the household is in cold start.
const (
	confidenceSignals   = 40.0
	coldStartConfidence = 0.3
)

// skipAboutTheMeal reports whether a skipped meal's reason is evidence about
// the meal rather than about the household's week. A meal nobody was in the
// mood for says something about the meal; one the household missed because it
// ate out or lacked an ingredient says only what the week was like, and
// counting those as dislike quietly buries meals the household never rejected.
// Running out of time is left out too: cook time already has its own signal,
// the day's soft limit, and the week's cook-time mix, so reading a no-time
// skip as dislike would penalize a long meal twice over and thin out exactly
// the long cooks a household plans for the days it has time for.
//
// An empty or unrecognized reason counts as evidence, so a tenant that sends
// no reason behaves exactly as before.
func skipAboutTheMeal(reason string) bool {
	switch norm(reason) {
	case autopilot.SkipNoTime, autopilot.SkipAteOut, autopilot.SkipMissingIngredients:
		return false
	default:
		return true
	}
}

func (p *Provider) prepare(in autopilot.Input, attempt int) (*model, error) {
	start, err := autopilot.WeekStartOn(in.Week, in.WeekStart)
	if err != nil {
		return nil, err
	}
	m := &model{
		w: p.weights, version: p.version, beam: p.beam, perSlot: p.perSlot, week: in.Week, weekStart: start, firstDay: max(in.WeekStart.Index(), 0),
		seed:     hashString(fmt.Sprintf("%s|%s|%d|%s", in.HouseholdID, in.Week, attempt, p.version)),
		byID:     map[string]*item{},
		rejected: map[string]int{},
		fixedID:  map[string]bool{},
		avoid:    map[string]bool{},
		boosts:   map[string]float64{},
	}
	if m.prefs, err = normalizePrefs(in.Preferences); err != nil {
		return nil, err
	}
	if m.ctx, err = normalizeContext(in.Context); err != nil {
		return nil, err
	}

	catalog := slices.Clone(in.Catalog)
	slices.SortStableFunc(catalog, func(a, b autopilot.Item) int { return cmp.Compare(a.ID, b.ID) })
	for _, ci := range catalog {
		if ci.ID == "" {
			return nil, fmt.Errorf("%w: every catalog item needs an id", autopilot.ErrInvalidRequest)
		}
		if m.byID[ci.ID] != nil {
			continue
		}
		it := &item{
			id: ci.ID, cuisines: normAll(ci.Cuisines), withRegions: normAll(append(slices.Clone(ci.Cuisines), ci.CuisineRegions...)),
			tags: normAll(ci.Tags), proteins: normAll(ci.Proteins), categories: normAll(ci.MealCategories), dishes: normAll(ci.Dishes), dishTypes: normAll(ci.DishTypes),
			methods: normAll(ci.Methods), allergen: normAll(ci.Allergens), diets: normAll(ci.Diets),
			minutes: max(ci.CookMinutes, 0), servings: sortedPositive(ci.Servings),
			tie: hashString(fmt.Sprintf("%d|%s", m.seed, ci.ID)), st: stats{nearest: -1}, ready: 1,
		}
		it.spicy = ci.Spicy || slices.Contains(it.tags, "spicy")
		it.band = m.prefs.bands.Of(it.minutes)
		it.longCook = ci.LongCook || it.minutes >= genuineLongCookMinutes
		for _, name := range ci.Ingredients {
			if tokens := tokenize(name); len(tokens) > 0 {
				it.ingredients = append(it.ingredients, tokens)
			}
		}
		m.items = append(m.items, it)
		m.byID[it.id] = it
	}

	signals := 0
	// Ingredients a member said they didn't like, in any meal.
	seenDisliked := map[string]bool{}
	for _, r := range in.Ratings {
		for _, name := range r.Disliked {
			if tokens := tokenize(name); len(tokens) > 0 && !seenDisliked[strings.Join(tokens, " ")] {
				seenDisliked[strings.Join(tokens, " ")] = true
				m.disliked = append(m.disliked, tokens)
			}
		}
	}
	for _, r := range in.Ratings {
		it := m.byID[r.ItemID]
		if it == nil || r.Score < 1 || r.Score > 5 {
			continue
		}
		signals++
		it.st.ratingSum += r.Score
		it.st.ratingCount++
		for _, tag := range r.Tags {
			switch norm(tag) {
			case autopilot.FeedbackMakeAgain:
				it.st.makeAgain++
			case autopilot.FeedbackNeverAgain:
				it.st.neverAgain++
			case autopilot.FeedbackKidFavorite:
				it.st.kidFavorite++
			case autopilot.FeedbackKidsDisliked:
				it.st.kidsDisliked++
			case autopilot.FeedbackTooSpicy:
				it.st.tooSpicy++
			case autopilot.FeedbackTooBland:
				it.st.tooBland++
			case autopilot.FeedbackTooMuchWork, autopilot.FeedbackTookTooLong:
				it.st.tooMuchWork++
			case autopilot.FeedbackTooSalty:
				it.st.tooSalty++
			case autopilot.FeedbackTooSweet:
				it.st.tooSweet++
			case autopilot.FeedbackTooDry:
				it.st.tooDry++
			case autopilot.FeedbackTooSoggy:
				it.st.tooSoggy++
			case autopilot.FeedbackGreatLeftovers:
				it.st.greatLeftovers++
			}
		}
	}

	distances := map[string]int{}
	themes := newThemeCounts()
	defer func() { m.dayThemes = themes.themes() }()
	for _, h := range in.History {
		d, ok := distances[h.Week]
		if !ok {
			between, valid := autopilot.WeeksBetween(in.Week, h.Week)
			d = -1
			if valid {
				d = abs(between)
			}
			distances[h.Week] = d
		}
		if d < 0 {
			continue
		}
		day := h.Day.Index()
		if h.Kind == autopilot.KindPlanned && day >= 0 {
			m.dayCounts[day]++
		}
		it := m.byID[h.ItemID]
		if it == nil {
			continue
		}
		if between, ok := autopilot.WeeksBetween(in.Week, h.Week); ok {
			it.noteHad(h, between)
		}
		// Cooked meals teach the day's habits too, so a household that
		// cooks without planning still gets them (decision 724).
		if day >= 0 && (h.Kind == autopilot.KindPlanned || h.Kind == autopilot.KindCooked && !h.Implicit) {
			themes.addOnce(h.Week, day, it)
		}
		if h.Kind == autopilot.KindNearby {
			// Another coming week holds it: only far enough apart counts,
			// so two coming weeks don't suggest the same meals (decision
			// 642).
			if d > 0 && (it.st.nearest < 0 || d < it.st.nearest) {
				it.st.nearest = d
			}
			continue
		}
		switch h.Kind {
		case autopilot.KindOrdered:
			it.st.ordered++
		case autopilot.KindPlanned:
			it.st.planned++
			if day >= 0 {
				it.st.days[day]++
				it.st.dayTotal++
			}
		case autopilot.KindCooked:
			// A week ending unanswered says nothing about the meal.
			if h.Implicit {
				continue
			}
			it.st.cooked++
		case autopilot.KindSkipped:
			it.st.skipped++
			if !skipAboutTheMeal(h.Reason) {
				it.st.skippedAside++
			}
		default:
			continue
		}
		signals++
		if h.Kind != autopilot.KindSkipped && (it.st.nearest < 0 || d < it.st.nearest) {
			it.st.nearest = d
		}
	}
	m.learn(in.History, in.LearningSince)
	m.confidence = math.Min(1, float64(signals)/confidenceSignals)
	m.coldStart = m.confidence < coldStartConfidence
	for _, it := range m.items {
		st := it.st
		it.isNew = st.ratingCount == 0 && st.ordered+st.planned+st.cooked+st.skipped == 0
	}

	for _, f := range in.Fixed {
		day := -1
		if f.Day != "" {
			if day = f.Day.Index(); day < 0 {
				return nil, fmt.Errorf("%w: fixed meal day %q is not a weekday", autopilot.ErrInvalidRequest, f.Day)
			}
		}
		m.fixed = append(m.fixed, fixedMeal{it: m.byID[f.ItemID], day: day})
		m.fixedID[f.ItemID] = true
	}
	slices.SortStableFunc(m.fixed, func(a, b fixedMeal) int {
		if c := cmp.Compare(a.day, b.day); c != 0 {
			return c
		}
		return cmp.Compare(itemID(a.it), itemID(b.it))
	})
	for _, id := range in.Avoid {
		m.avoid[id] = true
	}
	for _, o := range in.Objectives {
		m.boosts[o.ItemID] = math.Max(-autopilot.MaxObjectiveBoost, math.Min(autopilot.MaxObjectiveBoost, o.Boost))
	}

	for _, it := range m.items {
		if reason := m.reject(it); reason != "" {
			m.rejected[reason]++
			continue
		}
		m.eligible = append(m.eligible, it)
	}
	m.rotate()
	return m, nil
}

// reject returns why a hard constraint removes the item, or "".
func (m *model) reject(it *item) string {
	x := m.prefs.excl
	switch {
	case len(it.servings) == 0:
		return "noServings"
	case it.st.neverAgain > 0:
		return "neverAgain"
	case intersect(it.allergen, m.prefs.allergens) != "":
		return "allergen"
	case !containsAll(it.diets, m.prefs.diets):
		return "diet"
	case intersect(it.withRegions, x.cuisines) != "", intersect(it.proteins, x.proteins) != "",
		intersect(it.tags, x.tags) != "", x.spicy && it.spicy:
		return "exclusion"
	}
	for _, phrase := range x.ingredients {
		for _, name := range it.ingredients {
			if containsPhrase(name, phrase) {
				return "exclusion"
			}
		}
	}
	return ""
}

func normalizePrefs(in autopilot.Preferences) (prefs, error) {
	p := prefs{
		mealsPerWeek: in.MealsPerWeek, servings: in.DefaultServings, weeknightMax: max(in.WeeknightMaxMinutes, 0),
		likes:    attrs{normAll(in.Likes.Cuisines), normAll(in.Likes.Tags), normAll(in.Likes.Proteins)},
		dislikes: attrs{normAll(in.Dislikes.Cuisines), normAll(in.Dislikes.Tags), normAll(in.Dislikes.Proteins)},
		excl: exclusions{
			cuisines: normAll(in.Exclusions.Cuisines), proteins: normAll(in.Exclusions.Proteins),
			tags: normAll(in.Exclusions.Tags), spicy: in.Exclusions.Spicy,
		},
		diets: normAll(in.Diets), allergens: normAll(in.Allergens), novelty: in.Novelty,
		bands:                in.CookTime.Bands,
		maxLong:              in.CookTime.MaxLongPerWeek,
		minQuick:             min(max(in.CookTime.MinQuickPerWeek, 0), 7),
		avoidConsecutiveLong: in.CookTime.AvoidConsecutiveLong,
	}
	for _, phrase := range in.Exclusions.Ingredients {
		if tokens := tokenize(phrase); len(tokens) > 0 {
			p.excl.ingredients = append(p.excl.ingredients, tokens)
		}
	}
	days, err := dayIndexes(in.PlanDays, "planDays")
	if err != nil {
		return prefs{}, err
	}
	if len(days) == 0 {
		days = []int{0, 1, 2, 3, 4, 5, 6}
	}
	p.planDays = days
	nights, err := dayIndexes(in.Weeknights, "weeknights")
	if err != nil {
		return prefs{}, err
	}
	if in.Weeknights == nil {
		nights = []int{0, 1, 2, 3}
	}
	for _, d := range nights {
		p.weeknights[d] = true
	}
	if p.mealsPerWeek <= 0 {
		p.mealsPerWeek = min(4, len(p.planDays))
	}
	p.mealsPerWeek = min(p.mealsPerWeek, 7)
	if p.servings <= 0 {
		p.servings = 2
	}
	switch p.novelty {
	case "":
		p.novelty = autopilot.NoveltyBalanced
	case autopilot.NoveltyFavorites, autopilot.NoveltyBalanced, autopilot.NoveltyAdventurous:
	default:
		return prefs{}, fmt.Errorf("%w: novelty %q is unknown", autopilot.ErrInvalidRequest, p.novelty)
	}
	if p.bands.QuickMaxMinutes <= 0 {
		p.bands.QuickMaxMinutes = autopilot.DefaultQuickMaxMinutes
	}
	if p.bands.MediumMaxMinutes <= p.bands.QuickMaxMinutes {
		p.bands.MediumMaxMinutes = max(autopilot.DefaultMediumMaxMinutes, p.bands.QuickMaxMinutes+1)
	}
	if p.maxLong < 0 {
		p.maxLong = 7
	}

	equipment := normAll(in.Equipment)
	for _, r := range in.Rules {
		day := r.Day.Index()
		if day < 0 {
			return prefs{}, fmt.Errorf("%w: rule day %q is not a weekday", autopilot.ErrInvalidRequest, r.Day)
		}
		nr := &rule{
			day: day, label: strings.TrimSpace(r.Label), cuisines: normAll(r.Cuisines),
			regions: normAll(r.CuisineRegions), tags: normAll(r.Tags),
			proteins: normAll(r.Proteins), dishes: normAll(r.Dishes), band: r.TimeBand, freq: r.Frequency,
		}
		// A method the household has no equipment for can't be asked of a
		// meal, so the rule is scored without it.
		for _, method := range normAll(r.Methods) {
			if slices.Contains(equipment, method) {
				nr.methods = append(nr.methods, method)
			}
		}
		switch nr.band {
		case "", autopilot.BandQuick, autopilot.BandMedium, autopilot.BandLong:
		default:
			return prefs{}, fmt.Errorf("%w: rule time band %q is unknown", autopilot.ErrInvalidRequest, nr.band)
		}
		switch nr.freq {
		case "":
			nr.freq = autopilot.EveryWeek
		case autopilot.EveryWeek, autopilot.AtMostOnce:
		default:
			return prefs{}, fmt.Errorf("%w: rule frequency %q is unknown", autopilot.ErrInvalidRequest, nr.freq)
		}
		if nr.label == "" {
			nr.label = r.Day.Name()
		}
		p.allRules = append(p.allRules, nr)
	}
	slices.SortStableFunc(p.allRules, func(a, b *rule) int {
		if c := cmp.Compare(a.day, b.day); c != 0 {
			return c
		}
		return cmp.Compare(a.label, b.label)
	})
	for _, r := range p.allRules {
		if p.rules[r.day] == nil {
			p.rules[r.day] = r
		}
	}
	return p, nil
}

func normalizeContext(in autopilot.WeekContext) (weekCtx, error) {
	c := weekCtx{
		skip: in.Skip, busy: in.Busy, meals: min(max(in.Meals, 0), 7),
		maxMinutes: max(in.MaxMinutes, 0), servings: max(in.Servings, 0),
	}
	for _, d := range in.Days {
		i := d.Day.Index()
		if i < 0 {
			return weekCtx{}, fmt.Errorf("%w: context day %q is not a weekday", autopilot.ErrInvalidRequest, d.Day)
		}
		c.days[i] = dayCtx{skip: d.Skip, maxMinutes: max(d.MaxMinutes, 0), servings: max(d.Servings, 0), sig: parseDaySignals(d.Signals)}
	}
	parseWeekSignals(&c, in.Signals)
	// The week is named for its last feast ("Christmas" over "Christmas Eve").
	for _, d := range c.days {
		if d.sig.holidayKind == autopilot.HolidayFeast {
			c.feast = d.sig.holiday
		}
	}
	for _, name := range in.PantryLow {
		if tokens := tokenize(name); len(tokens) > 0 {
			c.pantryLow = append(c.pantryLow, tokens)
		}
	}
	for _, h := range in.OnHand {
		tokens := tokenize(h.Name)
		if len(tokens) == 0 || (h.Weight <= 0 && !h.Chosen) {
			continue
		}
		label := strings.TrimSpace(h.Label)
		if label == "" {
			label = strings.Join(tokens, " ")
		}
		item := onHandItem{tokens: tokens, weight: min(max(h.Weight, 0), 1), label: label, chosen: h.Chosen}
		if h.Chosen {
			item.chosenName = strings.ToLower(strings.TrimSpace(h.ChosenName))
			if item.chosenName == "" {
				item.chosenName = strings.Join(tokens, " ")
			}
			for _, id := range h.NeedsMore {
				if item.needsMore == nil {
					item.needsMore = map[string]bool{}
				}
				item.needsMore[id] = true
			}
		}
		c.onHand = append(c.onHand, item)
	}
	return c, nil
}

// onHandItem is an OnHand ingredient ready to match.
type onHandItem struct {
	tokens []string
	weight float64
	label  string
	// chosen marks an ingredient the household asked to use this week;
	// chosenName names it in the reason, and needsMore are the items whose
	// recipe needs more of it than the household has.
	chosen     bool
	chosenName string
	needsMore  map[string]bool
}

// --- small helpers ------------------------------------------------------------

func itemID(it *item) string {
	if it == nil {
		return ""
	}
	return it.id
}

func dayIndexes(days []autopilot.Day, field string) ([]int, error) {
	var out []int
	for _, d := range days {
		i := d.Index()
		if i < 0 {
			return nil, fmt.Errorf("%w: %s: %q is not a weekday", autopilot.ErrInvalidRequest, field, d)
		}
		if !slices.Contains(out, i) {
			out = append(out, i)
		}
	}
	slices.Sort(out)
	return out, nil
}

func norm(s string) string { return strings.ToLower(strings.TrimSpace(s)) }

// normAll lowercases, trims, dedupes, and sorts values.
func normAll(values []string) []string {
	var out []string
	for _, v := range values {
		if v = norm(v); v != "" && !slices.Contains(out, v) {
			out = append(out, v)
		}
	}
	slices.Sort(out)
	return out
}

func sortedPositive(values []int) []int {
	var out []int
	for _, v := range values {
		if v > 0 && !slices.Contains(out, v) {
			out = append(out, v)
		}
	}
	slices.Sort(out)
	return out
}

// intersect returns the first value of a (in order) that is also in b.
func intersect(a, b []string) string {
	for _, v := range a {
		if slices.Contains(b, v) {
			return v
		}
	}
	return ""
}

func containsAll(have, want []string) bool {
	for _, v := range want {
		if !slices.Contains(have, v) {
			return false
		}
	}
	return true
}

// tokenize splits a name into lowercase words.
func tokenize(s string) []string {
	return strings.FieldsFunc(strings.ToLower(s), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
}

// containsPhrase reports whether the words of phrase appear consecutively in
// name, allowing a plural "s" or "es" on each word ("mushroom" matches
// "cremini mushrooms").
func containsPhrase(name, phrase []string) bool {
	for start := 0; start+len(phrase) <= len(name); start++ {
		match := true
		for i, word := range phrase {
			if got := name[start+i]; got != word && got != word+"s" && got != word+"es" {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

func hashString(s string) uint64 {
	h := fnv.New64a()
	_, _ = h.Write([]byte(s))
	return h.Sum64()
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}
