// Command proofreadfix reports, read-only, what the recipe-proofread migration
// (migrations/m0006_recipe_proofread.go) would change: the data fixes from the
// Dec 8 2026 recipe proofread (internal/recipeproofread). It never writes; the
// migration makes the changes, after backing up what it changes.
//
//	MONGODB_URI=... MONGODB_DATABASE=dinneros STARTER_RECIPES_HOUSEHOLD_ID=<id> \
//	  go run ./cmd/proofreadfix -report <report.md>
//
// It reads MONGODB_URI (default mongodb://localhost:27017) and MONGODB_DATABASE
// (default dinneros) from the environment and never prints the URI.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"

	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipeproofread"
	"github.com/Linesmerrill/DinnerOS/api/migrations"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, os.Args[1:], os.Getenv, os.Stdout, time.Now); err != nil {
		fmt.Fprintln(os.Stderr, "proofreadfix:", err)
		os.Exit(1)
	}
}

type options struct {
	report, starter string
}

func parse(args []string, getenv func(string) string, out io.Writer) (options, error) {
	var o options
	flags := flag.NewFlagSet("proofreadfix", flag.ContinueOnError)
	flags.SetOutput(out)
	flags.StringVar(&o.report, "report", "", "write the markdown report here")
	flags.StringVar(&o.starter, "starter", getenv("STARTER_RECIPES_HOUSEHOLD_ID"), "starter household id")
	return o, flags.Parse(args)
}

func run(ctx context.Context, args []string, getenv func(string) string, out io.Writer, now func() time.Time) error {
	o, err := parse(args, getenv, out)
	if err != nil {
		return err
	}
	uri := getenv("MONGODB_URI")
	if uri == "" {
		uri = "mongodb://localhost:27017"
	}
	database := getenv("MONGODB_DATABASE")
	if database == "" {
		database = "dinneros"
	}
	connectCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	client, err := mongodb.Connect(connectCtx, mongodb.Config{URI: uri, Database: database, AppName: "dinneros-proofreadfix"})
	if err != nil {
		return errors.New("could not connect to MongoDB") // the error can carry the URI
	}
	defer func() { _ = client.Close(context.Background()) }()
	return runOn(ctx, client.Database(), database, o, out, now)
}

func runOn(ctx context.Context, db *mongo.Database, database string, o options, out io.Writer, now func() time.Time) error {
	plan, _, err := recipeproofread.Load()
	if err != nil {
		return err
	}
	households, err := migrations.ProofreadHouseholds(o.starter)
	if err != nil {
		return err
	}
	docs, err := recipeproofread.Gather(ctx, db, &plan, households, true)
	if err != nil {
		return err
	}
	targets := recipeproofread.Writable(docs)
	writes := map[string]int{}
	n := 0
	for _, d := range targets {
		writes[d.Collection] += len(d.Changes)
		n += len(d.Changes)
	}
	if o.report != "" {
		f, err := os.Create(o.report)
		if err != nil {
			return err
		}
		recipeproofread.WriteReport(f, &plan, docs, database, "dry run", now().UTC().Format(time.RFC3339))
		if err := f.Close(); err != nil {
			return err
		}
	}
	recipeproofread.Summary(out, docs)
	docsBy := map[string]int{}
	for _, d := range targets {
		docsBy[d.Collection]++
	}
	fmt.Fprintf(out, "dry run: %d changes in %d documents (recipes: %d documents, %d changes; recipe_catalog: %d documents, %d changes); copies counted only; nothing written\n",
		n, len(targets), docsBy["recipes"], writes["recipes"], docsBy["recipe_catalog"], writes["recipe_catalog"])
	return nil
}
