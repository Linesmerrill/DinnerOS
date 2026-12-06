# Autopilot

Status: **V1 implemented on the API and in the iOS app (Phase 10); learning
from feedback and the context engine added (Phase 11).** A local,
deterministic, explainable baseline plans a week from the household's taste
profile, week context, history, what it learned from the household's
feedback, and context signals (season, holidays, order day, and calendar and
weather signals derived on the phone), and the household reviews, swaps, and
accepts it. The iPhone derives the calendar and weather signals, and Siri can
plan the week or say what's for dinner tonight. The private service (Phase 12)
comes later.

> Given a household, its behavioral history, preferences, context, a provider's
> available catalog, constraints, and optional business objectives, construct
> the best personalized **week** of meals.

Autopilot is intended to become a standalone, multi-tenant B2B API. DinnerOS will
be its first tenant.

```text
                ┌────────────────┐
DinnerOS ──────▶│                │◀────── Meal-kit company
                │  Autopilot API │◀────── Grocery retailer
                │                │◀────── Prepared-meal company
                └────────────────┘
```

## Code boundary

| Package | Role |
| --- | --- |
| `internal/autopilot` | The contract: `RecommendationProvider` and generic request/response types (catalog items, ratings, interactions, preferences, week context, fixed meals, objectives, explanations). Imports only the standard library; a test enforces that and that no recipe source is named. |
| `internal/autopilot/baseline` | The V1 implementation: hard filters, weighted signals, beam search, explanations. Hand-set weights, plus bounded learned adjustments (`learn.go`) and context calculators (`context.go`). Implements the optional `LearningReporter`. |
| `internal/recommendations` | The DinnerOS module: taste profile, week contexts, recipe attributes and overrides, proposals, HTTP handlers, and the adapter that turns recipes, ratings, plans, events, and the pantry into provider input. |

```go
type RecommendationProvider interface {
    RankMeals(ctx context.Context, req RankRequest) (RankResult, error)
    GenerateWeek(ctx context.Context, req WeekRequest) (WeekResult, error)
}
```

- DinnerOS depends only on this interface. `cmd/server` wires
  `baseline.New(baseline.Options{})`; a remote Autopilot client can replace it
  (Phase 12, `RECOMMENDATION_PROVIDER=autopilot`).
- This public repository holds the interface, the contracts, and a simple
  baseline. Competitive or tuned algorithms are never committed here, and the
  baseline's weights are defaults, not the final algorithm.
- The provider never sees DinnerOS or its recipe sources. It sees an opaque
  household ID, catalog items with generic attributes, member ratings, and
  interactions (`ordered`, `planned`, `cooked`, `skipped`).

## Pipeline

```text
Load (adapter)        → profile, week context, main-meal catalog, overrides, ratings, 26 weeks of plans,
                        52 weeks of cooked/skipped events and busy weeks, 26 weeks of feedback events,
                        low pantry items, this week's plan
        ↓
Context (adapter)     → season, US holidays, order date; the device's calendar and weather signals
        ↓
Attributes (adapter)  → per recipe: cook minutes, time band, proteins, allergens, diets, spicy, methods
        ↓
Learning (provider)   → per meal and per attribute adjustments from feedback, with recency decay
        ↓
Hard constraints      → remove candidates (nothing reintroduces them)
        ↓
Slots                 → which open days get a meal, with each day's caps, servings, and rule
        ↓
Meal scoring          → weighted, explainable signals per (meal, day)
        ↓
Week optimization     → beam search + local improvement over the week objective
        ↓
Explanation           → up to 3 reasons per pick, week messages, unfilled days
        ↓
Proposal (adapter)    → stored; the household swaps, accepts, or rejects
```

This is **not** "send every recipe to an LLM and ask what sounds good." No LLM
is used.

## Inputs

### Taste profile

One document per household, edited as seven sections. Each section records who
last changed it and when, and every change is recorded as an
`autopilot.preferences_updated` event with a diff summary.

| Section | Fields | Layer |
| --- | --- | --- |
| `taste` | liked and disliked cuisines, tags (food types), proteins | soft |
| `restrictions` | diets, allergens, excluded ingredients, cuisines, proteins, tags, no spicy | **hard** |
| `schedule` | plan days, weeknights, meals per week, default servings (null: household's), weeknight time limit | slots; soft limit |
| `cookTime` | quick and medium band limits, max long meals per week, min quick meals, avoid back-to-back long meals | soft (week objective) |
| `novelty` | `favorites`, `balanced`, `adventurous` | soft |
| `equipment` | `smoker`, `grill`, `air-fryer`, `slow-cooker`, `pressure-cooker` | enables method rules |
| `weekdayRules` | one per day: label, cuisines, tags, proteins, methods, time band, frequency | soft |

Defaults: plan Monday–Friday, weeknights Monday–Thursday, 4 meals, household
servings, no weeknight limit, bands 20/35 minutes, at most 2 long meals, avoid
back-to-back long meals, balanced novelty.

**Weekday rules** model day-specific habits such as "Taco Tuesday" or "Sunday
smoker night: chicken or pork, long cook OK":

- A meal fully matches when it matches every group the rule sets (proteins,
  methods, cuisines, tags); within a group any value matches. Partial matches
  earn partial credit.
- `every_week`: the rule's day strongly prefers matching meals, and meals that
  don't match at all get a small penalty that day.
- `at_most_once`: the rule's day prefers matching meals, but the week allows
  only one full match; a second one is penalized. The limit also covers the
  **kind** of meal the rule placed: once an Italian night is filled with a
  pasta, another pasta is penalized too, even one the catalog labeled with a
  cuisine outside the rule's tree (`north american`). Catalogs label plenty of
  pasta that way, and such a meal would otherwise escape the limit however
  plainly it repeats the same dinner. A rule whose meal has no meal category
  ("Meatloaf à la Mom") caps on its own groups alone, as before.
- `timeBand`: `quick` or `medium` prefer meals at or under that band that day;
  `long` means "a longer meal": no weeknight limit that day, and it doesn't
  count against the week's long-meal allowance. The day **prefers genuine long
  cooks** — an hour or more, or a recipe marked `LongCook` (a whole or large
  cut, see [recipe attributes](#recipe-attributes)) — then the rest of the long
  band. A meal with a known shorter cook time keeps half its rule credit and a
  small time penalty, so "Sunday smoker night" goes to a pork shoulder rather
  than a familiar 35-minute tenderloin, and still gets the tenderloin when
  nothing long is left. An unknown cook time is neutral.
- **Methods dominate.** When a rule sets methods, a meal must suit one of them
  (the recipe's method attributes, including overrides) to earn any rule
  credit, however well its proteins, cuisines, tags, or cook time match. On an
  `every_week` rule a meal that doesn't suit gets −1, so familiarity or recency
  can't carry a pot pie onto smoker night; on an `at_most_once` rule it gets 0.
  It stays soft: when no suitable meal is left, the day is still filled and the
  week says so (`rule_method_unmet`).
- Methods must be in the household's equipment. A request whose rule names a
  method missing from `equipment` is scored as if the rule had no methods.

### Week context

Per week (keyed like an ISO week; its dates follow the household's
`weekStartsOn`), all optional: `skip` the week, `busy`, `maxMinutes` (hard cap),
`servings`, `mealsPerWeek`, per-day overrides (`skip`, `maxMinutes`,
`servings`), and a free-text `note` that V1 stores but doesn't interpret.
Guests are a servings override for the week or a day, or more meals.

A busy week is about weeknights. `busy` is soft and applies only to the
profile's `weeknights`: the quick band becomes their soft limit, they allow no
long meals, and at least half of their meals should be quick. Other days keep
their usual cook-time handling, and a day whose rule has `timeBand: long`
keeps its long cook, even on a weeknight. Only `maxMinutes` or a day's
`maxMinutes` caps those days.

The three cases the household actually has — a lot on, people over, away — are
one tap each in the app (`AutopilotWeekPreset`): **Busy** sets `busy`,
**Guests** sets the week's `servings` to the household's usual plus two, and
**Away** sets `skip`. Away is exclusive, since a week with no meals can't also
be busy or have guests. A skipped week plans nothing and says so rather than
reading as an empty or failed week: the Week tab replaces **Plan with
Autopilot** with "Skipping this week", disables it in the ⋯ menu, and its
empty state is "Skipping This Week — nothing planned, on purpose" with
**Change This Week**. Generating anyway returns an empty proposal
(`week_skipped`), which the app doesn't offer for review.

### Recipe attributes

Recipes don't carry these fields, so the adapter derives them from names, tags,
utensils, allergens, and ingredient lines with small keyword rules
(`recommendations/attributes.go`). `GET .../autopilot/recipes/{id}/attributes`
shows the result and its evidence.

| Attribute | Rule |
| --- | --- |
| Cook minutes | `recipes.CookMinutes` = max(prepMinutes, totalMinutes), ignoring missing values; 0 is unknown. Sources report the two fields inconsistently (totals below prep, prep only), so neither is used alone. |
| Time band | quick ≤ `quickMaxMinutes` (20), medium ≤ `mediumMaxMinutes` (35), otherwise long. Unknown time is medium, and never passes a hard cap. |
| Proteins | keyword phrases per protein (`chicken`, `pork`, `sausage`…), ignoring non-protein uses (`chicken stock`, `fish sauce`, `egg noodles`, `green beans`). |
| Allergens | recipe allergen labels mapped to codes, plus ingredient keywords (`parmesan` → milk, `soy sauce` → soy and wheat, `oyster sauce` → shellfish). Plant milks and nut butters are handled. |
| Diets | evidence of a violation (meat or stock, seafood, dairy, eggs, honey, wheat, barley) always rules a diet out. Without evidence, a recipe needs ingredient data, or a tag that asserts the diet. |
| Spicy | a `spicy` tag or name, or a heat ingredient (sriracha, jalapeño, chili flakes…); chili powder and paprika don't count. |
| Smoker | In order: (1) a `smoker` tag or utensil always counts. (2) A dish that isn't a smoker meal never counts, matched in the name's main part before "with", "over", or "in" (so a side doesn't count): pasta shapes and noodles, ramen, soup, stew, pot pie, casserole, bake, stir-fry, fried rice, skillet, tacos, taquitos, burritos, enchiladas, quesadillas, bowls, wraps, pitas, sandwiches, sliders, burgers, pizza, flatbread, meatballs, meatloaf, patties, sausage, dumplings, gyoza, wontons, bibimbap, donburi, katsu, schnitzel. The evidence names it ("Not a smoker dish: pot pie"). (3) A whole or large cut of chicken, pork, beef, or turkey: whole chicken, bone-in chicken, legs, quarters, drumsticks, wings, spatchcock; pork shoulder, butt, tenderloin, filet, loin, chops, steak, belly, and ribs; brisket, beef or short ribs, tri-tip, chuck roast; turkey breast or legs. The cut must not be ground, sliced, diced, cubed, chopped, strips, cutlets, shredded, pulled, minced, cooked, deli, sausage, a mix, patties, crumbles, or meatballs. (4) "smoked" in the name or tags together with chicken, pork, beef, or turkey (so smoked paprika and smoked salmon don't count). Fish isn't included: smoker rules are about large meat cuts. |
| Long cook | a whole or large cut that takes a genuinely long cook, whatever the recipe's stated time: whole chicken or turkey, spatchcock, turkey breast; pork shoulder, butt, belly, and ribs; brisket, beef or short ribs, chuck roast — not tenderloins, loins, chops, steaks, wings, or drumsticks. The same cut exclusions as Smoker apply (ground, pulled, sliced…), and a dish that isn't a smoker meal (short rib ramen) doesn't count. Sent to the provider as `Item.LongCook`; a long-cook weekday rule prefers these and meals of 60 minutes or more. |
| Grill, air fryer, slow cooker, pressure cooker | keywords in the name, tags, or utensils. |
| Meal category | the kind of dinner a pairing matches on: the keyword that comes **last** in the name, then tags that point at exactly one category, then a Mexican cuisine ([Meal categories](#meal-categories)). |

Households override methods and meal categories per recipe ("good for smoker",
"this is a pasta dish": yes/no/auto), and
overrides always win. Hard-constraint heuristics are conservative: when unsure,
a recipe contains the allergen and doesn't satisfy the diet.

### Cuisines

Sources label cuisines inconsistently ("North America" next to "North
American", "East Asia" next to "East Asian"), so Autopilot reads and stores
every cuisine in one canonical form (`internal/cuisine`, decision 720):
vocabulary counts, recipe attributes, likes and dislikes, excluded cuisines,
and weekday rules.

1. Trim, lowercase, and single-space the label.
2. A known value or alias maps to its canonical value: `latin` → `latin
   american`, `middle east` → `middle eastern`, `north american` and `usa`
   → `american`, `southwest` → `southwestern`, `tex mex` → `tex-mex`.
3. Otherwise a trailing region noun becomes its adjective (`southern europe` →
   `southern european`, `central africa` → `central african`), and step 2 is
   tried again.
4. Anything else is kept as normalized.

Canonical cuisines form a small hierarchy, so choices keep their specificity:

| Value | Parent | Children in the table |
| --- | --- | --- |
| `asian` | | `east asian`, `southeast asian`, `south asian` |
| `east asian` | `asian` | `chinese`, `japanese`, `korean` |
| `southeast asian` | `asian` | `thai`, `vietnamese`, `filipino`, `indonesian` |
| `south asian` | `asian` | `indian` |
| `european` | | `southern european`, `western european`, `eastern european`, `northern european` |
| `southern european` | `european` | `italian`, `greek`, `spanish`, `portuguese` |
| `western european` | `european` | `french`, `german`, `british`, `irish` |
| `eastern european` | `european` | `hungarian`, `polish`, `russian` |
| `american` | | `southern`, `southwestern`, `tex-mex`, `cajun` |
| `latin american` | | `mexican`, `caribbean` (`cuban`, `jamaican`), `central american`, `south american` (`brazilian`, `peruvian`) |
| `middle eastern` | | `lebanese`, `turkish`, `persian` |
| `african` | | `north african` (`moroccan`), `west african`, `east african` (`ethiopian`) |
| `pacific islander` | | `hawaiian` |
| `mediterranean`, `fusion` | | |

- A recipe with no cuisine that the household never set reads as the cuisine
  its title or tags name (`cuisine.Guess`: "Carnitas Tacos" is Mexican,
  "Chicken Curry" is nothing), worked out on each read (decision 721).
- Weekday habits are learned from planned and cooked meals. Beside a day's
  clear theme, each cuisine seen at least twice on a day with 4 or more meals
  lifts that cuisine's meals by its share of the day (`dayTheme`, decision
  724).
- A recipe carries its canonical cuisines and their regions (`cuisineRegions`
  in the attributes). Likes, dislikes, exclusions, and weekday rules match
  either, so liking `european` or `southern european` covers Italian recipes,
  and excluding `asian` excludes Japanese ones. Liking `italian` doesn't match
  a recipe labeled only `southern european`: a label can't be more specific
  than its source.
- **Weekday rules match one step further**, in the other direction only: a rule
  for `italian` also matches a recipe the catalog labeled just `southern
  european`, because it could be Italian. It does not match a recipe labeled
  `french`, which shares only the broader `european` region. Catalogs label
  plenty of Italian food with the region alone, and such a recipe would
  otherwise escape both the rule and its `at_most_once` limit. Likes,
  dislikes, and exclusions keep the stricter reading above.
- Variety counts a shared cuisine as a full repeat (−0.20) and a shared region
  as a partial one (−0.10), never both: two Italian dinners repeat fully,
  Italian and French partially, Italian and Thai not at all.
- `asian` is the parent of `east asian`, not a synonym: catalogs use it for
  East and Southeast Asian dishes alike. `north america` and `north american`
  mean `american`, a standard cuisine. `mediterranean` spans regions, so it
  has no parent.
- **People only ever see standard cuisines** (`cuisine.Shown`, decision 732):
  the recipe page, Shared Recipes cards and chips, the vocabulary (every
  picker, filter, and Autopilot list), and weekday habits. Regions and unknown
  values are for matching only. A recipe stored with only a region ("Southern
  Europe") shows the cuisine its title names, or none, and still matches likes,
  exclusions, and rules for that region through `cuisineRegions`, which also
  carries every stored value the recipe doesn't show. A profile that liked a
  region before keeps it.
- Vocabulary counts roll up: a cuisine's `recipeCount` is how many recipes a
  like of it matches (American counts Southern and Cajun recipes too). Known
  values have title-case labels.
- Profiles saved before canonicalization are read canonically, and writes store
  canonical values. If merging spellings makes a stored value both liked and
  disliked or excluded, the restrictive choice wins when read.
- Tags only merge case, spacing, and a few spellings missing a space
  (`familyfriendly` → `family friendly`). The rest are distinct labels, not
  synonyms.

### Food types

Catalog tags mix real food characteristics ("One Pot", "Kid Friendly",
"Spicy") with the source's own bookkeeping ("SEO", "dinners"). Only the first
kind is offered as a choice, so `recommendations/tags.go` hides the rest:

1. **A denylist of internal tags**, matched on the canonical value:
   `seo`, `dinner`, `dinners`, `lunch`, `lunches`, `breakfast`, `breakfasts`,
   `grocery`, `sides`, `lto`, `deals-of-theweek`, `static-position`,
   `ineligible-reco`, `free-addon`, and `quick prep internal`. These name a
   meal slot, a catalog shelf, a merchandising slot, or a pricing rule — never
   what the food is like.
2. **Anything on more than 90% of the catalog** (`NearUniversalTagShare`). A
   tag that matches nearly every recipe filters nothing.

Hidden tags are dropped in `buildVocabulary`, before the 60-option cap, so
hiding one frees a slot for a real choice. That is the single place the menu's
Food Types chips, the Autopilot vocabulary, and the weekday-rule and taste
pickers all read, so they agree by construction.

**Hiding changes only what is offered.** Canonicalization, validation, stored
profiles, and tag matching are untouched: a household that already likes or
excludes a hidden tag keeps working, and `?tag=` still filters by it. Labels
keep today's spelling — the most common one the catalog uses.

### History

| Signal | DinnerOS source | Generic input |
| --- | --- | --- |
| Ratings and feedback tags | `recipe_ratings` (every member) | `Rating{itemId, memberId, score, tags}` |
| Order history | `recipes.orderWeeks` | `ordered` interactions |
| Planned meals, weekday affinity | `weekly_plans` entries, previous 25 weeks | `planned` interactions with a day |
| Cooked and skipped | `recipe.cooked` / `recipe.skipped` events, 52 weeks | `cooked` / `skipped` interactions, a skip carrying its `reason`, `at`, and whether its week was marked busy |
| Swapped out | `meal.swapped` (`previousRecipeId`, not the meal swapped in), 26 weeks | `swappedOut` interactions |
| Left out or removed | `meal.rejected`; `recipe.unplanned` with origin `autopilot` | `rejected` interactions |
| Accepted | `recipe.planned` with origin `autopilot` | `accepted` interactions |
| Looked at | `recipe.viewed`, except on the plan | `viewed` interactions |
| Ratings over time | `recipe.rated` with its score | `rated` interactions |
| Learning reset | the latest `autopilot.learning_reset` | `Input.LearningSince` |
| This week's plan | `weekly_plans` for the week | fixed meals (occupy days, count toward meals and variety) |
| Pantry running low | pantry items with status `low` | `context.pantryLow` |
| On hand | in-stock pantry items that aren't staples or spices, weighted: frozen or meat 1, produce 0.7, dairy 0.5, bread 0.4, the rest 0.2, +0.3 when expiring within 5 days | `context.onHand` (the `pantry` signal, weight 0.30, reason "Uses your frozen ground pork and your poblano peppers") |
| Use these ingredients | the week's chosen pantry items (`autopilot_use_ingredients`) that are still In Stock and not expired | `context.onHand` entries with `Chosen`, `ChosenName`, and `NeedsMore` (the `chosen` signal, [below](#use-these-ingredients)) |

## Hard constraints

Applied before scoring. Business objectives and weights can never reintroduce a
removed meal (tested by giving a forbidden meal every advantage).

- no authored serving sizes (it can't be planned)
- any member tagged it `never-again`
- contains a household allergen
- doesn't satisfy every household diet
- excluded cuisine (or a region its cuisine belongs to), protein, or tag; an
  excluded ingredient word (`mushroom`
  excludes "cremini mushrooms"); spicy when "no spicy" is set
- over the week's or day's `maxMinutes`, or unknown cook time under a cap
- already in this week's plan (a recipe appears at most once a week)
- add-ons (sides, desserts) aren't dinner candidates. They reach a week as
  [pairings](#add-on-pairings), and an add-on entry shares its meal's day
  without taking it or counting as a meal

## Meal score

`score = Σ weight × signal` for a meal on a day. Every pick returns its
signals.

| Signal | Range | Definition | Weight |
| --- | --- | --- | --- |
| `rating` | −1…1 | (mean household score − 3) / 2 | 0.30 |
| `feedback` | −1…1 | make-again +0.6, kid favorite +0.4, great leftovers +0.2, kids disliked −0.4, too spicy −0.3, too bland −0.2, too much work −0.3 (−0.6 on weeknights) | 0.20 |
| `familiarity` | 0…1 | log₂(1 + ordered + planned + cooked) / log₂ 9 | 0.10 |
| `conversion` | −1…1 | 2 × (cooked + 1) / (cooked + skipped + 2) − 1, counting only skips that were about the meal. A skip whose reason was `ate-out`, `missing-ingredients`, or `no-time` is left out of both sides: it is evidence of neither. A skip with no reason, `not-in-the-mood`, or `other` counts as before | 0.10 |
| `recency` | −1…0.3 | nearest week had: ≤1 → −1, 2 → −0.6, 3 → −0.4, 4 → −0.25, ≤8 → −0.1; ≥10 weeks for a familiar, well-rated meal → +0.3 | 0.25 |
| `rotation` | −1…0 | [the rotation](#the-rotation): a meal had before waits on its kind's stack: −1 just had, rising to −0.5 as other meals of its kind are had (or with time), then 0 on its turn; never had → 0 | 1.00 |
| `weekdayAffinity` | 0…1 | share of the meal's planned days that were this weekday (needs 2) | 0.10 |
| `taste` | −1…1 | liked cuisine +0.4, tag +0.4, protein +0.3; each disliked −0.5 | 0.25 × (1 + (1 − confidence)) |
| `rule` | −1…1 | the day's rule: matched groups / set groups; −0.3 for no match on an every-week rule. When the rule sets methods and the meal suits none: −1 on an every-week rule, 0 on an at-most-once rule, whatever else matches | 0.45 |
| `timeFit` | −1…1 | under the day's soft limit: 0.5 + 0.5 × (1 − minutes/limit); over: −2 × overage/limit. On a long-cook rule day: a genuine long cook (≥ 60 minutes or `LongCook`) +1, other long meals +0.5, a known shorter cook −0.5 (and its `rule` value is halved), unknown 0 | 0.20 |
| `novelty` | −0.6…0.6 | new meal: favorites −0.6, balanced +0.1, adventurous +0.6; familiar: favorites +0.2, adventurous −0.1 | 0.15 |
| `servingsFit` | −1…0 | when no authored size feeds the day's servings: −shortfall/servings | 0.25 |
| `pantry` | 0…1 | ingredients running low it uses, /2 | 0.05 |
| `chosen` | 0…2 | [use these ingredients](#use-these-ingredients): +1 for each chosen ingredient it uses, +0.5 when the recipe needs more of it than the pantry has. Left out when 0, and 0 for a meal had within 2 weeks | 0.75 |
| `avoid` | −1…0 | a previous pending proposal's meal (regenerate) | 0.35 |
| `learned` | −1…1 | [learning from feedback](#learning-from-feedback), never more than half the meal's `taste` contribution in the other direction | 0.10 |
| `context` | −1…1 | [context calculators](#context-engine), clamped sum | 0.15 |
| `objective` | ±0.2 | tenant business boost (DinnerOS sends none) | 1 |

### Use these ingredients

The household can pick up to 10 pantry items to use this week
(`.../weeks/{week}/use-ingredients`, decision 773). Each one that is still In
Stock and not expired reaches the provider as an `OnHand` with `Chosen` set.

- A meal using a chosen ingredient gets the `chosen` signal: 1 for each one it
  uses, capped at 2, times weight 0.75. That is well above the `pantry` weight
  (0.30), so it outranks an otherwise similar meal.
- When the recipe's amount of it compares with the pantry's (same unit, or
  one that converts the way cooking deducts it), a recipe that needs more than
  they have is listed in `NeedsMore` and gets 0.5 for it. An unknown amount
  gets the full 1.
- A meal had (ordered, planned, or cooked) within 2 weeks of the planned week,
  or planned within 2 weeks after it, gets no `chosen` signal, so the boost
  never brings back a dish they just had.
- A chosen ingredient is never counted by the `pantry` signal, boosted or not.
- The reason `useIngredient` ("Uses your asparagus and chives") is put first,
  ahead of the day's rule, so the card's subtitle says it.

### The rotation

Rating, familiarity, and habit all favor meals already had, so on their own
the same favorites win every week and each win makes them likelier next time.
The rotation breaks that loop: every meal the household orders, plans, or
cooks goes to the bottom of its kind's stack and comes back only after enough
other meals of that kind have been had since.

- A meal's kind is the most specific thing it is: its dishes ("taco"), else
  its meal categories ("pasta"), else its cuisines, else the whole library. A
  pasta waits for other pastas, not tacos; with several kinds at that level,
  the least-turned one counts.
- Its turn comes when `min(meals of its kind − 1, 6)` other meals of its kind
  have been had since, so a kind of three cycles through all three, or 16
  weeks after it was last had, for a kind the household rarely has.
- Until then its signal is −1 rising to −0.5, worth more than a five-star
  favorite's rating, feedback, and familiarity together; on its turn it is 0,
  like a meal never had.
- Meals had by the planned week count, and so do coming weeks before it.
  Skips and weeks after it don't (those space meals through `recency`).

The day's soft limit is, in order: none on a long-cook rule day, the quick band
on a busy week's weeknights, the day's rule band, or the weeknight limit on
weeknights. Servings are the smallest authored
size that feeds the day's servings (day override, week override, profile, then
household default).

**Cold start.** `confidence` = min(1, (ratings + interactions) / 40). Below 0.3
the proposal is marked `coldStart` with a message. History signals are zero, so
the taste weight, doubled at zero confidence, and catalog attributes (cook
time, rules, variety) decide, and ties break with the seed rather than always
the same meals.

## Week objective and search

```text
objective = Σ meal scores
          − 0.20 per pair of meals sharing a cuisine (their own)
          − 0.10 per pair sharing only a cuisine region (Italian and Greek are both southern european); never on top of the cuisine penalty
          − 0.20 per pair sharing a meal category (two pastas, whatever their cuisine labels say)
          − 0.15 per pair sharing a protein
          − 0.35 per long meal beyond maxLongPerWeek, and per long meal on a busy week's weeknight (long-cook rule days exempt)
          − 0.25 per pair of long meals on adjacent days (when avoidConsecutiveLong)
          − 0.35 per quick meal the week can no longer fit to reach minQuickPerWeek
          − 0.35 per quick meal a busy week can no longer fit to make half its weeknight meals quick
          − 0.40 per extra full match of an at-most-once rule
          − 0.20 per new meal beyond the novelty budget (favorites 20%, balanced 50%, adventurous 100%)
          − 1.00 per open day left without a meal
```

1. **Days.** Requested meals = context `mealsPerWeek` or the profile's.
   Meals already in the plan count. Open days are plan days minus skipped days
   and days that already have an entry. When there are more open days than
   meals, days with rules come first (every-week before at-most-once), then
   the weekdays the household plans most, then week order.
2. **Beam search** over days, most constrained day first (fewest candidates).
   Each partial week tries its 40 best candidates for the day; the beam keeps
   16 weeks, first the best week for each distinct cook-time and rule pattern,
   then the best of the rest, so interchangeable meals can't crowd out
   different arrangements.
3. **Local improvement.** Replace one day's meal with an unused candidate, or
   swap two days' meals, whenever that raises the objective, until nothing
   does. This recovers arrangements such as alternating long cooks.
4. The proposal returns the objective's breakdown (`meals`, `variety`,
   `cookTime`, `rules`, `novelty`, `total`), and each pick's week penalties as
   signals (`variety`, `cookTimeMix`, `ruleFrequency`, `noveltyBudget`) when
   non-zero.

**Swap** uses `RankMeals` for the slot's day with the plan's entries and the
other proposed meals as fixed, so the next best alternative honors the same
constraints, variety, cook-time mix, and rule frequency. It excludes the current
meal and every meal already swapped out of that slot (up to 20).

## Explanations

Each pick has up to three standard reasons (`{code, text}`): the day's rule
and time-cap reasons first, then the largest positive contributions. Every
learned and context adjustment that moves the score is then added too, even a
negative one, displacing the smallest standard reasons when there would be
more than five. The app joins them with " · ".

| Code | Example |
| --- | --- |
| `useIngredient` | Uses your asparagus / Uses your asparagus and chives: always first |
| `rule` | Sunday smoker night · Pork · Long cook OK: the label only when the meal suits the rule's method, or fully matches a rule without methods. A partial match lists only what matches ("Mexican"); a meal that misses the method has no `rule` reason |
| `busyWeek` | Quick for your busy week (15 min), on weeknights only |
| `dayLimit` | Ready in 12 min for Wednesday: a day's cap, or the week's cap on other days |
| `rating` | You rated this 5★ / Rated 4.5★ by your household |
| `feedback` | Marked make-again / A kid favorite / Great leftovers |
| `familiar` | A household regular (6 times) |
| `notRecently` | Haven't had it in 13 weeks |
| `conversion` | You usually cook it when it's planned |
| `weekday` | Often on Tuesdays |
| `taste` | You like Mexican |
| `weeknight` / `quick` | 25 min, easy for a weeknight / Ready in 18 min |
| `new` | Something new to try |
| `guests` | Serves 6 for your guests |
| `pantry` | Uses up the cilantro running low |
| `fit` | fallback: Ready in 30 min |
| `learnedMeal` | You swapped this out twice recently / You left this out once recently / You kept it when Autopilot suggested it / You've looked at it 3 times lately |
| `learnedTaste` | You've been choosing more Mexican food lately / You've been skipping long cooks lately |
| `busySkips` | Often skipped on busy weeks |
| `season` | A warming dinner for winter / A cozy dinner for fall / Grill season / A light dinner for summer |
| `holiday` | Something special for Thanksgiving / An easy night in Thanksgiving week / A cookout for Labor Day |
| `weekday` | Sunday has time for a longer cook |
| `orderDate` | Fresh from Saturday's order / Late in the week after Saturday's order |
| `calendar` | Quick for your busy Wednesday evening / Fits the 1 hr 30 min you have free Tuesday evening / Free Saturday evening, time for a longer cook |
| `weather` | Cold and rainy Tuesday, comfort food / Hot Wednesday, something lighter / Soup on a hot Wednesday |

A pick can also carry **badges** (`badges` on each slot): a short label, an SF
Symbol, and a sentence the app shows when the badge is tapped. `weather` marks
a meal the day's forecast favors — comfort food on a cold, rainy, or snowy day
("Cold and rainy", "Snowy", "Cold", "Rainy"), something lighter on a hot one
("Hot") — whether or not the weather is its strongest reason, so a pick whose
top reason is its cook time still says it suits a rainy
Tuesday. Meals the weather counts against (soup on a hot day, grilling in the
rain) get no badge. The server writes the words, so they change with an API
deploy; the app shows the first badge over the card's photo and every badge in
the review, with Apple Weather's attribution in the explanation.

Week messages explain shortfalls gracefully: `week_skipped`, `empty_catalog`,
`week_full`, `not_enough_candidates` ("Only 3 quick recipes (≤20 min) match;
planned 3 of 5 nights."), `not_enough_days` ("Only 4 days are open this week;
planned 4 of 5 meals."), `rule_method_unmet` ("No smoker-friendly recipe fits
Sunday; picked the best alternative.", or "Sunday's smoker-friendly recipes
didn't fit this week; picked the best alternative." when suitable ones lost to
the rest of the week), `already_planned`, `cold_start`, `holiday`
("Thanksgiving is Thursday: something special that day, easy nights around
it."), and `device_context` ("Planned around your calendar and the
forecast."). Days that
couldn't be filled are listed as `unfilled` (`no_candidates`,
`no_quick_candidates`).

## Determinism and tuning

- The same inputs, attempt, and model version always give the same week. The
  catalog, ratings, and history are normalized and ordered internally, so their
  order doesn't matter (tested). Ties break with an FNV-1a hash of
  household ID, week, attempt, model version, and item ID. Learning sorts
  the interactions it uses before summing, and a test shuffles history and
  catalog with learning and every context signal present.
- `modelVersion` (`baseline-2026.12`) is stored on every proposal and event.
  `inputsHash` fingerprints the provider request, so identical inputs can be
  recognized.
- **Tuning:** change `baseline.DefaultWeights` (or pass `Options.Weights`) and
  bump `ModelVersion`. The baseline tests pin behavior (hard constraints,
  rules, cook-time mix, busy weeks, determinism) rather than exact scores, so
  small weight changes only need the few signal-value tests updated.
  `BenchmarkGenerateWeek` checks speed.
- The baseline's learning is a small, bounded, explainable adjustment on top
  of hand-set weights. Tuned or proprietary weights belong behind the same
  interface in a private implementation, calibrated from the events below.

## Proposals, swap, accept

Proposals are separate from plans: suggestions don't appear in the grocery
list or in other members' plans until they're accepted, and `recipe.planned`
stays a fact about real plans.

```text
                generate (again: previous pending → week.rejected "regenerated")
                   │
                   ▼
   ┌──────────── proposed ──── swap (version+1, meal.swapped)
   │               │
   │ reject        │ accept {version, excludeSlotIds}
   ▼               ▼
rejected        accepted ──▶ draft plan gains entries (origin autopilot, proposalId)
```

- One proposal per household and week (`autopilot_proposals`); generating
  replaces it with a new ID. A finalized plan can't be generated, swapped, or
  accepted (`409 plan_finalized`); reopen the week first.
- Generating keeps what's already planned: days with entries aren't planned
  and those meals count toward the week.
- Swap, accept, and reject send the proposal's `version`; a stale version is
  `409 proposal_changed`.
- Accept adds every non-excluded meal to the draft plan in one atomic change.
  A meal whose day now has an entry (`dayTaken`) or whose recipe is already in
  the week (`alreadyPlanned`) is skipped and reported, never replaced. The
  proposal is claimed before the plan changes and reopened if the change fails,
  so two members can't both add it.
- Accepted entries are ordinary plan entries: members edit or remove them as
  usual, and generating again treats them like manual entries.

## Try something similar

A proposal's swap replaces a *suggestion*. **Try Something Similar** replaces
a meal already on the plan — "that doesn't sound good, let's try something
else" — from the meal's own long-press menu on the Menu tab, in Your Meals
and in By Day.

```text
planned meal ──▶ GET .../weeks/{week}/entries/{entryId}/alternatives
                   │  RankMeals for the meal's day, the rest of the week fixed
                   │  (restrictions, never-include, day cap, variety, cook-time mix)
                   ▼
                 re-rank by similarity to the meal being replaced
                   ▼
                 3 candidates, each with its reasons ("Also Thai · 30 min")
                   │  "show me others" → the same call with seen=…
                   ▼
                 POST .../weeks/{week}/entries/{entryId}/swap {recipeId}
                   ▼
                 the entry keeps its ID, day, and note; the grocery list follows
```

**Candidates are not a second recommender.** The same `RankMeals` call a
proposal swap makes ranks the day, with the entry itself left out (so its day
is open and its own cuisine no longer counts against variety) and every other
meal in the week fixed. Everything hard — diets, allergens, excluded
ingredients, cuisines, proteins, tags, never-again meals, the day's time cap —
is enforced there, once. Excluded outright: the meal itself, everything else
planned that week, every meal swapped away from that week (`meal.swapped`
`previousRecipeId`), and whatever the member has already been shown (`seen`).

**Similarity** is a weighted sum over the recipe attributes Autopilot already
derives (`AttributesOf`), each facet scored 0–1:

| Facet | Weight | Score |
| --- | --- | --- |
| Protein | 0.30 | how much the protein sets overlap (Jaccard) |
| Cuisine | 0.25 | 1 for a shared cuisine, 0.5 for a shared region ("italian" and "greek" are both southern european) |
| Meal category | 0.20 | 1 for a shared category (two pastas, two curries) |
| Tags | 0.15 | how much the tag sets overlap (Jaccard) |
| Cook time | 0.10 | 1 for the same band, then falling with the minutes apart (0 at 45 minutes) |

A facet **neither** recipe describes is unknown rather than different and
scores 0.5, so a thin library isn't punished for missing data; a facet only
one side has is a miss. The offer is ordered by `0.65 × similarity + 0.35 ×
fit`, where fit is the candidate's position in the provider's own ranking
(its score is unbounded, its rank isn't). A candidate at 0.35 or more reads
as "similar"; when none reaches that, the best fits for the day are offered
with the `no_similar` message rather than nothing. `seen_all` means the
member has been shown everything that fits; `no_alternatives` means the
library has nothing else for that day.

Reasons come from the facets that matched, at most three ("Also Thai", "Also
chicken", "30 min"), followed by the provider's own top reason for the day.

**What a swap keeps:** the entry and its ID, the day, the note, and the
servings (the nearest authored size when the new recipe isn't made in the
entry's). The rest of the week is untouched. The old recipe's protein
customizations are dropped — they name ingredient lines the new recipe
doesn't have. The grocery list is derived from the plan on every read, so it
follows with no invalidation.

**Refusals:**

| Case | What happens |
| --- | --- |
| Finalized week | `409 plan_finalized`, for both the offer and the swap. The grocery list is already out and the household may have shopped; reopening the week to draft is a deliberate act, and the app offers that instead of silently changing what was ordered. |
| Meal already cooked | `409 meal_cooked`. Swapping would rewrite what the household actually did; remove the entry instead. |
| Add-on entry | `400`: an add-on goes with its meal, not on its own. |
| Unscheduled meal | `400`: alternatives are ranked for a day, so give the meal one first. |
| Without `plan.edit` | `403`, like every other plan change. The iOS menu hides the action. |

**Learning.** Applying a swap records `meal.swapped` (the dropped meal as
`previousRecipeId`, with `entryId` and no proposal) and `recipe.planned` with
origin `autopilot`. Learning already reads those as `swappedOut` for the meal
that was dropped and `accepted` for the one chosen, so "not this one" teaches
the same thing whether it's said to a suggestion or to the plan.

**Only the household's own library.** Candidates come from the household's
catalog, never straight from the global recipe catalog: a plan entry must
point at a recipe the household owns, and adding one from the catalog is a
copy (`AddFromCatalog`) with its own ID, which changes the library rather than
just this week. Browsing the catalog is a separate, deliberate flow (**Try
Something Else** on the Menu tab), and a catalog recipe added there becomes an
ordinary library recipe that the next ask for alternatives can offer.

## Add-on pairings

Households pair things with dinner: garlic bread with pasta, crackers with
soup. Autopilot learns those pairs and offers them with the meal, from two
sources — the household's **rules**, and what it **usually has** — and adds
them as an add-on plan entry or a grocery line.

```text
main meal ──▶ meal category (pasta) ──┬─▶ rules      → "Your rule for pasta"
                                      └─▶ history    → "You usually have it with pasta"
                                                ↓
                             accept ──┬─▶ add-on recipe → plan entry, same day, origin autopilot
                                      └─▶ grocery item  → the week's grocery list
```

### Meal categories

Recipes don't carry a "kind of dish", so it is derived at read time from the
name, then tags, then cuisines. The list is closed and small, and lives in the
[vocabulary](#vocabulary) with a recipe count:

| Category | Label | Keywords (plurals match) |
| --- | --- | --- |
| `pasta` | Pasta | pasta, spaghetti, penne, rigatoni, linguine, fettuccine, cavatappi, macaroni, mac & cheese, lasagna, ravioli, tortellini, gnocchi, orzo, ziti, carbonara… |
| `soup` | Soup, stew & chili | soup, stew, chowder, bisque, gumbo, broth, pho, minestrone, pozole, chili con carne, chili verde, and `chili` as the last word |
| `salad` | Salad | salad |
| `tacos` | Tacos & Mexican | taco, burrito, enchilada, quesadilla, fajita, tostada, flauta, taquito, nacho, chimichanga, tamale; or a Mexican/Tex-Mex cuisine |
| `curry` | Curry | curry, curried, masala, korma, vindaloo, dal |
| `bowl` | Rice & grain bowls | bowl, fried rice, bibimbap, donburi, poke |
| `stir-fry` | Stir-fry & noodles | stir fry, lo mein, chow mein, ramen, yakisoba, udon, soba, pad thai, noodle, vermicelli |
| `sandwich` | Burgers & sandwiches | burger, sandwich, sando, wrap, pita, slider, panini, hoagie, gyro, banh mi |
| `pizza` | Pizza & flatbread | pizza, flatbread, calzone |

- **The last keyword wins**, because English dish names end with the dish:
  "Spicy Beef Taco Rigatoni" is pasta, "Chicken Noodle Soup" is soup, "Chicken
  & Greek Salad Pita Pockets" are sandwiches, and "Saucy Beef Burrito Bowls"
  are bowls.
- `chili` counts only as the name's last word, so "Turkey & Bean Chili" is a
  soup and "Sweet Chili Pork Bowls" is not.
- Without a keyword, tags decide when they point at exactly one category
  (`soup-salad` is ambiguous and ignored), then a Mexican or Tex-Mex cuisine.
- The heuristic gives at most one category. A household can override any of
  them per recipe (yes/no/auto), exactly like cooking methods, and overrides
  decide what history is counted under.
- Categories also feed **week variety**: they reach Autopilot as
  `Item.MealCategories`, and a week pays −0.20 per pair sharing one. That is
  what stops two pastas landing in the same week when their cuisine labels
  differ or are missing ([week objective](#week-objective-and-search)).

### Learned pairings

The unit is an **ISO week**: a week's main meals give their categories, and
the add-ons ordered or planned that week are its add-ons. Order weeks
(`recipes.orderWeeks`) and planned weeks (plan entries) are merged, each week
counted once, and the week being planned is left out.

For a category C and an add-on A:

```text
together      = weeks with C and A
confidence    = together / weeks with C
otherRate     = (weeks with A − together) / (weeks without C)
baseRate      = weeks with A / weeks with a main meal
lift          = confidence / baseRate
```

A pairing is suggested when **all** of these hold:

| Threshold | Value | Why |
| --- | --- | --- |
| `together` | ≥ 3 weeks | one or two weeks is a coincidence |
| `confidence` | ≥ 0.5 | it happens with most of those meals |
| weeks without C | ≥ 4 | something to compare against |
| `confidence − otherRate` | ≥ 0.2 | **the pairing is about C**, not a weekly habit |

The last row is the important one. Raw confidence is inflated for an add-on
the household orders nearly every week whatever it eats — imported meal-kit
add-ons collapse many weekly menu aliases into one recipe, so a single add-on
can carry an order week for most weeks in the history. In the owner's own
history, "Garlic Bread" has 203 unique order weeks out of 230 weeks with a
main meal (an 88% base rate), so its confidence is 0.88–1.00 for *every*
category and its lift never exceeds 1.13. Only pasta stands out, and only
because the comparison is against the weeks without pasta:

| Category | together | category weeks | confidence | rate without the category | qualifies |
| --- | --- | --- | --- | --- | --- |
| pasta | 186 | 195 | 0.95 | 0.49 | **yes** |
| tacos | 170 | 186 | 0.91 | 0.75 | no |
| bowl | 87 | 97 | 0.90 | 0.87 | no |
| soup | 70 | 80 | 0.88 | 0.89 | no |
| stir-fry | 77 | 87 | 0.89 | 0.88 | no |

So the household is offered garlic bread with pasta, and not with everything
else it eats. Grocery items are never learned (nothing records that crackers
were bought for a soup); they come from rules.

### Pairing rules

The profile's `pairings` section is a list of at most 20 rules, each with a
stable `id`:

```json
{
  "id": "66e5a1f2c3b4a5d6e7f80f01",
  "label": "Pasta night",
  "when": { "mealCategories": ["pasta"], "cuisines": [], "tags": [], "proteins": [] },
  "add": { "kind": "recipe", "recipeId": "66e5…", "recipeName": "Garlic Bread", "groceryItem": null },
  "frequency": "always"
}
```

- A meal matches when it matches **every** group the rule sets; within a group
  any value matches, and cuisines match a recipe's cuisines or their regions —
  the same rule as weekday rules. A rule needs at least one condition.
- `add` is exactly one of an add-on `recipeId` (an add-on of this household
  that has serving sizes; its name is stored for display) or a `groceryItem`
  (`{name, quantity?, unit?}`, at most 60 characters, an ingredient unit).
- `frequency: always` is included with a proposed meal unless the member takes
  it out; `suggest` is offered.
- Two rules can't repeat the same meals and item. Changes are tracked like
  every other section (who changed it, when, and an
  `autopilot.preferences_updated` diff of added and removed rules).
- `PUT .../profile` (onboarding) **keeps** the pairing rules when it doesn't
  send them, unlike the other sections: rules are made from suggestions, not
  in onboarding.

### Suggestions and what a member can do

Per planned main meal, at most 3 pairings: rules first (`always`, then
`suggest`, in rule order), then learned ones by confidence. A target appears
once, and a rule shows the learned confidence when history backs it.

Already in the week, so not offered:

- an add-on **planned on that meal's day** (the same add-on on another day
  still is: two pasta nights can both have garlic bread);
- a grocery item already on the week's list for a meal that is still planned,
  or one a planned recipe already uses as an ingredient;
- anything dismissed for that meal this week.

| Action | What happens |
| --- | --- |
| Accept | An add-on becomes a plan entry on the meal's day, with the smallest authored size that feeds the meal (`origin: autopilot`); a grocery item joins the week's list. Accepting again adds nothing (`alreadyAdded`). |
| Dismiss | Hidden for that meal this week. |
| Make it a rule | A learned pairing becomes a household rule for its meal category. The same add-on for a second category joins the rule it already has (`merged`). |

### Grocery items on the list

Accepted grocery items are kept per week (`autopilot_week_pairings`) and
join the grocery list through planning's extras hook, keyed like an
uncatalogued ingredient (`name:club crackers`), so the pantry, check-offs, and
the Walmart handoff treat them like any other line. Each carries its
provenance in `extras[]` ("Club crackers for Chicken Noodle Soup"), and an
item leaves the list when its meal is unplanned, without being deleted.

### In a proposal

Generating (and swapping) stores each slot's pairings on the proposal, so the
review screen can ask "Add Garlic Bread?" without another round trip.
`always` rules arrive `included: true`. Accepting adds the meals and their
pairings in one atomic change; `pairingIds` chooses exactly which to add, and
leaving the field out means the included ones. A pairing whose slot is
excluded is dropped, and one whose add-on is already planned that day or can
no longer be planned is reported in `pairingsSkipped`.

## Events and learning signals

Everything is recorded in `events` ([database.md](database.md#behavior)).
Autopilot types are server-observed; clients can't send them.

| Type | When | Payload |
| --- | --- | --- |
| `week.generated` | a proposal is generated | `{proposalId, modelVersion, attempt, requested, planned, unfilled, candidates, coldStart?, replacedProposalId?}` |
| `meal.swapped` | a slot's meal is swapped, or a planned meal is swapped for something similar (`recipeId` = new meal) | `{proposalId, slotId, day, date, previousRecipeId, modelVersion, swapNumber}`; a planned meal's swap carries `entryId` and no `proposalId` |
| `week.accepted` | a proposal is accepted | `{proposalId, modelVersion, planned, added, excluded, skipped, swaps}` |
| `meal.rejected` | a meal was left out when accepting (`recipeId`) | `{proposalId, slotId, day, date, modelVersion}` |
| `week.rejected` | dismissed, or replaced by generating again | `{proposalId, modelVersion, planned, swaps, reason}` |
| `autopilot.preferences_updated` | a profile section changed | `{sections, changes: [{field, added?, removed?, from?, to?}]}` |
| `autopilot.week_context_updated` | a week context changed or was cleared (`week`) | `{changes?, cleared?}` |
| `autopilot.recipe_override_updated` | a method or meal-category override changed (`recipeId`) | `{method` **or** `category, value: yes/no/auto, previous}` |
| `autopilot.learning_reset` | a member reset what Autopilot learned | `{adjustments}` |
| `pairing.suggested` | a pairing was offered with a meal (`recipeId` is the meal) | `{key, kind, source, frequency, mealCategory?, ruleId?, confidence?, entryId?, proposalId?, slotId?, day?}` |
| `pairing.accepted` | a pairing was added to the week | the same, plus `{addedEntryId?, groceryItemId?}` |
| `pairing.dismissed` | a pairing was dismissed, or left out when accepting | the same, plus `{reason: dismissed/excluded}` |
| `pairing.rule_created` | a learned pairing became a rule | `{ruleId, key, kind, mealCategory, frequency, confidence?, merged?}` |
| `meal.customized` | a member swapped or doubled a planned meal's protein (`recipeId`, `week`) | `{entryId, changes: [{ingredientKey, from, to}]}` |

`meal.customized` is recorded but not yet learned from. It's a direct
preference signal for a later model: a household that always swaps pork for
chicken is saying something its taste profile doesn't, and repeated doubling
says the portions are too small.

Plan entries carry `origin` and `proposalId`. `recipe.planned` includes
`origin` and `proposalId`, and `recipe.unplanned` includes `origin`, so
`recipe.cooked` and `recipe.skipped` (which carry `entryId`) join back to the
Autopilot meal and proposal that produced them.

What the baseline [learns from](#learning-from-feedback), and what is left
for a later model:

| Signal | Use | Learned today |
| --- | --- | --- |
| Swaps: meal out, meal in, day, swap number | the meal swapped out steers away; per-feature pairs (what was preferred over the pick, on which day) | meal out only |
| Accepted vs. excluded meals | pick-level acceptance labels | ✅ |
| Rejected weeks | week-level acceptance labels | no: `week.rejected` doesn't name the meals, and the replaced proposal is gone |
| Cooked / skipped | attribute affinities; busy-week skips | ✅ |
| Removing an accepted entry (`recipe.unplanned` with origin autopilot) | late rejection | ✅ |
| Views | interest in a meal | ✅ (small) |
| Ratings over time (`recipe.rated`) | attribute affinities with recency | ✅ |
| Protein swaps and doubling (`meal.customized`) | "always swaps pork for chicken", portions | no |
| Preference diffs with timestamps | which stated preferences change and when | no |
| Recipe method and meal-category overrides | corrections to the attribute heuristics | no (overrides apply directly) |
| Pairings suggested, accepted, dismissed, and made into rules | which add-ons a household really wants with which meals, and where the learned thresholds sit | no |
| Signals and model version on every stored proposal | the features behind each decision, for offline calibration | no |

## Success metrics

Computed from `events`:

- **Week acceptance rate** (primary): `week.accepted` with `swaps ≤ 1` over
  `week.generated`, per `proposalId`.
- **Meal swap rate:** `meal.swapped` per planned meal in `week.generated`.
- **Recommendation conversion:** `recipe.cooked` whose `entryId` belongs to an
  autopilot entry, over autopilot entries added.
- Average rating of accepted meals, repeat satisfaction, novelty acceptance
  (new meals accepted), and skip rate of autopilot entries.

## Performance

Generation reads the whole main-meal catalog (at most 2000 recipes, without
steps or nutrition), the household's ratings, 26 weeks of plans, 52 weeks of
cooked and skipped events, 26 weeks of feedback events (at most 5000, newest
first), busy weeks, and low pantry items, with nothing cached. The feedback
and busy-week reads run alongside the plan and outcome reads. Measured
locally: about 65 ms end to end for 500 synthetic recipes through MongoDB and
HTTP. On a copy of a real 464-recipe catalog with 26 weeks of realistic
history (plans, cooks, skips, swaps, rejections, 650 views, 60 ratings),
`Service.Generate` went from a 146 ms median before learning and context to
156 ms after (the provider itself is about 9 ms of that, over 2,200
interactions). The baseline alone plans a 500-recipe, 5000-interaction week
in a few milliseconds (`BenchmarkGenerateWeek`).

## iOS

| Flow | Where | What happens |
| --- | --- | --- |
| Onboarding | Offered once on the Week tab's first visit while the profile isn't configured; also **Set Up Autopilot** (**Run Setup Again** once set up) in the Week menu (⋯) and Preferences (`AutopilotOnboardingView`, `AutopilotOnboardingSteps`) | **Three** one-screen questions, opening straight on the first, with a progress bar and a "2 of 3" count, and every screen answered by tapping tiles rather than reading: **What do you like?** (a grid of cuisine tiles, each a real catalog photo under a scrim — tap to like, again for "no thanks", again to clear, or long-press to pick), **Anything to avoid?** (allergen and diet tiles, each with its own SF Symbol, plus one "Add an ingredient" field), and **How do your weeks look?** (seven night tiles — the nights picked are the dinners Autopilot plans, so meals per week follows the count). The grid offers the specific cuisines people recognize, using a region only when nothing under it has enough recipes, and every tile gets a distinct photo — a plain tinted tile when none is left (#334, #335). A symbol the app doesn't know falls back to a neutral glyph, and a test checks every symbol is real (#337). At most one subtitle line per screen; longer explanations sit behind an info button. **Skip** is in the nav bar on every step and keeps that section's server defaults; **Set Up Later** is on the first step. **Finish** saves every section with one `PUT` and offers **Plan My Week**, plus a quiet **Fine-tune Autopilot** row. Setup no longer asks for meals per week, servings, the cook-time mix, equipment, weekday rules, novelty, or pairings — they keep the API's defaults and live in Preferences (#330, #337). |
| Plan and review | Week → **Plan with Autopilot** row or ⋯ menu; **Autopilot suggested N meals → Review** (`WeekAutopilotSection`, `ProposalReviewView`) | Generates the shown week and opens the review: `messages` as notes, each slot's date, photo, name, `cookMinutes` with a Quick/Medium/Long badge, servings, and reasons joined with " · ", and `unfilled` days with their text. Each slot has an include checkmark and **Swap**; ⋯ has **Plan Again** and **Dismiss Suggestions**; **Add N Meals to Week** accepts with `excludeSlotIds`. The plan then shows the new entries with a sparkles badge, and skipped meals are explained. |
| This Week's Plans | Week → **This Week's Plans…** row or ⋯ menu (`WeekContextSheet`) | Opens on three tiles — **Busy**, **Guests**, **Away** — that set the whole week in one tap, under one short line saying what the week is now; the exact numbers stay below them (a strict time limit, servings and meals for the week, per-day skip, limit, and servings, and a note). The tiles read the week back, so Guests is on when the week or any day serves extra, and turning it off clears both. **Save** sends the whole context; **Clear This Week's Plans** deletes it. Afterward the Week tab offers **Regenerate** or **Plan with Autopilot**, unless the week is skipped. |
| Preferences | Household → **Autopilot Preferences**; Week → ⋯ → **Fine-tune Autopilot** (`AutopilotPreferencesView`, `AutopilotSectionEditor`) | Every section, in two groups: **From Setup** (taste, restrictions, schedule) and **Fine-tune Autopilot** (cook-time mix, equipment, weekday rules, novelty, pairings — what setup doesn't ask, kept at the API's defaults until changed). Each row carries a one-line description, a summary, and "Changed by *name* · *date*", and opens controls that save that section with `PATCH`. **Change History** lists profile, week context, and recipe override changes with who made them. **What Autopilot Learned** (`AutopilotLearningView`) lists the strongest learned adjustments — the recipe or attribute, an up or down arrow, and the same wording as a proposal reason — with **Reset Learning** (confirmed; `plan.edit` only). New learned and context reasons need no app change: they arrive in each slot's `reasons`. |
| Calendar and weather | The first **Plan with Autopilot** on a device opens an explainer (`AutopilotContextExplainerView`) before any system prompt; **Continue** asks for calendar and location access, **Not Now** plans without asking. Autopilot Preferences → **Calendar & Weather** has a switch per signal with what iOS allows, and **Open Settings** when denied (`AutopilotDeviceContextSection`). The review shows Apple Weather's mark and **Data sources** link when a forecast shaped the week (`WeatherAttributionView`). See [what the phone reads](#on-the-iphone-what-is-read-and-sent). |
| Siri | "Plan my dinners with DinnerOS" and "What's for dinner tonight in DinnerOS" (`DinnerIntents.swift`, `DinnerIntentActions`) | See [Siri](#siri). |
| Recipe methods | A recipe → **Autopilot** (`RecipeAutopilotSection`) | Cook time and band, and **Good for Smoker** (and the household's other equipment): Automatic (Yes/No), Yes, or No, saved with `PUT .../override`. |

Everything that changes Autopilot is hidden without `plan.edit`. Swaps,
accepts, and dismissals send the proposal's `version`; when another member
changed it first, the review reloads and says so. A finalized week offers
**Reopen and Plan**. See the decision log (#170–#181) for the reasoning.

## Limitations

- Weights are hand-set. Learning adds bounded per-household adjustments on
  top (at most ±0.10 of a score, never reversing a stated like or dislike);
  it doesn't tune the weights themselves.
- Learning is simple counting with recency decay: no per-day preferences from
  swaps, no pairwise "preferred A over B", nothing from `meal.customized` or
  dismissed weeks. A swap is read as "not this", even when the household
  only meant "not this week".
- Feedback events are read for 26 weeks, at most 5000; when a household has
  more, learning starts at the oldest event read.
- Context rules are hand-written: comfort food is soup, curry, stew, chili,
  casserole, slow-cooker meals, or a "comfort" tag; light is salad or grill;
  perishable is fish, shellfish, or salad. Holidays are US only, and a
  holiday's kind is fixed (Thanksgiving is a feast, Labor Day a cookout).
- The season comes from the household's time zone, the only location it has:
  southern-hemisphere zones are reversed, and tropical zones still get
  temperate seasons.
- Calendar busyness and weather are only as present as the phone sends them;
  without them, context falls back to season, holidays, weekday, and order
  day. The API never fetches weather.
- Attribute heuristics are keyword-based and English-only. Method overrides
  exist, but proteins, allergens, and diets can't be overridden per recipe yet.
  Allergen and diet data are only as good as recipe labels and ingredient
  names.
- Cuisine canonicalization is a hand-kept table. Unknown labels are kept as
  normalized, and a recipe's cuisine can't be more specific than its source's
  label.
- One weekday rule per day; one dinner per day. Add-ons reach a week only as
  pairings, and nothing suggests a main meal for an add-on.
- Meal categories are keyword-based and English-only, and the heuristic gives
  a recipe at most one category (overrides add more). A dish the keywords
  don't know ("Meatloaf à la Mom") has none, so only rules can pair with it.
- Learned pairings need add-on history: a household whose add-ons were never
  ordered or planned gets nothing until it makes rules. Grocery-item pairings
  are never learned, because buying crackers for a soup isn't recorded.
- Pairings are learned per meal category, not per recipe, and the week is the
  unit: an add-on ordered in the same week as a pasta dish counts, even if it
  was eaten on another night.
- The week note is stored, not interpreted.
- Only the latest proposal per week is stored; earlier ones survive only as
  events.
- Equipment doesn't filter recipes that need equipment the household lacks.

## Learning from feedback

The baseline learns small, per-household adjustments from how the household
responds to suggestions and to its own plans (`baseline/learn.go`). It stays
deterministic and explainable: the adjustments are **recomputed from the
request's history on every call**, never stored, so the same inputs give the
same week, and every adjustment that moves a score is named in the meal's
reasons.

**Why recompute rather than store.** Computing them is a single pass over at
most a few thousand interactions (well under the ~9 ms the provider takes in
all), and the events it reads are already indexed by household and time. A
stored copy would need invalidating on every swap, accept, cook, skip, view,
rating, and reset, and would split the provider's contract into "input" and
"state the tenant must keep in sync". The only state is the reset, kept as an
`autopilot.learning_reset` event.

| Learned | From | Value |
| --- | --- | --- |
| A meal | swapped out −1, left out or removed after accepting −1, accepted +0.5, each view +0.1 (views at most +0.3); decayed, summed, `tanh(sum / 1.5)` | −1…1, weighted 0.6 |
| An attribute (own cuisine, protein, meal category, cook-time band) | cooked +1, skipped for a reason about the meal −1, swapped out −1, left out −1, accepted +0.5, rated (score − 3) / 2; its decayed mean minus the household's usual response, × n / (n + 4) | kept when n ≥ 3 and \|affinity\| ≥ 0.15; the meal's attributes are averaged, weighted 0.4 |
| Skipped on busy weeks | skips in a week marked busy, or with reason `no-time`; at least 2 | −0.6, only on a busy week's weeknights or a day the calendar says is busy |

- **Recency.** Evidence halves every 8 weeks and is ignored after 26.
- **Explicit preferences win.** An attribute the household liked or disliked
  in its taste profile isn't learned on top. The meal's learned value is
  clamped to −1…1 and weighted 0.10, and it can take back at most half of
  the meal's taste contribution: a liked meal never scores below an
  otherwise equal neutral one, and a disliked meal never above.
- **Hard constraints win.** They remove meals before scoring, so learning
  can't bring back an allergen, a diet violation, or a never-again meal.
- **Explained.** A meal gets up to two learned reasons, always shown, even
  when negative: "You swapped this out twice recently", "You kept it when
  Autopilot suggested it", "You've been choosing more Mexican food lately",
  "You've been skipping long cooks lately", "Often skipped on busy weeks". Components that would move a
  score by less than 0.005 are dropped rather than applied unexplained.
- **Reset.** `DELETE .../autopilot/learning` records `autopilot.learning_reset`;
  the adapter passes its time as `Input.LearningSince`, and interactions before
  it (or without a time) feed no learned adjustment. Ratings, history,
  recency, and conversion keep working as before.
- **Visible.** `GET .../autopilot/learning` lists the strongest 20 through
  the optional `autopilot.LearningReporter` interface; a provider without it
  answers `501 not_supported`.

## Context engine

Context is a generic, optional map of typed signals
(`autopilot.Signals`, `context.go`) on the week and on each day, rather than
weather- or calendar-specific fields. Each calculator in
`baseline/context.go` uses the signals it understands; a missing key, or a
value it doesn't know, contributes nothing, so a week without context plans
exactly as before (tested). The parts are summed, clamped to −1…1, and
weighted 0.15; the strongest part is named in the meal's reasons.

| Signal | Level | Source | Values |
| --- | --- | --- | --- |
| weekday | day | always known (the slot's day) | `mon`–`sun` |
| `season` | week | server: the week's Thursday in the household's time zone (southern-hemisphere zones reversed) | `winter`, `spring`, `summer`, `fall` |
| `holiday`, `holidayKind` | day | server: US holidays computed locally, no API | a name; `feast`, `cookout`, `dayOff` |
| `orderDate` | week | server: the household's order day in the week | `YYYY-MM-DD` (repeats weekly) |
| `busyness` | day | **device** (calendar) | `free`, `some`, `busy` |
| `eveningFreeMinutes` | day | **device** (calendar) | 1–1440 |
| `temperatureBand` | day | **device** (forecast) | `cold`, `mild`, `hot` |
| `precipitation` | day | **device** (forecast) | `none`, `rain`, `snow` |

Holidays: New Year's Day, Martin Luther King Jr. Day, Presidents' Day, and
Juneteenth are days off; Easter, Thanksgiving, Christmas Eve, Christmas, and
New Year's Eve are feasts; Memorial Day, the Fourth of July, and Labor Day
are cookouts.

| Calculator | Rule (signal value) |
| --- | --- |
| Calendar | busy: quick +0.6, long −0.8; free minutes: fits +0.5, over −2 × overage / free (at most −1); free: long +0.4; unknown cook time −0.2 on a constrained evening |
| Weather | cold and rain: comfort +0.8; cold or snow: comfort +0.6; rain: comfort +0.3; hot: light +0.5, soup −0.4, long −0.3; rain or snow: grill −0.4 |
| Season (days without a forecast) | winter comfort +0.4, fall comfort +0.25, summer grill +0.4 or light +0.3, summer soup −0.25 |
| Holiday | feast day: long or smoker +0.5; other days of a feast week: quick +0.3, long −0.3; cookout: grill or smoker +0.6; day off: long +0.3 |
| Weekday | Saturday or Sunday that isn't a weeknight, has no weekday rule, holiday, or calendar signal: long +0.3 ("Sunday has time for a longer cook") |
| Order date | fish, shellfish, or salad: 0–2 days after the order +0.4, 5–6 days after −0.4 |

Context is soft: hard caps still apply, and a busy Tuesday on the calendar
doesn't cap cook time the way a week context's `maxMinutes` does. The
household's habits are covered by what already exists: a Sunday smoker rule
for the long Sunday cook, the cook-time mix for balance across the week, and
pairing rules for garlic bread with pasta and Club crackers with soup.

### Device signals: what is (not) sent

Calendar busyness and weather come from the member's iPhone (EventKit and
WeatherKit with coarse location), computed **on the device**. The app sends
only the derived values in the table above with a generate request
(`signals.days`); the API never receives calendar events, their titles or
times, a forecast, coordinates, or a location, and never calls a weather
service. The values are validated and bounded (`400` otherwise), stored with
the proposal (`context.signals`) so swaps use them, and not kept anywhere
else. Generating again uses only what that request sends.

### On the iPhone: what is read and sent

`AutopilotDeviceContext` builds the signals when a member generates or plans
again (`AutopilotStore.deviceSignals`), for the week being planned, in the
household's time zone. The providers sit behind protocols
(`CalendarSignalSource`, `LocationSignalSource`, `WeatherSignalSource`), so
tests use fakes and never touch EventKit, CoreLocation, or WeatherKit.

| Signal | What the phone reads | How it's derived (on device) | What's sent |
| --- | --- | --- | --- |
| Calendar | Events from every calendar for the week (EventKit, **full access**, `NSCalendarsFullAccessUsageDescription`): only start and end, all-day, availability, and whether the member declined | The evening is **4–8 pm** in the household's time zone (daylight-saving aware). All-day, `free`-availability, and declined events are ignored; the rest are clipped to the window and overlaps merged. Free minutes ≥ 210 → `free`, < 90 → `busy`, otherwise `some`. Evenings already over aren't sent | `busyness`, `eveningFreeMinutes` (a fully booked evening sends 1) |
| Weather | **Reduced-accuracy** When In Use location (`kCLLocationAccuracyReduced`, `NSLocationWhenInUseUsageDescription`), then Apple Weather's daily forecast (WeatherKit) | Day's **high** < 55 °F → `cold`, ≥ 85 °F → `hot`, otherwise `mild`. Precipitation counts at a ≥ 50% chance: snow, sleet, hail, or mixed → `snow`; rain → `rain`; otherwise `none`. Only days the forecast covers | `temperatureBand`, `precipitation` |

Never sent: event titles, times, attendees, locations, or notes; the forecast
itself; coordinates or any location. Nothing is logged but counts.

**Permissions.** Nothing is asked at launch. The first time a member plans with
Autopilot on a device, an explainer says what's used and what never leaves the
phone; **Continue** shows the system prompts for the signals that are switched
on, **Not Now** plans without asking and doesn't explain again. Both signals
are on by default and can be switched off in Autopilot Preferences → Calendar
& Weather (switching one on that was never asked for asks then). Denied,
restricted, and write-only calendar access, a failed read, or no forecast
simply leave that signal out: generate always works. Siri never prompts; it
uses only what the member already allowed. The app has the WeatherKit
entitlement, and Apple Weather's attribution (its mark and legal link) shows in
the review whenever the proposal's `context.signals` carry weather.

### Siri

App Shortcuts (`DinnerShortcuts`), with the logic in `DinnerIntentActions`
behind a `DinnerIntentServices` protocol that calls the existing stores:

- **"Plan my dinners with DinnerOS"** plans the upcoming week — this week
  its first four days, next week after that (Sunday–Wednesday for a Sunday-first household) — through the same
  `AutopilotStore.generate` path, so allowed device signals are sent. It
  answers with a one-sentence summary ("Autopilot suggested 5 dinners for
  Sep 21 – 27, starting with Smoked Pork Shoulder on Sunday…") and opens the
  app on the review. Signed out, no household, no `plan.edit`, Autopilot not
  set up, a finalized or skipped week, and nothing suggested each get their
  own reply. When Apple Intelligence is available on the device (iOS 26,
  Foundation Models), the summary may be rephrased more warmly; the plain text
  is kept if the model is unavailable, takes over 3 seconds, or returns more
  than one short sentence or drops the first meal.
- **"What's for dinner tonight in DinnerOS"** reads today's entries in the
  household's time zone ("Tonight's dinner is Chicken Tacos, with Garlic
  Bread.") without opening the app or moving the week it shows.

**Not built:** reading calendar busyness on the server, weather on the server
(the household has only a time zone, too coarse for a forecast), and holidays
outside the US.

## Multi-tenant model (service)

`Tenant → Customer (opaque external ID) → Household`, together with `Catalog`,
`Recipe`, `RecommendationRequest`, `RecommendationResult`, `ModelVersion`, and
`Experiment`.

- Partners send opaque IDs (`"customerId": "customer_abc123"`), not PII.
- Every document and query is scoped by `tenantId`, and cross-tenant access is
  tested explicitly.

Conceptual endpoints:

```text
POST /v1/catalog
POST /v1/events
POST /v1/rank
POST /v1/autopilot/week
POST /v1/feedback
```

## LLM usage

LLMs are backend-only and optional (Autopilot must work without them; V1 uses
none). They can be used for recipe classification, semantic similarity,
ingredient interpretation, cold-start preferences, and explanation phrasing.
They are never used for authentication, authorization, constraint enforcement,
unit conversion, or grocery arithmetic.

## Signals available today

Everything is household-scoped and lives in two collections
([database.md](database.md#behavior)):

- `recipe_ratings`: each member's current opinion of a recipe.
- `events`: an append-only history. Every event has `householdId`, `userId`,
  `type`, `recipeId` (recipe events), `week` (ISO week, when it applies), a
  small typed `payload`, `occurredAt`, `recordedAt`, and `source`
  (`api` for server-observed, `client` for app-observed).

| Candidate feature | Signal | Recorded by | Status |
| --- | --- | --- | --- |
| Household rating | `recipe_ratings.score`; `recipe.rated` / `recipe.unrated` events with the previous score | API (ratings) | ✅ used |
| Would make again, kid appeal, dislikes | Rating tags: `make-again`, `never-again`, `kid-favorite`, `kids-disliked`, `too-spicy`, `too-bland`, `too-much-work`, `great-leftovers` | API (ratings) | ✅ used |
| Historical preference, recency, repetition | `recipes.orderWeeks` / `timesOrdered` / `lastOrderedWeek`; `import.completed` marks each refresh | API (import) | ✅ used |
| Planned meals, weekday affinity | plan entries; `recipe.planned` / `recipe.unplanned` with `entryId`, `day`, `date`, `servings`, `origin`, `proposalId` | API (planning) | ✅ used (from plans) |
| Conversion (planned → cooked), skip rate | `recipe.cooked` / `recipe.skipped` (`entryId` links to the plan entry; `reason` for skips) | App, via `POST /events` | ✅ used |
| Interest | `recipe.viewed` with `surface` (not `plan`) | App | ✅ used (learning) |
| Ratings over time | `recipe.rated` with its score | API (ratings) | ✅ used (learning) |
| Busy weeks | week contexts with `busy` | API (Autopilot) | ✅ used (busy-week skips) |
| Shopping behavior | `grocery.item_checked` | App | recorded, not used |
| Swaps and acceptance | `meal.swapped`, `meal.rejected`, `recipe.planned` / `recipe.unplanned` with origin `autopilot` | API (Autopilot, planning) | ✅ used (learning) |
| Week generation and dismissal | `week.*` | API (Autopilot) | recorded for metrics |
| Protein customizations | `meal.customized` | API (customize) | recorded, not used |
| Preference changes | `autopilot.*` | API (Autopilot) | ✅ recorded |

- Server-observed types can't be sent by clients, so they can be weighted as
  facts. App events are as trustworthy as the signed-in member.
- Recording is best effort. A lost event never failed a user action, so
  features tolerate small gaps.
