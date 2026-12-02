package recipes

import (
	"cmp"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
)

// This file builds the cooking screen's ingredient checklist from the rendered
// steps: every ingredient with its amount, its shares when steps split it,
// and the same list grouped by the step that uses it, with how each step
// cuts it ("halved, cored, and thinly sliced into strips"). The app shows it
// as sent, so the wording improves with an API deploy rather than an app
// release (decision 591).

// Checklist is the cooking screen's ingredient checklist.
type Checklist struct {
	// All is every ingredient in the recipe's order.
	All []CookIngredient
	// ByStep groups the ingredients by the step that uses them. Index 0,
	// "Have Ready", holds what no step names, blends to mix first, and what
	// to get ready ahead for a later step.
	ByStep []CookStepGroup
}

// CookIngredient is one ingredient on the all-together checklist.
type CookIngredient struct {
	// ID is "<index>-<ingredientId>", the row's ID on every device.
	ID            string
	Index         int
	Name          string
	AmountText    string
	LeftOut       bool
	IngredientKey string
	// Parts are its per-step shares, when two or more steps each say how
	// much they use.
	Parts []CookPart
	// Components are what a home-made blend is mixed from ("1 tsp Chili
	// Powder").
	Components []string
	// LeftOver is what the steps don't use of it ("¾ tsp"), or empty.
	LeftOver string
	// Used is what the steps use of it when some is left over ("¼", "3
	// wedges"), or empty when that doesn't read in its own unit.
	Used string
}

// CookPart is one step's share of an ingredient: "2 Tbsp" in step 1.
type CookPart struct {
	ID         string
	AmountText string
	StepIndex  int
}

// CookStepGroup is everything one step needs.
type CookStepGroup struct {
	Index int
	Items []CookStepItem
}

// CookStepItem is one ingredient as a step uses it: "2 | Scallions, sliced".
type CookStepItem struct {
	ID              string
	IngredientIndex int
	Name            string
	AmountText      string
	// Prep is how the step readies it ("peeled, cored, and diced"), or empty.
	Prep string
	// Parts are sub-rows: "Scallion whites" and "Scallion greens", or a
	// blend's spices.
	Parts         []string
	LeftOut       bool
	IngredientKey string
}

// buildChecklist leaves out what the household skips for this meal: it isn't
// used, so it isn't a row to cross off, here or under any step (build 123,
// Merrill's iPad review). The steps still say "Skipping cilantro."
func buildChecklist(r Recipe, in Instructions) Checklist {
	all := checklistIngredients(r, in)
	groups := checklistByStep(in.Steps, all)
	kept := groups[:0]
	for _, g := range groups {
		g.Items = slices.DeleteFunc(g.Items, func(it CookStepItem) bool { return it.LeftOut })
		if len(g.Items) > 0 {
			kept = append(kept, g)
		}
	}
	all = slices.DeleteFunc(all, func(ci CookIngredient) bool { return ci.LeftOut })
	return Checklist{All: all, ByStep: kept}
}

func checklistIngredients(r Recipe, in Instructions) []CookIngredient {
	out := make([]CookIngredient, 0, len(in.Ingredients))
	for _, st := range in.Ingredients {
		// "For the sauce:" heads the lines under it; there's nothing to check off.
		if ingredientHeading(st.Name) {
			continue
		}
		ci := CookIngredient{
			ID: fmt.Sprintf("%d-%s", st.Index, r.Ingredients[st.Index].IngredientID), Index: st.Index,
			Name: st.Name, LeftOut: st.LeftOut != nil, IngredientKey: st.IngredientKey,
		}
		name, amount, single := cookedAs(st)
		ci.Name = name
		if amount != nil {
			ci.AmountText = amount.Text()
		}
		if st.LeftOver != nil && !ci.LeftOut && !single {
			ci.LeftOver = st.LeftOver.Text()
			if st.Used != nil && st.Amount != nil && (st.Used.Unit == st.Amount.Unit || st.Used.Unit == "wedge") {
				ci.Used = st.Used.Text()
			}
		}
		if st.Component != nil && !ci.LeftOut && !single {
			ci.Components = st.Component.Parts
		}
		var parts []CookPart
		for _, step := range in.Steps {
			for _, seg := range step.Segments {
				if seg.Kind != SegmentIngredient || !seg.Part || seg.LeftOut || seg.Amount == nil || seg.Ingredient != st.Index {
					continue
				}
				parts = append(parts, CookPart{
					ID: fmt.Sprintf("%s#%d-%d", ci.ID, step.Index, len(parts)), AmountText: seg.Amount.Text(), StepIndex: step.Index,
				})
			}
		}
		if len(parts) >= 2 {
			ci.Parts = parts
		}
		out = append(out, ci)
	}
	return out
}

// cookedAs is the name and amount an ingredient is cooked by: the protein a
// meal swaps in, or the one store ingredient a specialty is bought as ("1 tsp
// Chicken Bouillon Base" for Chicken Stock Concentrate), the name its steps
// use. single is set for that store ingredient: there's nothing to mix. The
// recipe page and the cooking list both name it this way, so they agree
// (build 123, Hark's review item 10).
func cookedAs(st IngredientState) (name string, amount *Measure, single bool) {
	name, amount = cmp.Or(st.SwapName, st.Name), st.Amount
	if c := st.Component; c != nil && c.Single != nil && st.LeftOut == nil {
		return c.Single.Name, c.Single.Amount, true
	}
	return name, amount, false
}

func checklistByStep(steps []InstructionStep, all []CookIngredient) []CookStepGroup {
	byIndex := map[int]CookIngredient{}
	for _, ci := range all {
		byIndex[ci.Index] = ci
	}
	used := map[string]bool{}
	// The first step that measured each ingredient out, for a later mention
	// with no amount: the same pasta, now cooked (build 122, Hark's review
	// item 5).
	measuredIn := map[int]int{}
	// The first step each ingredient shows in at all: "Quarter lemon" in step
	// 2 is where step 3's lemon wedge comes from.
	firstIn := map[int]int{}
	var groups []CookStepGroup
	for _, step := range steps {
		var items []CookStepItem
		clause := ""
		for i, seg := range step.Segments {
			if seg.Kind != SegmentIngredient {
				clause = lastClause(clause + seg.Text)
				continue
			}
			// Water the step measures out, or keeps from the pasta pot: on the
			// list too, so "reserve 1 ½ cups pasta cooking water" isn't missed
			// before the pot is drained (decision 632).
			if seg.Ingredient == NoIngredient {
				if item, ok := waterItem(seg.Text, seg.Name, clause, step.Index, len(items)); ok {
					items = append(items, item)
				}
				clause = ""
				continue
			}
			ing, ok := byIndex[seg.Ingredient]
			if !ok {
				continue
			}
			// "While pork cooks, warm tortillas": the pork isn't part of this step.
			if strings.TrimSpace(strings.ToLower(clause)) == "while" {
				clause = ""
				continue
			}
			// "until chicken is cooked through", "to pan with bell pepper": a
			// description, not something added in this step.
			if i+1 < len(step.Segments) && describes(step.Segments[i+1].Text) || inPanWith(clause) {
				clause = ""
				continue
			}
			used[ing.ID] = true
			after := ""
			if i+1 < len(step.Segments) && step.Segments[i+1].Kind != SegmentIngredient {
				after = step.Segments[i+1].Text
			}
			amountText := ""
			if seg.Amount != nil {
				amountText = seg.Amount.Text()
			}
			// "6 wedges" of lime reads as "6 | Lime wedges".
			partWord := leadingPart(after)
			if seg.Amount != nil && seg.Amount.Unit == "wedge" {
				partWord = "wedges"
				if seg.Amount.Quantity.Cmp(oneQuantity) == 0 {
					partWord = "wedge"
				}
				amountText = seg.Amount.Quantity.Format()
			}
			// "half the scallion greens": a part of a scallion has no count of
			// its own, so "1 | Scallion greens" read as one of something that
			// isn't a whole scallion. The share reads as the step says it
			// (Hark's build 123 review, round 9, item 4).
			sharePrep := ""
			if splitPart(partWord) && seg.Amount != nil && isCountUnit(seg.Amount.Unit) {
				amountText = ""
				sharePrep = shareWord(clause)
			}
			name := ing.Name
			if partWord != "" {
				name = singularName(ing.Name) + " " + partWord
			}
			// "Crushed Tomatoes, crushed" says nothing. "lime zest, half the
			// cilantro": the zest is the lime's, not done to the cilantro.
			prep := PrepWords(clause + seg.Prep + " ")
			if sharePrep != "" {
				prep = strings.TrimPrefix(sharePrep+", "+prep, ", ")
				prep = strings.TrimSuffix(prep, ", ")
			}
			if i > 1 && step.Segments[i-2].Kind == SegmentIngredient {
				if lc := strings.ToLower(step.Segments[i-1].Text); strings.HasPrefix(lc, " zest") || strings.HasPrefix(lc, " juice") {
					prep = ""
				}
			}
			if prep != "" && strings.Contains(strings.ToLower(ing.Name), prep) {
				prep = ""
			}
			// "thinly slice green pepper into strips": how it's cut comes after the name.
			// "cut each pita into quarters": with no prep word before the
			// name, the cut still needs its verb, so it never reads "into
			// quarters" alone (Hark's build 123 review).
			if tail := TrailingPrep(after); tail != "" {
				switch {
				case prep != "":
					prep += " " + tail
				case strings.HasPrefix(tail, "into "):
					prep = "cut " + tail
				default:
					prep = tail
				}
			}
			existing := slices.IndexFunc(items, func(it CookStepItem) bool { return it.Name == name })
			// "Add remaining onion": what's left from an earlier step.
			// When the steps can't work out what's left, the clause may still
			// say: "1-2 Tbsp remaining flour" is an amount, and "as many
			// remaining chili flakes as you like" is to taste. Never "the rest"
			// (decision 631).
			if prep == "" && endsWithRemaining(clause) && seg.Amount == nil && existing < 0 {
				switch {
				case toTasteClause(clause):
					prep = "to taste"
				case clauseAmount(clause) != "":
					amountText = clauseAmount(clause)
				}
			}
			// "more lime juice if desired" after "juice from 2 lime wedges": the
			// same ingredient again, with nothing new to measure or do.
			if existing < 0 && amountText == "" && prep == "" &&
				slices.ContainsFunc(items, func(it CookStepItem) bool { return it.IngredientIndex == ing.Index }) {
				clause = ""
				continue
			}
			parts := splitParts(after, ing.Name)
			if existing >= 0 {
				// Named again in the same step: add only what's new.
				old := items[existing]
				if prep != "" && !strings.Contains(old.Prep, prep) {
					if old.Prep != "" {
						old.Prep += ", " + prep
					} else {
						old.Prep = prep
					}
				}
				if len(old.Parts) == 0 {
					old.Parts = parts
				}
				// "Shake coconut milk … stir ⅔ cup coconut milk": the amount
				// comes with the later mention.
				if old.AmountText == "" {
					old.AmountText = amountText
				}
				items[existing] = old
			} else {
				items = append(items, CookStepItem{
					ID: fmt.Sprintf("%s@%d-%d", ing.ID, step.Index, len(items)), IngredientIndex: ing.Index,
					Name: name, AmountText: amountText, Prep: prep, Parts: parts,
					LeftOut: ing.LeftOut || seg.LeftOut, IngredientKey: ing.IngredientKey,
				})
			}
			clause = ""
		}
		// "Toss the hot pasta" after "Boil 8 oz pasta": the pasta from step
		// 1, not more of it to measure out.
		for i, it := range items {
			if from, ok := measuredIn[it.IngredientIndex]; ok && it.AmountText == "" && !it.LeftOut &&
				!strings.Contains(it.Prep, "to taste") {
				items[i].Prep = strings.TrimPrefix(it.Prep+", from step "+fmt.Sprint(from), ", ")
			}
		}
		// "a squeeze of lemon" read as 1 lemon wedge after "Quarter lemon":
		// a wedge of the lemon cut earlier, not another lemon (build 122
		// round 4, Hark's review).
		for i, it := range items {
			from, ok := firstIn[it.IngredientIndex]
			// Half a lime the card halved earlier, squeezed: one of those
			// halves, not another lime.
			half := wedgeCitrus(it.Name) != "" && it.Prep == "" && it.AmountText != "" &&
				it.AmountText != byIndex[it.IngredientIndex].AmountText
			if ok && !it.LeftOut && (isWedge(it.Name) || half) && !strings.Contains(it.Prep, "from step") {
				items[i].Prep = strings.TrimPrefix(it.Prep+", from step "+fmt.Sprint(from), ", ")
			}
		}
		for _, it := range items {
			if _, ok := measuredIn[it.IngredientIndex]; !ok && it.AmountText != "" && it.IngredientIndex != NoIngredient {
				measuredIn[it.IngredientIndex] = step.Index
			}
			if _, ok := firstIn[it.IngredientIndex]; !ok && it.IngredientIndex != NoIngredient {
				firstIn[it.IngredientIndex] = step.Index
			}
		}
		if len(items) > 0 {
			groups = append(groups, CookStepGroup{Index: step.Index, Items: items})
		}
	}
	wholeAmountWhereOnlyUsed(groups, byIndex, measuredIn)
	// Have Ready leads every recipe: each ingredient with the whole recipe's
	// amount, to gather before the first step (decision 635). A blend made at
	// home says to mix it first; butter or cream cheese a later step uses says
	// how to ready it, step by step.
	ahead := map[int]CookStepItem{}
	// Things to get ready before cooking starts, for a later step: butter to
	// cut up or soften, cream cheese to soften. One row each, with the whole
	// recipe's amount, and a line per step when several steps share it ("3
	// Tbsp Butter: 1 Tbsp for step 1, melted; 2 Tbsp for step 2, softened").
	// Each is listed once: a row here isn't repeated in its steps, where
	// its lines are checked off as it goes in (build 122, Hark's review
	// item 5).
	stepText := map[int]string{}
	for _, st := range steps {
		stepText[st.Index] = strings.ToLower(st.Text)
	}
	type use struct {
		step             int
		amount           string
		softened, melted bool
	}
	uses := map[int][]use{}
	first := map[int]CookStepItem{}
	var order []int
	for _, g := range groups {
		for _, it := range g.Items {
			if it.LeftOut || it.IngredientIndex == NoIngredient || AheadNote(it.Name, g.Index) == "" {
				continue
			}
			if _, ok := uses[it.IngredientIndex]; !ok {
				order = append(order, it.IngredientIndex)
				first[it.IngredientIndex] = it
			}
			text, name := stepText[g.Index], strings.ToLower(it.Name)
			uses[it.IngredientIndex] = append(uses[it.IngredientIndex], use{
				step: g.Index, amount: it.AmountText,
				softened: strings.Contains(it.Prep, "softened") || strings.Contains(text, "room temperature") || strings.Contains(text, "softened "+name),
				melted:   strings.Contains(it.Prep, "melted") || strings.Contains(text, "melt "+it.AmountText) || strings.Contains(text, "melted "+name),
			})
		}
	}
	for _, idx := range order {
		us := uses[idx]
		// "Spread with softened butter" after "bring 2 Tbsp butter to room
		// temperature" is the same butter: only the steps that measure it
		// out count, so the row says "for steps 1 and 2", not "1, 2 and 5".
		if slices.ContainsFunc(us, func(u use) bool { return u.amount != "" }) {
			us = slices.DeleteFunc(slices.Clone(us), func(u use) bool { return u.amount == "" })
		}
		later, allMelted := false, true
		var stepNums []int
		for _, u := range us {
			later = later || u.step >= 2
			allMelted = allMelted && u.melted
			if !slices.Contains(stepNums, u.step) {
				stepNums = append(stepNums, u.step)
			}
		}
		// Used only at the start, or only melted in the pan: the step readies it.
		if !later || allMelted {
			continue
		}
		it := first[idx]
		row := CookStepItem{ID: it.ID + "@ahead", IngredientIndex: idx, Name: it.Name, IngredientKey: it.IngredientKey}
		total := byIndex[idx].AmountText
		if len(stepNums) == 1 {
			u := us[0]
			row.AmountText = cmp.Or(u.amount, total)
			row.Prep = AheadNote(it.Name, u.step)
			if u.softened {
				row.Prep = fmt.Sprintf("let soften, for step %d", u.step)
			}
		} else {
			row.AmountText = total
			row.Prep = "for steps " + joinSteps(stepNums)
			for _, u := range us {
				if u.amount == "" {
					continue
				}
				part := fmt.Sprintf("%s for step %d", u.amount, u.step)
				switch {
				case u.melted:
					part += ", melted"
				case u.softened:
					part += ", softened"
				case strings.HasPrefix(AheadNote(it.Name, u.step), "cut into pieces"):
					part += ", cut into pieces"
				}
				row.Parts = append(row.Parts, part)
			}
		}
		ahead[idx] = row
	}
	// Butter to cut up or soften ahead is listed once, in Have Ready with a
	// line per step, not again in its steps. A blend mixed first keeps its
	// rows in the steps, each step's share of the mix (decision 631), and
	// says it's the mix.
	kept := groups[:0]
	for _, g := range groups {
		g.Items = slices.DeleteFunc(g.Items, func(it CookStepItem) bool {
			_, isAhead := ahead[it.IngredientIndex]
			return it.IngredientIndex != NoIngredient && isAhead
		})
		for i, it := range g.Items {
			if ci, ok := byIndex[it.IngredientIndex]; ok && len(ci.Components) > 0 && !it.LeftOut &&
				it.IngredientIndex != NoIngredient {
				g.Items[i].Prep = strings.TrimPrefix(it.Prep+", from Have Ready", ", ")
			}
		}
		if len(g.Items) > 0 {
			kept = append(kept, g)
		}
	}
	groups = kept
	for _, ci := range all {
		wholeCutNote(groups, ci)
	}
	ready := make([]CookStepItem, 0, len(all))
	for _, ci := range all {
		row := readyItem(ci)
		if a, ok := ahead[ci.Index]; ok && !ci.LeftOut {
			row.Prep, row.Parts = a.Prep, a.Parts
			row.AmountText = cmp.Or(row.AmountText, a.AmountText)
		}
		// A meal kit's 1 tsp turmeric of which step 1 uses ¼ tsp: Have
		// Ready says where it goes and what's left, so the rest doesn't
		// vanish between the recipe page and the steps (build 123, Hark's
		// review item 10).
		if ci.LeftOver != "" && row.Prep == "" && len(row.Parts) == 0 {
			row.Prep = leftOverNote(groups, ci)
			// One step uses one measured amount of it: Have Ready lists that
			// amount, "¼ tsp Turmeric, for step 1, ¾ tsp left over", not the
			// packet's 1 tsp the steps never use (Hark's build 123 review,
			// round 8). A counted one (an onion, a lime) keeps the whole: the
			// cook takes out the whole one.
			if used, rest, ok := strings.Cut(row.Prep, " for step "); ok && !strings.HasPrefix(row.Prep, "for ") &&
				!strings.HasPrefix(rest, "s ") && strings.ContainsFunc(used, unicode.IsLetter) {
				row.AmountText = used
				row.Prep = "for step " + rest
			}
		}
		// Butter cut up ahead for a step that uses only some of it says
		// what's left too: "cut into pieces, for step 4, 1 ½ tsp left over".
		if _, isAhead := ahead[ci.Index]; ci.LeftOver != "" && isAhead && !ci.LeftOut {
			if len(row.Parts) > 0 {
				row.Parts = append(slices.Clone(row.Parts), ci.LeftOver+" left over")
			} else if row.Prep != "" {
				row.Prep += ", " + ci.LeftOver + " left over"
			}
		}
		ready = append(ready, row)
	}
	if len(ready) > 0 {
		groups = append([]CookStepGroup{{Index: 0, Items: ready}}, groups...)
	}
	return groups
}

var oneQuantity = ingredients.NewQuantity(1, 1)

// wholeAmountWhereOnlyUsed gives an ingredient that one step alone uses, and
// no step measures, the whole recipe's amount in that step: "a drizzle of oil"
// is the recipe's 1 tsp Cooking Oil, and "top with crispy fried onions" its 1
// pack, not a row with no amount (Hark's build 123 review, round 10). The step
// text stays as the card wrote it. A share of it ("scallion whites"), one
// the steps use only some of, and one to taste keep no amount.
func wholeAmountWhereOnlyUsed(groups []CookStepGroup, byIndex map[int]CookIngredient, measuredIn map[int]int) {
	stepsUsing := map[int]int{}
	for _, g := range groups {
		seen := map[int]bool{}
		for _, it := range g.Items {
			if it.IngredientIndex == NoIngredient || it.LeftOut || seen[it.IngredientIndex] {
				continue
			}
			seen[it.IngredientIndex] = true
			stepsUsing[it.IngredientIndex]++
		}
	}
	for _, g := range groups {
		for i, it := range g.Items {
			ci, ok := byIndex[it.IngredientIndex]
			if !ok || it.IngredientIndex == NoIngredient || it.LeftOut || it.AmountText != "" ||
				ci.AmountText == "" || ci.LeftOver != "" || it.Name != ci.Name || stepsUsing[it.IngredientIndex] != 1 ||
				strings.Contains(it.Prep, "from step") || strings.Contains(it.Prep, "to taste") {
				continue
			}
			if _, measured := measuredIn[it.IngredientIndex]; measured {
				continue
			}
			g.Items[i].AmountText = ci.AmountText
		}
	}
}

// leftOverNote is where an ingredient the steps don't use all of goes, and
// what's left: "¼ tsp for step 1, ¾ tsp left over".
func leftOverNote(groups []CookStepGroup, ci CookIngredient) string {
	var amounts []string
	var stepNums []int
	for _, g := range groups {
		for _, it := range g.Items {
			if it.IngredientIndex != ci.Index || it.AmountText == "" {
				continue
			}
			amounts = append(amounts, it.AmountText)
			if !slices.Contains(stepNums, g.Index) {
				stepNums = append(stepNums, g.Index)
			}
		}
	}
	switch {
	case len(stepNums) == 0:
		return ci.LeftOver + " left over"
	case len(stepNums) == 1 && len(amounts) == 1:
		return fmt.Sprintf("%s for step %d, %s left over", amounts[0], stepNums[0], ci.LeftOver)
	case len(stepNums) == 1:
		return fmt.Sprintf("for step %d, %s left over", stepNums[0], ci.LeftOver)
	}
	return fmt.Sprintf("for steps %s, %s left over", joinSteps(stepNums), ci.LeftOver)
}

// wholeCutNote finishes the story of an ingredient cut whole in one step
// and only partly used after: "Halve 1 lime" lists "1 | Lime, halved, ½ for
// step 3, ½ left over", so its 1 doesn't read as all of it used against Have
// Ready's "½ left over" (build 123, Hark's review item 8).
func wholeCutNote(groups []CookStepGroup, ci CookIngredient) {
	if ci.LeftOver == "" || ci.LeftOut || ci.AmountText == "" {
		return
	}
	for gi, g := range groups {
		for i, it := range g.Items {
			if it.IngredientIndex != ci.Index || it.AmountText != ci.AmountText || it.LeftOut ||
				strings.Contains(it.Prep, "from step") || strings.Contains(it.Prep, "left over") {
				continue
			}
			// The later steps that take their share of what this step cut:
			// the whole amount is cut here, so every later use is from it.
			var later []int
			for _, lg := range groups[gi+1:] {
				for _, lt := range lg.Items {
					if lt.IngredientIndex == ci.Index && !lt.LeftOut && (lt.AmountText != "" || strings.Contains(lt.Prep, "from step")) &&
						!slices.Contains(later, lg.Index) {
						later = append(later, lg.Index)
					}
				}
			}
			note := ci.LeftOver + " left over"
			switch {
			case ci.Used == "" || len(later) == 0:
			case len(later) == 1:
				note = fmt.Sprintf("%s for step %d, %s", ci.Used, later[0], note)
			default:
				note = fmt.Sprintf("%s for steps %s, %s", ci.Used, joinSteps(later), note)
			}
			g.Items[i].Prep = strings.TrimPrefix(it.Prep+", "+note, ", ")
		}
		groups[gi] = g
	}
}

// joinSteps is "1, 2 and 5".
func joinSteps(steps []int) string {
	texts := make([]string, len(steps))
	for i, n := range steps {
		texts[i] = fmt.Sprint(n)
	}
	if len(texts) == 1 {
		return texts[0]
	}
	return strings.Join(texts[:len(texts)-1], ", ") + " and " + texts[len(texts)-1]
}

func readyItem(ci CookIngredient) CookStepItem {
	it := CookStepItem{
		ID: ci.ID + "@0", IngredientIndex: ci.Index, Name: ci.Name, AmountText: ci.AmountText,
		LeftOut: ci.LeftOut, IngredientKey: ci.IngredientKey, Parts: ci.Components,
	}
	if len(ci.Components) > 0 {
		it.Prep = "mix together first"
	}
	return it
}

// AheadNote is what to do ahead with an ingredient a later step uses, or "".
func AheadNote(name string, step int) string {
	lower := strings.ToLower(name)
	if lower == "butter" || strings.HasSuffix(lower, " butter") && !strings.Contains(lower, "peanut") {
		return fmt.Sprintf("cut into pieces, for step %d", step)
	}
	if strings.Contains(lower, "cream cheese") {
		return fmt.Sprintf("let soften, for step %d", step)
	}
	return ""
}

// lastClause is the text since the last sentence or clause break. A closing
// parenthesis ends one too: "4 cloves garlic (minced), 1 tsp oregano" doesn't
// mince the oregano.
func lastClause(text string) string {
	if i := strings.LastIndexAny(text, ".;\n:)"); i >= 0 {
		return text[i+1:]
	}
	return text
}

// Prep verbs, as done to the ingredient: "Trim and slice" → "trimmed and sliced".
var prepVerbs = map[string]string{
	"slice": "sliced", "sliced": "sliced", "dice": "diced", "diced": "diced", "mince": "minced",
	"minced": "minced", "chop": "chopped", "chopped": "chopped", "quarter": "quartered",
	"quartered": "quartered", "halve": "halved", "halved": "halved", "zest": "zested", "zested": "zested",
	"grate": "grated", "grated": "grated", "peel": "peeled", "peeled": "peeled", "core": "cored",
	"cored": "cored", "trim": "trimmed", "trimmed": "trimmed", "juice": "juiced", "shred": "shredded",
	"shredded": "shredded", "cube": "cubed", "cubed": "cubed", "crush": "crushed", "crushed": "crushed",
	"pit": "pitted", "pitted": "pitted", "drain": "drained", "drained": "drained", "rinse": "rinsed",
	"rinsed": "rinsed", "melt": "melted", "melted": "melted", "soften": "softened", "tear": "torn",
	"pat": "patted dry", "julienne": "julienned", "smash": "smashed",
}

var prepAdverbs = map[string]bool{"thinly": true, "finely": true, "roughly": true, "coarsely": true, "thickly": true}

// prepFillers may sit between prep verbs and the ingredient they apply to:
// "Halve, peel, and finely dice 1 shallot". Anything else ends the run, so a
// word that belongs to something earlier in the sentence never lands on the
// wrong ingredient.
var prepFillers = map[string]bool{
	"and": true, "or": true, "the": true, "a": true, "an": true, "then": true, "from": true, "half": true,
	"of": true, "your": true, "remaining": true, "tsp": true, "tbsp": true, "cup": true, "cups": true,
	"oz": true, "clove": true, "cloves": true, "lb": true, "g": true, "can": true, "cans": true,
	"each": true,
}

// closeFillers may sit between a participle and its ingredient: "diced 1 Tbsp butter".
var closeFillers = map[string]bool{
	"the": true, "a": true, "an": true, "half": true, "of": true, "your": true, "remaining": true,
	"tsp": true, "tbsp": true, "cup": true, "cups": true, "oz": true, "clove": true, "cloves": true,
	"lb": true, "g": true,
}

var prepCitrus = map[string]bool{"lime": true, "lemon": true, "orange": true, "pineapple": true, "apple": true, "grapefruit": true}

const fractionRunes = "½¼¾⅓⅔/⁄"

func isNumberish(w string) bool {
	if w == "" {
		return false
	}
	for _, r := range w {
		if !unicode.IsNumber(r) && !strings.ContainsRune(fractionRunes, r) {
			return false
		}
	}
	return true
}

func allNumbers(w string) bool {
	if w == "" {
		return false
	}
	for _, r := range w {
		if !unicode.IsNumber(r) {
			return false
		}
	}
	return true
}

// PrepWords reads the prep verbs right before an ingredient and writes them
// as done to it: "Peel, core, and dice " → "peeled, cored, and diced". It is
// "" when the clause says nothing about it.
func PrepWords(clause string) string {
	words := strings.FieldsFunc(strings.ToLower(clause), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsNumber(r) && !strings.ContainsRune(fractionRunes, r)
	})
	var run []string
	wordBeforeRun := ""
	for i := len(words) - 1; i >= 0; i-- {
		w := words[i]
		_, verb := prepVerbs[w]
		if !verb && !prepAdverbs[w] && !prepFillers[w] && !isNumberish(w) {
			wordBeforeRun = w
			break
		}
		run = append([]string{w}, run...)
	}
	// "lime zest", "pineapple juice": a noun, not something done to the next ingredient.
	for _, w := range run {
		if _, verb := prepVerbs[w]; verb {
			if (w == "zest" || w == "juice") && prepCitrus[wordBeforeRun] {
				return ""
			}
			break
		}
	}
	var out []string
	joinedByOr := map[int]bool{}
	for i, w := range run {
		done, ok := prepVerbs[w]
		if !ok || w == "trim" || w == "trimmed" {
			continue
		}
		// A participle only counts right before the ingredient ("add diced
		// butter"); only amounts and articles may sit between them, or another
		// participle ("peeled and diced onion").
		if done == w && slices.ContainsFunc(run[i+1:], func(x string) bool {
			return !closeFillers[x] && !allNumbers(x) && x != "and" && prepVerbs[x] != x
		}) {
			continue
		}
		if slices.ContainsFunc(out, func(o string) bool { return strings.HasSuffix(o, done) }) {
			continue
		}
		if i > 0 && run[i-1] == "or" {
			joinedByOr[len(out)] = true
		}
		if i > 0 && prepAdverbs[run[i-1]] {
			out = append(out, run[i-1]+" "+done)
		} else {
			out = append(out, done)
		}
	}
	if len(out) == 0 {
		return ""
	}
	// "minced or grated", "peeled, cored, and diced".
	text := out[0]
	for i := 1; i < len(out); i++ {
		joiner := "and"
		if joinedByOr[i] {
			joiner = "or"
		}
		switch {
		case i < len(out)-1:
			text += ", " + out[i]
		case len(out) > 2:
			text += ", " + joiner + " " + out[i]
		default:
			text += " " + joiner + " " + out[i]
		}
	}
	return text
}

var cutWords = map[string]bool{
	"strips": true, "pieces": true, "wedges": true, "rounds": true, "cubes": true, "chunks": true, "slices": true,
	"halves": true, "quarters": true, "florets": true, "coins": true, "matchsticks": true, "planks": true,
	"rings": true, "thirds": true, "bites": true, "segments": true,
}

// TrailingPrep is how a step cuts something, written after its name: "into
// strips", "into ½-inch pieces", "lengthwise". It is "" when the words after
// it are about something else ("into a bowl").
func TrailingPrep(text string) string {
	end := strings.IndexAny(text, ".;,:\n(")
	if end < 0 {
		end = len(text)
	}
	lower := strings.ToLower(strings.TrimSpace(text[:end]))
	for _, lead := range []string{"into ", "lengthwise", "crosswise", "in half"} {
		if !strings.HasPrefix(lower, lead) {
			continue
		}
		if lead == "into " {
			words := strings.Fields(strings.TrimPrefix(lower, lead))
			if len(words) == 0 || len(words) > 3 || !cutWords[words[len(words)-1]] {
				return ""
			}
		}
		words := strings.Fields(lower)
		if len(words) > 4 {
			words = words[:4]
		}
		return strings.Join(words, " ")
	}
	return ""
}

// waterAmountRe splits an amount of water into its amount and the rest:
// "1 ½ cups" and "reserved pasta cooking water".
var waterAmountRe = regexp.MustCompile(`(?i)^(.*?(?:cups?|tbsp|tablespoons?|tsp|teaspoons?|ml|fl oz|oz|quarts?|qt))\s+(?:of\s+)?(.*)$`)

// waterNumberRe splits "1½ cups" into "1½" and "cups".
var waterNumberRe = regexp.MustCompile(`^([\d½¼¾⅓⅔⅛ ./]+?)\s*([A-Za-z].*)$`)

// waterItem is the checklist row for an amount of water in a step: "1 ½
// cups | Pasta cooking water | set aside" when the step says to reserve it,
// "1 cup | Pasta cooking water | reserved" when a later step uses it.
func waterItem(text, name, clause string, step, n int) (CookStepItem, bool) {
	m := waterAmountRe.FindStringSubmatch(strings.TrimSpace(text))
	if m == nil {
		return CookStepItem{}, false
	}
	amount := strings.TrimSpace(m[1])
	amount = strings.NewReplacer("tablespoons", "Tbsp", "tablespoon", "Tbsp", "tbsp", "Tbsp", "TBSP", "Tbsp", "teaspoons", "tsp", "teaspoon", "tsp").Replace(amount)
	// "1½ cups" reads like every other row: "1 ½ cups".
	if n := waterNumberRe.FindStringSubmatch(amount); n != nil {
		if q, err := ingredients.ParseQuantity(strings.TrimSpace(n[1])); err == nil {
			amount = q.Format() + " " + n[2]
		}
	}
	prep := ""
	lowerClause := strings.ToLower(strings.TrimSpace(clause))
	switch {
	case strings.HasSuffix(lowerClause, "reserve") || strings.HasSuffix(lowerClause, "save") || strings.HasSuffix(lowerClause, "set aside"):
		prep = "set aside before draining"
	case strings.Contains(strings.ToLower(m[2]), "reserved"):
		prep = "reserved"
	}
	return CookStepItem{
		ID: fmt.Sprintf("water@%d-%d", step, n), IngredientIndex: NoIngredient, Name: name, AmountText: amount, Prep: prep,
	}, true
}

// clauseAmountRe is an amount, a range allowed, right before "remaining":
// "1-2 Tbsp remaining".
var clauseAmountRe = regexp.MustCompile(`(?i)(\d[\d½¼¾⅓⅔⅛/.]*(?:\s*[-–]\s*\d[\d½¼¾⅓⅔⅛/.]*)?\s*(?:tbsp|tablespoons?|tsp|teaspoons?|cups?|oz|g))\s+remaining\s*$`)

// clauseAmount is the amount a clause writes before "remaining", or "".
func clauseAmount(clause string) string {
	m := clauseAmountRe.FindStringSubmatch(clause)
	if m == nil {
		return ""
	}
	return strings.ReplaceAll(strings.ReplaceAll(m[1], "tablespoons", "Tbsp"), "tbsp", "Tbsp")
}

// toTasteClause reports "as many remaining", "as much remaining", "any
// remaining": the cook decides how much.
func toTasteClause(clause string) bool {
	lower := strings.ToLower(clause)
	// "drizzle with any remaining hot sauce if desired": a garnish, to taste.
	return strings.Contains(lower, "as many") || strings.Contains(lower, "as much") || strings.HasSuffix(strings.TrimSpace(lower), "any remaining")
}

func endsWithRemaining(clause string) bool {
	words := strings.FieldsFunc(strings.ToLower(clause), func(r rune) bool { return !unicode.IsLetter(r) })
	n := len(words)
	return n > 0 && words[n-1] == "remaining" ||
		n >= 3 && words[n-3] == "rest" && words[n-2] == "of" && words[n-1] == "the"
}

// leadingPart is "greens" in "2 scallion greens": a word right after the name.
// describes reports whether the text after a mention says how it is
// ("chicken is cooked through") rather than what to do with it.
func describes(after string) bool {
	lower := strings.ToLower(after)
	return strings.HasPrefix(lower, " is ") || strings.HasPrefix(lower, " are ")
}

// inPanWith reports whether the clause ends "to pan with ": the ingredient is
// already in the pan.
func inPanWith(clause string) bool {
	return vesselOf.MatchString(strings.ToLower(strings.TrimSpace(clause)))
}

// vesselOf ends a clause that names a pan by what was in it: "to pan with
// bell pepper", "in the pan used for the zucchini", "in the same skillet as
// the chicken", "pot from the pasta". The ingredient after it is already
// cooked, often already out of the pan, so it isn't added in this step.
var vesselOf = regexp.MustCompile(`\b(?:pan|pot|skillet|bowl|sheet|wok|saucepan|dutch oven|baking dish|dish)\s+` +
	`(?:with|(?:you\s+)?used\s+(?:for|to\s+(?:cook|sear|brown|roast|toast|fry))|as|from)(?:\s+(?:the|your))?$`)

func leadingPart(text string) string {
	lower := strings.ToLower(text)
	for _, part := range []string{"whites", "greens", "wedges", "zest"} {
		if strings.HasPrefix(lower, " "+part) {
			return part
		}
	}
	return ""
}

// splitPart is true for a part an ingredient was split into ("whites",
// "greens"), which has no count of its own.
func splitPart(word string) bool {
	return word == "whites" || word == "greens"
}

func isCountUnit(unit string) bool {
	return unit == "" || unit == "count"
}

// shareWord is how much of a split part a clause takes, in its own words:
// "stir in half the" is "half". "" when it names no share.
func shareWord(clause string) string {
	lower := strings.TrimSpace(strings.ToLower(clause))
	lower = strings.TrimSpace(strings.TrimSuffix(strings.TrimSuffix(lower, " the"), " of"))
	for _, share := range []string{"half", "a third", "a quarter", "a few", "some"} {
		if strings.HasSuffix(lower, " "+share) || lower == share {
			return share
		}
	}
	return ""
}

// splitParts reads "separating whites from greens" as two sub-rows.
func splitParts(text, name string) []string {
	lower := strings.ToLower(text)
	if i := strings.IndexAny(lower, ".;"); i >= 0 {
		lower = lower[:i]
	}
	if strings.Contains(lower, "white") && strings.Contains(lower, "green") &&
		(strings.Contains(lower, "separat") || strings.Contains(lower, " and ")) {
		return []string{singularName(name) + " whites", singularName(name) + " greens"}
	}
	return nil
}

func singularName(name string) string {
	if strings.HasSuffix(name, "s") && !strings.HasSuffix(name, "ss") {
		return name[:len(name)-1]
	}
	return name
}

// isWedge is true for a lime or lemon wedge item ("Lemon wedge", "Lime wedges").
func isWedge(name string) bool {
	lower := strings.ToLower(name)
	return strings.HasSuffix(lower, " wedge") || strings.HasSuffix(lower, " wedges")
}
