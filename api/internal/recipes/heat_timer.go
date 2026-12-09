package recipes

import (
	"regexp"
	"strings"
)

// A step that heats oil in a pan names its time's timer "Heat Pan" when the
// card gives one ("…over medium heat until shimmering, 2 minutes."). A step
// with no time gets no words added: the card's words stand (Hark's Dec 7 2026
// review; ", 5 minutes" used to follow the heat in 460 steps). The cook still
// waits for the pan, so a sentence that ends at the heat carries a 5 minute
// Heat Pan timer beside the words instead (HeatTimer), which the cooking
// screen draws as a timer to tap (build 138, Merrill's iPad).

const heatPanSubject = "Heat Pan"

// HeatPanSeconds is how long a pan heats when the card doesn't say.
const HeatPanSeconds = 300

// HeatTimer is a pan's heating time at the end of a sentence that gives none:
// a timer, not words. It goes in Segments[Segment], a text segment, Offset
// bytes in: right after "over medium-high heat".
type HeatTimer struct {
	Segment int
	Offset  int
	Timer   StepTimer
}

var (
	overHeatRe  = regexp.MustCompile(`(?i)\bover\s+(?:low|medium[- ]low|medium|medium[- ]high|high)\s+heat\b[ \t]*(?:[.;\n]|$)`)
	heatStartRe = regexp.MustCompile(`(?i)^\s*(?:in an? [^,]{1,40},\s*)?heat\s`)
	panFatRe    = regexp.MustCompile(`(?i)\b(?:oil|butter|ghee)\b`)
	panWordRe   = regexp.MustCompile(`(?i)\b(?:pan|skillet|pot|wok|saucepan)\b`)
)

// heatsPan reports whether a sentence heats fat in a pan: it starts with
// "Heat" (or "In a large pan, heat") and names both. A pot of water or the
// oven isn't a pan heating.
func heatsPan(sentence string) bool {
	return heatStartRe.MatchString(sentence) && panFatRe.MatchString(sentence) && panWordRe.MatchString(sentence) &&
		!strings.Contains(strings.ToLower(sentence), "water")
}

// heatTimers are a rendered step's pan heating timers: one at the end of each
// sentence that heats fat in a pan and stops at the heat ("Heat a drizzle of
// oil in a large pan over medium-high heat."). A sentence that already gives a
// time, or goes on past the heat ("…over medium heat, then add the onion"),
// gets none.
func heatTimers(st InstructionStep) []HeatTimer {
	var joined strings.Builder
	for _, seg := range st.Segments {
		joined.WriteString(seg.Text)
	}
	text := st.Text
	if text == "" || joined.String() != text {
		return nil
	}
	var out []HeatTimer
	for _, m := range overHeatRe.FindAllStringIndex(text, -1) {
		at := m[0] + len(strings.TrimRight(strings.TrimRight(text[m[0]:m[1]], ".;\n"), " \t"))
		start := strings.LastIndexAny(text[:m[0]], ".;!?\n") + 1
		sentence := text[start:at]
		if !heatsPan(sentence) || durationRe.MatchString(sentence) {
			continue
		}
		pos := 0
		for i, seg := range st.Segments {
			end := pos + len(seg.Text)
			if at > pos && at <= end {
				if seg.Kind == SegmentText {
					out = append(out, HeatTimer{Segment: i, Offset: at - pos, Timer: StepTimer{
						Text: "5 minutes", LowSeconds: HeatPanSeconds, HighSeconds: HeatPanSeconds,
						StartSeconds: HeatPanSeconds, Subject: heatPanSubject,
					}})
				}
				break
			}
			pos = end
		}
	}
	return out
}
