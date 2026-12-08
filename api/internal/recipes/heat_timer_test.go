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
