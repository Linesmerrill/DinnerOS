// Command proofread renders recipes as the app shows them, for a person to
// proofread, and checks every step line (Merrill, Dec 7 2026). It only reads.
//
//	MONGODB_URI=... MONGODB_DATABASE=... proofread export <out.jsonl> <starterHouseholdId> <householdId>...
//	    the starter library and the other households' own recipes, at the default servings and at 4
//	MONGODB_URI=... MONGODB_DATABASE=... proofread check <householdId>...
//	    every other household's recipes: counts per problem and the flagged
//	    step text only, with no names or ids
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"slices"
	"sort"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

type rendered struct {
	Servings    int      `json:"servings"`
	Ingredients []string `json:"ingredients"`
	Steps       []string `json:"steps"`
	Flags       []string `json:"flags,omitempty"`
}

type record struct {
	ID         string    `json:"id"`
	SourceType string    `json:"sourceType"`
	Title      string    `json:"title"`
	Default    rendered  `json:"default"`
	At4        *rendered `json:"at4,omitempty"`
}

func main() {
	uri, name := os.Getenv("MONGODB_URI"), os.Getenv("MONGODB_DATABASE")
	if uri == "" || name == "" || len(os.Args) < 3 {
		log.Fatal("usage: proofread export <out.jsonl> <householdId>... | proofread check <householdId>...")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	client, err := mongo.Connect(options.Client().ApplyURI(uri))
	if err != nil {
		log.Fatal(err)
	}
	defer client.Disconnect(ctx)
	coll := client.Database(name).Collection(recipes.RecipesCollection)
	switch os.Args[1] {
	case "export":
		export(ctx, coll, os.Args[2], os.Args[3:])
	case "export-all":
		exportAll(ctx, coll, os.Args[2], os.Args[3:])
	case "check":
		check(ctx, coll, os.Args[2:])
	case "fixlist":
		fixList(ctx, coll, os.Args[2], os.Args[3:])
	default:
		log.Fatal("export or check")
	}
}

func render(r recipes.Recipe, servings int) rendered {
	p := recipes.ProofAt(r, servings)
	return rendered{Servings: p.Servings, Ingredients: p.Ingredients, Steps: p.Steps, Flags: p.Flags}
}

func export(ctx context.Context, coll *mongo.Collection, path string, households []string) {
	f, err := os.Create(path)
	if err != nil {
		log.Fatal(err)
	}
	w := bufio.NewWriter(f)
	n := 0
	err = recipes.ScanRecipes(ctx, coll, func(r recipes.Recipe) error {
		// The first household is the starter library: all of it. The others
		// add only the recipes they made themselves, not their starter copies.
		switch {
		case r.HouseholdID == households[0]:
		case slices.Contains(households[1:], r.HouseholdID) && r.Source != "hellofresh":
		default:
			return nil
		}
		p := recipes.Proof(r)
		rec := record{ID: r.ID, SourceType: r.Source, Title: r.Name, Default: render(r, p.Servings)}
		if p.Servings != 4 && slices.Contains(r.Servings, 4) {
			at := render(r, 4)
			rec.At4 = &at
		}
		b, err := json.Marshal(rec)
		if err != nil {
			return err
		}
		n++
		_, err = w.Write(append(b, '\n'))
		return err
	})
	if err != nil {
		log.Fatal(err)
	}
	w.Flush()
	f.Close()
	fmt.Printf("exported %d recipes\n", n)
}

func check(ctx context.Context, coll *mongo.Collection, exclude []string) {
	counts := map[string]int{}
	var lines []string
	recipesSeen := 0
	err := recipes.ScanRecipes(ctx, coll, func(r recipes.Recipe) error {
		if slices.Contains(exclude, r.HouseholdID) || r.Source == "hellofresh" {
			return nil
		}
		recipesSeen++
		sizes := []int{recipes.Proof(r).Servings}
		if slices.Contains(r.Servings, 4) && sizes[0] != 4 {
			sizes = append(sizes, 4)
		}
		base := recipes.ProofAt(r, sizes[0]).Steps
		for _, n := range sizes {
			for i, step := range recipes.ProofAt(r, n).Steps {
				if n != sizes[0] && i < len(base) && !slices.Equal(recipes.StepNumbers(step), recipes.StepNumbers(base[i])) {
					counts["step number scaled"]++
					lines = append(lines, fmt.Sprintf("[step number scaled, %d servings] %s", n, step))
				}
				for _, problem := range recipes.StepProblems(step) {
					kind, _, _ := strings.Cut(problem, ":")
					counts[kind]++
					lines = append(lines, fmt.Sprintf("[%s, %d servings] %s", kind, n, step))
				}
			}
		}
		return nil
	})
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("recipes checked: %d\n", recipesSeen)
	kinds := make([]string, 0, len(counts))
	for k := range counts {
		kinds = append(kinds, k)
	}
	sort.Strings(kinds)
	for _, k := range kinds {
		fmt.Printf("%s: %d\n", k, counts[k])
	}
	for _, l := range lines {
		fmt.Println(l)
	}
}

// exportAll writes every starter recipe once (one copy per HelloFresh recipe,
// taken from the first listed household that has it), plus the listed
// households' own recipes (Hark, Dec 7 2026: "every recipe that exists").
// Nothing else of any household is written.
func exportAll(ctx context.Context, coll *mongo.Collection, path string, households []string) {
	rank := func(h string) int {
		if i := slices.Index(households, h); i >= 0 {
			return i
		}
		return len(households)
	}
	best := map[string]recipes.Recipe{}
	var order []string
	var own []recipes.Recipe
	err := recipes.ScanRecipes(ctx, coll, func(r recipes.Recipe) error {
		if r.Source != "hellofresh" || r.SourceRecipeID == "" {
			if slices.Contains(households, r.HouseholdID) {
				own = append(own, r)
			}
			return nil
		}
		prev, ok := best[r.SourceRecipeID]
		if !ok {
			order = append(order, r.SourceRecipeID)
		}
		if !ok || rank(r.HouseholdID) < rank(prev.HouseholdID) {
			best[r.SourceRecipeID] = r
		}
		return nil
	})
	if err != nil {
		log.Fatal(err)
	}
	f, err := os.Create(path)
	if err != nil {
		log.Fatal(err)
	}
	w := bufio.NewWriter(f)
	write := func(r recipes.Recipe) {
		p := recipes.Proof(r)
		rec := record{ID: r.ID, SourceType: r.Source, Title: r.Name, Default: render(r, p.Servings)}
		if p.Servings != 4 && slices.Contains(r.Servings, 4) {
			at := render(r, 4)
			rec.At4 = &at
		}
		b, err := json.Marshal(rec)
		if err != nil {
			log.Fatal(err)
		}
		w.Write(append(b, '\n'))
	}
	for _, id := range order {
		write(best[id])
	}
	for _, r := range own {
		write(r)
	}
	w.Flush()
	f.Close()
	fmt.Printf("exported %d starters and %d own recipes\n", len(order), len(own))
}
