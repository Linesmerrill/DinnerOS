package recipeproofread

import (
	"fmt"
	"io"
	"sort"
	"strings"

	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// CannedCounts is what the canned-amounts fixes would change, by where the
// document sits (KindStarter, KindEntry, KindCopy).
type CannedCounts struct {
	// Lines are ingredient amounts changed, by kind, item and serving size.
	Lines map[string]map[string]map[int]int
	// Steps are step edits, by kind.
	Steps map[string]int
	// Docs are documents with a change, by kind.
	Docs map[string]int
}

// CountCanned tallies the canned-amounts changes in docs.
func CountCanned(docs []Doc) CannedCounts {
	c := CannedCounts{Lines: map[string]map[string]map[int]int{}, Steps: map[string]int{}, Docs: map[string]int{}}
	for _, d := range docs {
		if len(d.Changes) == 0 {
			continue
		}
		c.Docs[d.Kind]++
		for _, ch := range d.Changes {
			switch ch.Op.Op {
			case OpCountToWeight:
				if c.Lines[d.Kind] == nil {
					c.Lines[d.Kind] = map[string]map[int]int{}
				}
				if c.Lines[d.Kind][ch.Op.Ingredient] == nil {
					c.Lines[d.Kind][ch.Op.Ingredient] = map[int]int{}
				}
				c.Lines[d.Kind][ch.Op.Ingredient][ch.Servings]++
			case OpEditStep:
				c.Steps[d.Kind]++
			}
		}
	}
	return c
}

// LineTotal is the ingredient amounts changed of one kind.
func (c CannedCounts) LineTotal(kind string) int {
	n := 0
	for _, by := range c.Lines[kind] {
		for _, k := range by {
			n += k
		}
	}
	return n
}

// WriteCannedReport writes the canned-amounts run as markdown: counts by
// item and serving size, every change to a starter or Shared Recipes entry,
// other households' copies as counts only, and what's left for a person.
func WriteCannedReport(w io.Writer, plan *Plan, notes []CannedNote, docs []Doc, database, mode, when string) {
	c := CountCanned(docs)
	fmt.Fprintf(w, "# Canned amounts: %s\n\n", mode)
	fmt.Fprintf(w, "Plan `%s`, database `%s`, %s.\n\n", plan.Name, database, when)
	fmt.Fprintf(w, "Starter cards count some canned food by the can with no unit (\"1 Black Beans\"). Each such line gets the can size the other starters use, times its count, at every serving size.\n\n")
	fmt.Fprintf(w, "| Item | One can | Shown as |\n|---|---|---|\n")
	items := recipes.CannedItems()
	sort.Strings(items)
	for _, it := range items {
		size, _ := recipes.CanOunces(it)
		fmt.Fprintf(w, "| %s | %s oz (`%s`) | %s |\n", it, size.Format(), size.String(), shownOz(size))
	}

	fmt.Fprintf(w, "\n## Counts\n\n")
	fmt.Fprintf(w, "- Starter recipes changed: %d (%d ingredient lines, %d step edits)\n", c.Docs[KindStarter], c.LineTotal(KindStarter), c.Steps[KindStarter])
	fmt.Fprintf(w, "- Shared Recipes entries changed: %d (%d ingredient lines, %d step edits)\n", c.Docs[KindEntry], c.LineTotal(KindEntry), c.Steps[KindEntry])
	fmt.Fprintf(w, "- Other households' unedited copies the same fixes would change, counted only and never changed: %d (%d ingredient lines, %d step edits)\n\n",
		c.Docs[KindCopy], c.LineTotal(KindCopy), c.Steps[KindCopy])

	sizes := map[int]bool{}
	names := map[string]bool{}
	for _, byItem := range c.Lines {
		for item, by := range byItem {
			names[item] = true
			for s := range by {
				sizes[s] = true
			}
		}
	}
	var sv []int
	for s := range sizes {
		sv = append(sv, s)
	}
	sort.Ints(sv)
	var nm []string
	for n := range names {
		nm = append(nm, n)
	}
	sort.Strings(nm)
	for _, kind := range []string{KindStarter, KindEntry, KindCopy} {
		label := map[string]string{KindStarter: "Starter recipes", KindEntry: "Shared Recipes entries", KindCopy: "Other households' copies (counts only)"}[kind]
		fmt.Fprintf(w, "### Ingredient lines: %s\n\n| Item |", label)
		for _, s := range sv {
			fmt.Fprintf(w, " %d servings |", s)
		}
		fmt.Fprintf(w, " Total |\n|---|")
		for range sv {
			fmt.Fprintf(w, "---|")
		}
		fmt.Fprintf(w, "---|\n")
		total := map[int]int{}
		for _, n := range nm {
			fmt.Fprintf(w, "| %s |", n)
			row := 0
			for _, s := range sv {
				k := c.Lines[kind][n][s]
				total[s] += k
				row += k
				fmt.Fprintf(w, " %d |", k)
			}
			fmt.Fprintf(w, " %d |\n", row)
		}
		fmt.Fprintf(w, "| **All** |")
		all := 0
		for _, s := range sv {
			fmt.Fprintf(w, " %d |", total[s])
			all += total[s]
		}
		fmt.Fprintf(w, " %d |\n\n", all)
	}

	var done, moved int
	for _, d := range docs {
		if d.Kind == KindCopy {
			continue
		}
		for _, s := range d.Skips {
			if s.Op.Op == OpCountToWeight || s.Op.Op == OpEditStep {
				if s.Outcome == outcomeDone {
					done++
				} else {
					moved++
				}
			}
		}
	}
	fmt.Fprintf(w, "Fixes a starter or Shared Recipes entry already has: %d. Fixes whose line no longer matches (left alone): %d.\n", done, moved)

	fmt.Fprintf(w, "\n## Every change\n\nEach line says where it applies: starter (the starter library, Merrill's household) and Shared Recipes.\n")
	type line struct {
		text  string
		kinds map[string]bool
	}
	type group struct {
		title, key string
		order      []string
		lines      map[string]*line
	}
	groups := map[string]*group{}
	var order []string
	for _, d := range docs {
		if d.Kind == KindCopy || len(d.Changes) == 0 {
			continue
		}
		g := groups[d.Recipe.CatalogKey]
		if g == nil {
			g = &group{title: d.Recipe.Title, key: d.Recipe.CatalogKey, lines: map[string]*line{}}
			groups[d.Recipe.CatalogKey] = g
			order = append(order, d.Recipe.CatalogKey)
		}
		for _, ch := range d.Changes {
			text := fmt.Sprintf("%s → %s", ch.Before, ch.After)
			if ch.Op.Op == OpEditStep {
				var parts []string
				for _, p := range wordDiff(ch.Before, ch.After) {
					parts = append(parts, fmt.Sprintf("\"%s\" → \"%s\"", p[0], p[1]))
				}
				text = fmt.Sprintf("step %d: %s", ch.Op.Step, strings.Join(parts, "; "))
			} else if q, err := ingredients.ParseQuantity(ch.setQuantity()); err == nil {
				text += " (shown as " + shownOz(q) + ")"
			}
			l := g.lines[text]
			if l == nil {
				l = &line{text: text, kinds: map[string]bool{}}
				g.lines[text] = l
				g.order = append(g.order, text)
			}
			l.kinds[d.Kind] = true
		}
	}
	sort.Slice(order, func(a, b int) bool {
		ga, gb := groups[order[a]], groups[order[b]]
		if ga.title != gb.title {
			return ga.title < gb.title
		}
		return ga.key < gb.key
	})
	for _, k := range order {
		g := groups[k]
		fmt.Fprintf(w, "\n### %s (%s)\n\n", g.title, g.key)
		for _, t := range g.order {
			var where []string
			for _, kind := range []string{KindStarter, KindEntry} {
				if g.lines[t].kinds[kind] {
					where = append(where, kind)
				}
			}
			fmt.Fprintf(w, "- %s [%s]\n", quoteMD(t), strings.Join(where, ", "))
		}
	}

	fmt.Fprintf(w, "\n## Needs a person (%d)\n\n", len(notes))
	if len(notes) == 0 {
		fmt.Fprintf(w, "None in the starter library.\n")
	}
	for _, n := range notes {
		fmt.Fprintf(w, "- **%s** in %s (%s), %d lines: %s\n", n.Item, n.Title, n.CatalogKey, n.Lines, n.Why)
	}
}

// shownOz is how the app shows an ounce amount.
func shownOz(q ingredients.Quantity) string { return recipes.ShownAmount(q, "oz") }
