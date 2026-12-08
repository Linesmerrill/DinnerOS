// Command proofread writes every recipe as the app shows it, one JSON object
// per line, for a person to proofread, and prints the lines its checks flag
// (Merrill, Dec 7 2026). It only reads. Meal-kit starters are written once
// each (their copies in every household read the same); every household's
// own recipes are written as they are.
//
//	MONGODB_URI=... MONGODB_DATABASE=... go run ./cmd/proofread starters.jsonl households.jsonl
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"time"

	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

func main() {
	uri, name := os.Getenv("MONGODB_URI"), os.Getenv("MONGODB_DATABASE")
	if uri == "" || name == "" || len(os.Args) != 3 {
		log.Fatal("usage: MONGODB_URI=... MONGODB_DATABASE=... proofread starters.jsonl households.jsonl")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	client, err := mongo.Connect(options.Client().ApplyURI(uri))
	if err != nil {
		log.Fatal(err)
	}
	defer client.Disconnect(ctx)
	starters, households := open(os.Args[1]), open(os.Args[2])
	seen := map[string]bool{}
	counts := map[string]int{}
	flagged := 0
	err = recipes.ScanRecipes(ctx, client.Database(name).Collection(recipes.RecipesCollection), func(r recipes.Recipe) error {
		w := households
		if r.Source == "hellofresh" {
			key := r.SourceRecipeID
			if key == "" {
				key = r.Name
			}
			if seen[key] {
				return nil
			}
			seen[key] = true
			w = starters
		}
		rec := recipes.Proof(r)
		counts[r.Source]++
		if len(rec.Flags) > 0 {
			flagged++
			for _, f := range rec.Flags {
				fmt.Printf("FLAG %s %q %s\n", rec.ID, rec.Title, f)
			}
		}
		b, err := json.Marshal(rec)
		if err != nil {
			return err
		}
		_, err = w.Write(append(b, '\n'))
		return err
	})
	if err != nil {
		log.Fatal(err)
	}
	starters.Flush()
	households.Flush()
	fmt.Printf("recipes by source %v, flagged %d\n", counts, flagged)
}

func open(path string) *bufio.Writer {
	f, err := os.Create(path)
	if err != nil {
		log.Fatal(err)
	}
	return bufio.NewWriter(f)
}
