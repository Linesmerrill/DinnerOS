// Command proofreadfix applies the data fixes from the recipe proofread fix
// list (plan.json): amounts missing at some sizes, a can or thumb for a bare
// count, servings notes left in a step, and steps that name a protein the list
// doesn't have. It changes the starter household's recipes and their Shared
// Recipes entries; other households' unedited copies are only counted unless
// -copies is given. Every fix names the state it changes from and is skipped
// once a recipe isn't in it, so running it twice changes nothing.
//
// It is a dry run unless -apply is given. Apply needs a backup made by a dry
// run in the last -max-age (default 2h) that holds every document it will
// change:
//
//	MONGODB_URI=... MONGODB_DATABASE=dinneros STARTER_RECIPES_HOUSEHOLD_ID=<id> \
//	  go run ./cmd/proofreadfix -backup <new file> -report <report.md>   # dry run, writes the backup
//	  go run ./cmd/proofreadfix -apply -backup <that file>               # writes
//	  go run ./cmd/proofreadfix -restore <that file> [-apply]            # puts the backed-up documents back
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
	"strings"
	"syscall"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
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
	apply, dryRun, copies bool
	backup, report        string
	restore               string
	starter               string
	maxAge                time.Duration
}

func parse(args []string, getenv func(string) string, out io.Writer) (options, error) {
	var o options
	flags := flag.NewFlagSet("proofreadfix", flag.ContinueOnError)
	flags.SetOutput(out)
	flags.BoolVar(&o.apply, "apply", false, "write the fixes (default is a dry run)")
	flags.BoolVar(&o.dryRun, "dry-run", false, "only report (the default)")
	flags.BoolVar(&o.copies, "copies", false, "also fix other households' unedited copies (needs Merrill's OK)")
	flags.StringVar(&o.backup, "backup", "", "dry run: write the backup here (a new file); apply: the backup to check")
	flags.StringVar(&o.report, "report", "", "write the markdown report here")
	flags.StringVar(&o.restore, "restore", "", "put the documents in this backup back (with -apply)")
	flags.StringVar(&o.starter, "starter", getenv("STARTER_RECIPES_HOUSEHOLD_ID"), "starter household id")
	flags.DurationVar(&o.maxAge, "max-age", 2*time.Hour, "how old a backup apply accepts")
	if err := flags.Parse(args); err != nil {
		return o, err
	}
	if o.apply && o.dryRun {
		return o, errors.New("-apply and -dry-run don't go together")
	}
	if o.apply && o.restore == "" && o.backup == "" {
		return o, errors.New("-apply needs -backup: make one with a dry run first")
	}
	return o, nil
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
	if o.restore != "" {
		n, err := restore(ctx, db, o.restore, o.apply)
		if err != nil {
			return err
		}
		verb := "would put back"
		if o.apply {
			verb = "put back"
		}
		fmt.Fprintf(out, "%s %d documents from %s\n", verb, n, o.restore)
		return nil
	}
	plan, hash, err := loadPlan(planJSON)
	if err != nil {
		return err
	}
	starter, err := bson.ObjectIDFromHex(strings.TrimSpace(o.starter))
	if err != nil {
		return errors.New("-starter (or STARTER_RECIPES_HOUSEHOLD_ID) must be the starter household id")
	}
	docs, err := gather(ctx, db, &plan, starter)
	if err != nil {
		return err
	}
	targets := writable(docs, o.copies)
	writes := 0
	for _, d := range targets {
		writes += len(d.Changes)
	}

	mode := "dry run"
	if o.apply {
		mode = "apply"
	}
	if o.report != "" {
		f, err := os.Create(o.report)
		if err != nil {
			return err
		}
		writeReport(f, &plan, docs, database, mode, o.copies, now().UTC().Format(time.RFC3339))
		if err := f.Close(); err != nil {
			return err
		}
	}
	summary(out, docs, o.copies)

	if !o.apply {
		if o.backup != "" {
			if err := writeBackup(ctx, db, o.backup, targets, backupHeader{Plan: plan.Name, PlanHash: hash, Database: database, CreatedAt: now().UTC()}); err != nil {
				return err
			}
			fmt.Fprintf(out, "backed up %d documents to %s\n", len(targets), o.backup)
		}
		fmt.Fprintf(out, "dry run: %d changes in %d documents, nothing written\n", writes, len(targets))
		return nil
	}
	if len(targets) == 0 {
		fmt.Fprintln(out, "nothing to change")
		return nil
	}
	if err := checkBackup(o.backup, database, hash, o.maxAge, now(), targets); err != nil {
		return err
	}
	res, err := applyDocs(ctx, db, targets, now().UTC())
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "applied %d changes to %d documents (%d Shared Recipes entries re-published); %d changed since the dry run and were left alone\n",
		res.Writes, res.Docs, res.EntriesRefreshed, res.Conflicts)
	return nil
}

func summary(out io.Writer, docs []docPlan, copies bool) {
	rows, keys := tally(docs)
	fmt.Fprintf(out, "%-14s %-55s %8s %8s %8s %6s %8s\n", "op", "pattern", "starter", "shared", "copies", "done", "changed")
	for _, k := range keys {
		r := rows[k]
		fmt.Fprintf(out, "%-14s %-55s %8d %8d %8d %6d %8d\n", k.op, k.pattern, r.changes[kindStarter], r.changes[kindEntry], r.changes[kindCopy], r.done, r.changed)
	}
	if !copies {
		fmt.Fprintln(out, "copies are counted only; -copies writes them")
	}
}
