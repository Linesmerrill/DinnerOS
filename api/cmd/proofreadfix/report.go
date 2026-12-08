package main

import (
	"fmt"
	"io"
	"regexp"
	"sort"
	"strings"
)

// counts is changes and skips per op and pattern, by where the document sits.
type countKey struct{ op, pattern string }

type countRow struct {
	changes map[string]int // by kind
	done    int
	changed int
}

func tally(docs []docPlan) (map[countKey]*countRow, []countKey) {
	rows := map[countKey]*countRow{}
	get := func(op Op) *countRow {
		k := countKey{op.Op, op.Pattern}
		if rows[k] == nil {
			rows[k] = &countRow{changes: map[string]int{}}
		}
		return rows[k]
	}
	for _, d := range docs {
		for _, c := range d.Changes {
			get(c.Op).changes[d.Kind]++
		}
		if d.Kind == kindCopy {
			continue
		}
		for _, s := range d.Skips {
			r := get(s.Op)
			if s.Outcome == outcomeDone {
				r.done++
			} else {
				r.changed++
			}
		}
	}
	keys := make([]countKey, 0, len(rows))
	for k := range rows {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(a, b int) bool {
		if keys[a].op != keys[b].op {
			return keys[a].op < keys[b].op
		}
		return keys[a].pattern < keys[b].pattern
	})
	return rows, keys
}

var tagRe = regexp.MustCompile(`<[^>]+>`)

func words(s string) []string { return strings.Fields(tagRe.ReplaceAllString(s, " ")) }

// wordDiff gives each changed stretch of b against a, with a few words of
// context: "…add coated pork (discard…" → "…add coated chicken (discard…".
func wordDiff(a, b string) [][2]string {
	x, y := words(a), words(b)
	n, m := len(x), len(y)
	lcs := make([][]int, n+1)
	for i := range lcs {
		lcs[i] = make([]int, m+1)
	}
	for i := n - 1; i >= 0; i-- {
		for j := m - 1; j >= 0; j-- {
			if x[i] == y[j] {
				lcs[i][j] = lcs[i+1][j+1] + 1
			} else {
				lcs[i][j] = max(lcs[i+1][j], lcs[i][j+1])
			}
		}
	}
	var out [][2]string
	i, j := 0, 0
	for i < n || j < m {
		if i < n && j < m && x[i] == y[j] {
			i, j = i+1, j+1
			continue
		}
		si, sj := i, j
		for i < n || j < m {
			if i < n && j < m && x[i] == y[j] {
				break
			}
			if j >= m || (i < n && lcs[i+1][j] >= lcs[i][j+1]) {
				i++
			} else {
				j++
			}
		}
		const ctx = 3
		pre := strings.Join(x[max(0, si-ctx):si], " ")
		post := strings.Join(x[i:min(n, i+ctx)], " ")
		join := func(mid string) string {
			return strings.TrimSpace("…" + strings.TrimSpace(pre+" "+mid+" "+post) + "…")
		}
		out = append(out, [2]string{join(strings.Join(x[si:i], " ")), join(strings.Join(y[sj:j], " "))})
	}
	return out
}

func quoteMD(s string) string { return strings.ReplaceAll(s, "|", "\\|") }

// writeReport writes the run as markdown. Starter recipes and Shared Recipes
// entries are listed change by change; other households' copies only as
// counts.
func writeReport(w io.Writer, plan *Plan, docs []docPlan, database, mode string, copies bool, when string) {
	fmt.Fprintf(w, "# Proofread data fixes: %s\n\n", mode)
	fmt.Fprintf(w, "Plan `%s`, database `%s`, %s.\n\n", plan.Name, database, when)
	var starters, entries, copyDocs, copyChanges int
	for _, d := range docs {
		if len(d.Changes) == 0 {
			continue
		}
		switch d.Kind {
		case kindStarter:
			starters++
		case kindEntry:
			entries++
		case kindCopy:
			copyDocs++
			copyChanges += len(d.Changes)
		}
	}
	fmt.Fprintf(w, "Would change %d starter recipes and %d Shared Recipes entries.", starters, entries)
	if copies {
		fmt.Fprintf(w, " Also %d other households' unedited copies (%d changes): counts only.\n\n", copyDocs, copyChanges)
	} else {
		fmt.Fprintf(w, " Other households' unedited copies that the same fixes would change: %d (%d changes), left alone unless run with -copies.\n\n", copyDocs, copyChanges)
	}

	rows, keys := tally(docs)
	fmt.Fprintf(w, "| Op | Pattern | Starter recipes | Shared Recipes | Copies (counts only) | Already fixed | No longer in old state |\n|---|---|---|---|---|---|---|\n")
	for _, k := range keys {
		r := rows[k]
		fmt.Fprintf(w, "| %s | %s | %d | %d | %d | %d | %d |\n", k.op, k.pattern, r.changes[kindStarter], r.changes[kindEntry], r.changes[kindCopy], r.done, r.changed)
	}

	fmt.Fprintf(w, "\n## Every change\n\nEach line says where it applies: starter (the starter library, Merrill's household) and Shared Recipes.\n")
	type line struct {
		text  string
		kinds map[string]bool
	}
	type recipeLines struct {
		title, key string
		order      []string
		lines      map[string]*line
	}
	byRecipe := map[string]*recipeLines{}
	var order []string
	for _, d := range docs {
		if d.Kind == kindCopy || len(d.Changes) == 0 {
			continue
		}
		rl := byRecipe[d.Recipe.CatalogKey]
		if rl == nil {
			rl = &recipeLines{title: d.Recipe.Title, key: d.Recipe.CatalogKey, lines: map[string]*line{}}
			byRecipe[d.Recipe.CatalogKey] = rl
			order = append(order, d.Recipe.CatalogKey)
		}
		for _, c := range d.Changes {
			var text string
			if c.Op.Op == OpEditStep {
				var parts []string
				for _, p := range wordDiff(c.Before, c.After) {
					parts = append(parts, fmt.Sprintf("\"%s\" → \"%s\"", p[0], p[1]))
				}
				text = fmt.Sprintf("step %d (%s): %s", c.Op.Step, c.Op.Pattern, strings.Join(parts, "; "))
			} else {
				text = fmt.Sprintf("%s (%s): %s → %s", c.Op.Op, c.Op.Pattern, c.Before, c.After)
			}
			l := rl.lines[text]
			if l == nil {
				l = &line{text: text, kinds: map[string]bool{}}
				rl.lines[text] = l
				rl.order = append(rl.order, text)
			}
			l.kinds[d.Kind] = true
		}
	}
	sort.Slice(order, func(a, b int) bool {
		ta, tb := byRecipe[order[a]].title, byRecipe[order[b]].title
		if ta != tb {
			return ta < tb
		}
		return order[a] < order[b]
	})
	for _, k := range order {
		rl := byRecipe[k]
		fmt.Fprintf(w, "\n### %s (%s)\n\n", rl.title, rl.key)
		for _, t := range rl.order {
			l := rl.lines[t]
			var where []string
			for _, kind := range []string{kindStarter, kindEntry} {
				if l.kinds[kind] {
					where = append(where, kind)
				}
			}
			fmt.Fprintf(w, "- %s [%s]\n", quoteMD(l.text), strings.Join(where, ", "))
		}
	}

	fmt.Fprintf(w, "\n## Left alone on purpose (%d)\n\n", len(plan.LeftAlone))
	for _, n := range plan.LeftAlone {
		fmt.Fprintf(w, "- %v **%s** (%s), %s: %s\n", n.Items, n.Title, n.CatalogKey, n.Pattern, n.Why)
	}
	fmt.Fprintf(w, "\n## Needs a person (%d)\n\n", len(plan.NeedsPerson))
	for _, n := range plan.NeedsPerson {
		fmt.Fprintf(w, "- %v **%s** (%s), %s: %s\n", n.Items, n.Title, n.CatalogKey, n.Pattern, n.Why)
	}
}
