package baseline

import (
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot"
)

// "Use these ingredients": the household picks pantry items it wants to cook
// with this week, and meals that use them get the strong chosen boost.

func chosenAsparagus(needsMore ...string) autopilot.OnHand {
	return autopilot.OnHand{
		Name: "asparagus", Weight: 0.7, Label: "your asparagus", Chosen: true, ChosenName: "asparagus", NeedsMore: needsMore,
	}
}

func oneMonday(in *autopilot.Input) {
	in.Preferences.MealsPerWeek = 1
	in.Preferences.PlanDays = []autopilot.Day{autopilot.Monday}
}

func rankedItem(t *testing.T, res autopilot.RankResult, id string) autopilot.Recommendation {
	t.Helper()
	for _, it := range res.Items {
		if it.ItemID == id {
			return it
		}
	}
	t.Fatalf("%s not ranked: %+v", id, res.Items)
	return autopilot.Recommendation{}
}

// Two meals alike but for the vegetable: the one that uses the chosen
// asparagus gets the day, even over a meal using frozen meat at full pantry
// weight.
func TestChosenIngredientPicksTheMealThatUsesIt(t *testing.T) {
	for _, order := range [][]string{{"asparagus-pasta", "pork-pasta"}, {"pork-pasta", "asparagus-pasta"}} {
		catalog := map[string]autopilot.Item{
			"asparagus-pasta": meal("asparagus-pasta", ingredients("Asparagus", "Penne")),
			"pork-pasta":      meal("pork-pasta", ingredients("Ground Pork", "Penne")),
		}
		in := input(catalog[order[0]], catalog[order[1]])
		oneMonday(&in)
		in.Context.OnHand = []autopilot.OnHand{
			chosenAsparagus(),
			{Name: "ground pork", Weight: 1, Label: "your frozen ground pork"},
		}
		res := generate(t, New(Options{}), in)
		if len(res.Slots) != 1 || res.Slots[0].ItemID != "asparagus-pasta" {
			t.Fatalf("slots = %s, want the asparagus pasta", describe(res))
		}
		got := res.Slots[0].Signals
		if got[SignalChosen] != 1 {
			t.Errorf("chosen signal = %v, want 1 (signals %v)", got[SignalChosen], got)
		}
		// Not counted twice: the chosen asparagus isn't pantry credit too.
		if got[SignalPantry] != 0 {
			t.Errorf("pantry signal = %v, want 0: the chosen asparagus counted twice", got[SignalPantry])
		}
	}
}

// Without the chosen flag the same asparagus is only pantry credit.
func TestUnchosenIngredientIsOnlyPantryCredit(t *testing.T) {
	in := input(meal("asparagus-pasta", ingredients("Asparagus", "Penne")))
	in.Context.OnHand = []autopilot.OnHand{{Name: "asparagus", Weight: 0.7, Label: "your asparagus"}}
	rec := rankedItem(t, rank(t, New(Options{}), in, autopilot.Monday), "asparagus-pasta")
	if _, ok := rec.Signals[SignalChosen]; ok {
		t.Errorf("chosen signal = %v, want none", rec.Signals[SignalChosen])
	}
	if rec.Signals[SignalPantry] != 0.7 {
		t.Errorf("pantry signal = %v, want 0.7", rec.Signals[SignalPantry])
	}
}

// A meal had last week that uses the chosen asparagus gets no chosen boost
// and isn't picked over fresh meals: the recent-repeat rule wins.
func TestChosenIngredientNeverBringsBackARecentMeal(t *testing.T) {
	in := input(
		meal("asparagus-risotto", ingredients("Asparagus", "Arborio Rice")),
		meal("fresh-1", ingredients("Chicken", "Rice")),
		meal("fresh-2", ingredients("Tofu", "Noodles")),
	)
	oneMonday(&in)
	in.History = []autopilot.Interaction{{ItemID: "asparagus-risotto", Kind: autopilot.KindCooked, Week: "2026-W37"}}
	in.Context.OnHand = []autopilot.OnHand{chosenAsparagus()}
	p := New(Options{})
	res := generate(t, p, in)
	if len(res.Slots) != 1 || res.Slots[0].ItemID == "asparagus-risotto" {
		t.Fatalf("slots = %s, want a fresh meal, not last week's risotto", describe(res))
	}
	ranked := rank(t, p, in, autopilot.Monday)
	rec := rankedItem(t, ranked, "asparagus-risotto")
	if v, ok := rec.Signals[SignalChosen]; ok {
		t.Errorf("chosen signal = %v on a meal had last week, want none", v)
	}
	if len(rec.Reasons) > 0 && rec.Reasons[0].Code == ReasonUseIngredient {
		t.Errorf("reasons = %v, want no chosen reason", reasonTexts(rec.Reasons))
	}
	if ranked.Items[len(ranked.Items)-1].ItemID != "asparagus-risotto" {
		t.Errorf("ranking = %+v, want last week's risotto last", ranked.Items)
	}
}

// Two weeks back is still recent; three weeks back earns the boost again.
func TestChosenIngredientRecentWindow(t *testing.T) {
	for _, tt := range []struct {
		week string
		want bool
	}{
		{"2026-W38", false}, // this very week
		{"2026-W36", false},
		{"2026-W35", true},
		{"2026-W40", false}, // planned two weeks ahead
	} {
		t.Run(tt.week, func(t *testing.T) {
			in := input(meal("asparagus-risotto", ingredients("Asparagus", "Arborio Rice")))
			kind := autopilot.KindCooked
			if tt.week > testWeek {
				kind = autopilot.KindNearby
			}
			in.History = []autopilot.Interaction{{ItemID: "asparagus-risotto", Kind: kind, Week: tt.week}}
			in.Context.OnHand = []autopilot.OnHand{chosenAsparagus()}
			rec := rankedItem(t, rank(t, New(Options{}), in, autopilot.Monday), "asparagus-risotto")
			if _, got := rec.Signals[SignalChosen]; got != tt.want {
				t.Errorf("chosen signal present = %v, want %v (signals %v)", got, tt.want, rec.Signals)
			}
		})
	}
}

// A recipe that needs more asparagus than the household has gets half the
// boost, still more than the pantry's best, and ranks under one that fits.
func TestChosenIngredientHalfBoostWhenTheRecipeNeedsMore(t *testing.T) {
	in := input(
		meal("big-asparagus-tart", ingredients("Asparagus", "Puff Pastry")),
		meal("asparagus-pasta", ingredients("Asparagus", "Penne")),
		meal("plain-pasta", ingredients("Penne", "Butter")),
	)
	in.Context.OnHand = []autopilot.OnHand{chosenAsparagus("big-asparagus-tart")}
	res := rank(t, New(Options{}), in, autopilot.Monday)
	tart, pasta, plain := rankedItem(t, res, "big-asparagus-tart"), rankedItem(t, res, "asparagus-pasta"), rankedItem(t, res, "plain-pasta")
	if tart.Signals[SignalChosen] != 0.5 || pasta.Signals[SignalChosen] != 1 {
		t.Fatalf("chosen signals = tart %v, pasta %v; want 0.5 and 1", tart.Signals[SignalChosen], pasta.Signals[SignalChosen])
	}
	if !(pasta.Score > tart.Score && tart.Score > plain.Score) {
		t.Errorf("scores = pasta %.3f, tart %.3f, plain %.3f; want pasta > tart > plain", pasta.Score, tart.Score, plain.Score)
	}
	w := DefaultWeights()
	if 0.5*w.Chosen <= w.Pantry {
		t.Errorf("half the chosen weight (%.2f) must beat the whole pantry weight (%.2f)", 0.5*w.Chosen, w.Pantry)
	}
}

// The reason names the chosen ingredients and comes first, ahead of the
// day's rule, so the card subtitle says it.
func TestChosenIngredientReasonComesFirst(t *testing.T) {
	in := input(meal("asparagus-pasta", dishes("pasta"), ingredients("Asparagus", "Fresh Chives", "Penne")))
	oneMonday(&in)
	in.Preferences.Rules = []autopilot.WeekdayRule{{Day: autopilot.Monday, Label: "Pasta night", Dishes: []string{"pasta"}, Frequency: autopilot.EveryWeek}}
	in.Preferences.Likes.Cuisines = []string{"cuisine-asparagus-pasta"}
	for _, tt := range []struct {
		name   string
		onHand []autopilot.OnHand
		want   string
	}{
		{"one", []autopilot.OnHand{chosenAsparagus()}, "Uses your asparagus"},
		{"two", []autopilot.OnHand{chosenAsparagus(), {Name: "chive", Weight: 0.7, Chosen: true, ChosenName: "Chives"}}, "Uses your asparagus and chives"},
		{"name defaults", []autopilot.OnHand{{Name: "Asparagus", Chosen: true}}, "Uses your asparagus"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			in.Context.OnHand = tt.onHand
			res := generate(t, New(Options{}), in)
			if len(res.Slots) != 1 {
				t.Fatalf("slots = %s", describe(res))
			}
			reasons := res.Slots[0].Reasons
			if len(reasons) < 2 || reasons[0].Code != ReasonUseIngredient || reasons[0].Text != tt.want {
				t.Fatalf("reasons = %+v, want %q first", reasons, tt.want)
			}
			if !hasReason(reasons, "Pasta night · Pasta") {
				t.Errorf("reasons = %v, want the rule's reason kept after it", reasonTexts(reasons))
			}
		})
	}
}

func TestListText(t *testing.T) {
	for in, want := range map[string]string{"": "", "a": "a", "a|b": "a and b", "a|b|c": "a, b, and c"} {
		var names []string
		if in != "" {
			names = splitBar(in)
		}
		if got := listText(names); got != want {
			t.Errorf("listText(%q) = %q, want %q", in, got, want)
		}
	}
}

func splitBar(s string) []string {
	var out []string
	start := 0
	for i := range len(s) {
		if s[i] == '|' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}
