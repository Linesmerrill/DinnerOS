package recipes

import (
	"strings"
	"testing"
)

// A step that heats oil with no time reads as the card wrote it: no ", 5
// minutes" after the heat (Hark's Dec 7 2026 review: 460 steps read "over
// medium-high heat, 5 minutes." though no card says so).
func TestHeatingOilInAPanAddsNoTime(t *testing.T) {
	lines := []RecipeIngredient{
		instructionLine("", "Bell Pepper", "1", "count"),
		instructionLine("", "Chicken Breasts", "10", "oz"),
		instructionLine("", "Olive Oil", "2", "tbsp"),
	}
	for _, step := range []string{
		"Heat a drizzle of oil in a large pan over medium-high heat. Add onion rounds and cook until tender, 3-5 minutes per side.",
		"Heat a large drizzle of oil in a medium pan over medium-high heat. Add bell pepper; cook 5 minutes.",
		"In a large skillet, heat a drizzle of olive oil over medium heat.",
	} {
		st := Annotate(instructionRecipe(lines, step), 2, nil, true).Steps[0]
		if strings.Contains(st.Text, "heat, 5 minutes") {
			t.Errorf("%q: time added: %q", step, st.Text)
		}
		for _, timer := range st.Timers {
			if timer.Subject == heatPanSubject {
				t.Errorf("%q: heat timer %+v", step, timer)
			}
		}
	}
}

func TestATimeWrittenForHeatingThePanIsNamedHeatPan(t *testing.T) {
	r := instructionRecipe([]RecipeIngredient{instructionLine("", "Olive Oil", "2", "tbsp")},
		"Heat a drizzle of oil in a pan over medium heat until shimmering, 2 minutes.")
	timers := Annotate(r, 2, nil, true).Steps[0].Timers
	if len(timers) != 1 || timers[0].Subject != heatPanSubject {
		t.Errorf("timers = %+v", timers)
	}
}

// A sentence that heats oil in a pan and stops at the heat gets a 5 minute
// Heat Pan timer beside its words, never in them: the cooking screen draws it
// as a timer to tap (build 138, Merrill's iPad: step 3 lost its timer when
// the words went).
func TestHeatingOilInAPanGetsATimerButNoWords(t *testing.T) {
	lines := []RecipeIngredient{
		instructionLine("", "Bell Pepper", "1", "count"),
		instructionLine("", "Olive Oil", "2", "tbsp"),
	}
	cases := []struct {
		step  string
		timer bool
		after string
	}{
		{"Heat a drizzle of oil in a large pan over medium-high heat. Add bell pepper; cook 5-7 minutes.", true, "Heat a drizzle of oil in a large pan over medium-high heat"},
		{"In a large skillet, heat a drizzle of olive oil over medium heat.", true, "In a large skillet, heat a drizzle of olive oil over medium heat"},
		{"Heat 2 tablespoons olive oil in a large skillet over medium high heat\nAdd the bell pepper.", true, "Heat 2 Tbsp olive oil in a large skillet over medium high heat"},
		// Already timed, goes on past the heat, or isn't oil in a pan.
		{"Heat a drizzle of oil in a pan over medium heat until shimmering, 2 minutes.", false, ""},
		{"Heat a drizzle of oil in a large pan over medium heat, then add bell pepper.", false, ""},
		{"Heat a large pot of salted water over high heat.", false, ""},
		{"Heat oven to 425 degrees.", false, ""},
	}
	for _, c := range cases {
		in := Annotate(instructionRecipe(lines, c.step), 2, nil, true)
		st := in.Steps[0]
		if strings.Contains(st.Text, "5 minutes") && !strings.Contains(c.step, "5 minutes") {
			t.Errorf("%q: words added: %q", c.step, st.Text)
		}
		for _, timer := range st.Timers {
			if timer.Subject == heatPanSubject && !strings.Contains(c.step, timer.Text) {
				t.Errorf("%q: unwritten heat timer in the text's timers: %+v", c.step, timer)
			}
		}
		if got := len(st.HeatTimers) == 1; got != c.timer {
			t.Fatalf("%q: heat timers %+v, want one: %v", c.step, st.HeatTimers, c.timer)
		}
		resp := newInstructionsResponse(in).Steps[0]
		var joinedText strings.Builder
		var timers []StepSegmentResponse
		before := ""
		for _, seg := range resp.Segments {
			if seg.Kind == SegmentTimer {
				timers = append(timers, seg)
				before = joinedText.String()
				continue
			}
			joinedText.WriteString(seg.Text)
		}
		if joinedText.String() != resp.Text {
			t.Errorf("%q: segments %q differ from text %q", c.step, joinedText.String(), resp.Text)
		}
		if !c.timer {
			if len(timers) != 0 {
				t.Errorf("%q: timer segments %+v", c.step, timers)
			}
			continue
		}
		if len(timers) != 1 {
			t.Fatalf("%q: timer segments %+v", c.step, timers)
		}
		tm := timers[0]
		if tm.Text != "" || tm.Timer == nil || tm.Timer.StartSeconds != HeatPanSeconds || tm.Timer.LowSeconds != HeatPanSeconds ||
			tm.Timer.Subject != heatPanSubject {
			t.Errorf("%q: timer segment %+v %+v", c.step, tm, tm.Timer)
		}
		if before != c.after {
			t.Errorf("%q: timer after %q, want after %q", c.step, before, c.after)
		}
	}
}

// The timers list only has times the text writes, in its order, so an older
// app that matches them to the text by place still names them right.
func TestHeatTimerLeavesTheTimersListToTheText(t *testing.T) {
	r := instructionRecipe([]RecipeIngredient{instructionLine("", "Olive Oil", "2", "tbsp"), instructionLine("", "Onion", "1", "count")},
		"Heat a drizzle of oil in a large pan over medium-high heat. Add onion; cook until softened, 5-7 minutes.")
	resp := newInstructionsResponse(Annotate(r, 2, nil, true)).Steps[0]
	if len(resp.Timers) != 1 || resp.Timers[0].Text != "5 to 7 minutes" {
		t.Errorf("timers = %+v, want only the written 5 to 7 minutes", resp.Timers)
	}
}
