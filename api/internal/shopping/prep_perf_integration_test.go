package shopping

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/event"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot/baseline"
	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/pantry"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
	"github.com/Linesmerrill/DinnerOS/api/internal/ratings"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
	"github.com/Linesmerrill/DinnerOS/api/internal/recommendations"
)

// This file is the "Put the Groceries Away" timing check: a household the
// size production has (2,274 recipes, ratings, cooking history, a stocked
// pantry), a week whose handoff bought six bulk packs, and every Done timed
// end to end against MongoDB.
//
// PREP_PERF_RTT_MS adds that many milliseconds to every MongoDB command, to
// see what a Done costs over a network rather than on this machine.

// prepPerfBudget is what one Done may take on a local MongoDB.
const prepPerfBudget = 500 * time.Millisecond

// perfCatalogSize is the largest household catalog in production.
const perfCatalogSize = 2274

// mongoCounter counts MongoDB commands and can add latency to each.
type mongoCounter struct {
	n     atomic.Int64
	delay time.Duration
	mu    sync.Mutex
	by    map[string]int
}

func (c *mongoCounter) monitor() *event.CommandMonitor {
	return &event.CommandMonitor{Started: func(_ context.Context, e *event.CommandStartedEvent) {
		c.n.Add(1)
		c.mu.Lock()
		coll := ""
		if v, err := e.Command.LookupErr(e.CommandName); err == nil {
			coll, _ = v.StringValueOK()
		}
		c.by[e.CommandName+" "+coll]++
		c.mu.Unlock()
		if c.delay > 0 {
			time.Sleep(c.delay)
		}
	}}
}

func (c *mongoCounter) reset() map[string]int {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := c.by
	c.by = map[string]int{}
	c.n.Store(0)
	return out
}

// perfHouseholds is the household both services read.
type perfHouseholds struct{}

func (perfHouseholds) GetHousehold(_ context.Context, id string) (households.Household, error) {
	return households.Household{ID: id, TimeZone: "America/Denver", DefaultServings: 2}, nil
}

// countingCatalog counts the recipe catalog loads Autopilot makes.
type countingCatalog struct {
	*recipes.Service
	loads atomic.Int64
}

func (c *countingCatalog) Catalog(ctx context.Context, householdID string) ([]recipes.Recipe, error) {
	c.loads.Add(1)
	return c.Service.Catalog(ctx, householdID)
}

func (c *countingCatalog) ScanCatalog(ctx context.Context, householdID string, fn func(recipes.CatalogEntry) error) error {
	c.loads.Add(1)
	return c.Service.ScanCatalog(ctx, householdID, fn)
}

type prepPerf struct {
	ctx     context.Context
	svc     *Service
	counter *mongoCounter
	catalog *countingCatalog
	session PrepSession
}

var perfMeats = []string{"Ground Beef", "Pork Loin", "Chicken Thighs", "Salmon Fillet", "Ground Pork", "Chicken Breast"}

func newPrepPerf(t testing.TB) *prepPerf {
	t.Helper()
	uri := os.Getenv("MONGODB_TEST_URI")
	if uri == "" {
		t.Skip("MONGODB_TEST_URI not set; skipping MongoDB integration test")
	}
	ctx := context.Background()
	counter := &mongoCounter{by: map[string]int{}}
	client, err := mongo.Connect(options.Client().ApplyURI(uri).SetMonitor(counter.monitor()))
	if err != nil {
		t.Fatal(err)
	}
	db := client.Database(fmt.Sprintf("dinneros_test_prepperf_%d", time.Now().UnixNano()))
	t.Cleanup(func() {
		_ = db.Drop(context.Background())
		_ = client.Disconnect(context.Background())
	})
	for _, set := range slices.Concat(recipes.Indexes(), pantry.Indexes(), planning.Indexes(), Indexes(),
		ratings.Indexes(), events.Indexes(), recommendations.Indexes()) {
		if len(set.Indexes) == 0 {
			continue
		}
		if _, err := db.Collection(set.Collection).Indexes().CreateMany(ctx, set.Indexes); err != nil {
			t.Fatal(err)
		}
	}
	var _ mongodb.IndexSet // the sets above are mongodb.IndexSets

	recipeSvc := recipes.NewService(recipes.NewMongoStore(db))
	eventSvc := events.NewService(events.ServiceOptions{Store: events.NewMongoStore(db), Recipes: recipeSvc})
	ratingSvc := ratings.NewService(ratings.ServiceOptions{Store: ratings.NewMongoStore(db), Recipes: recipeSvc, Events: eventSvc})
	pantryStore := pantry.NewMongoStore(db)
	pantrySvc := pantry.NewService(pantryStore, recipeSvc).WithUsage(pantry.UsageOptions{Store: pantryStore, Recipes: recipeSvc})
	plans := planning.NewService(planning.NewMongoStore(db), recipeSvc).WithPantry(pantrySvc).WithEvents(eventSvc, nil)
	catalog := &countingCatalog{Service: recipeSvc}
	clock := testNow
	recSvc := recommendations.NewService(recommendations.ServiceOptions{
		Store: recommendations.NewMongoStore(db), Provider: baseline.New(baseline.Options{}),
		Households: perfHouseholds{}, Recipes: catalog, Ratings: ratingSvc, Events: eventSvc,
		Plans: plans, Pantry: pantrySvc, Now: func() time.Time { return clock },
	})

	// The library: as many recipes as the largest production household has
	// (2,274), of about ten ingredients each.
	file := recipes.ImportFile{Version: recipes.ImportVersion, Source: recipes.SourceHelloFresh, GeneratedAt: testNow}
	cuisines := []string{"Mexican", "Italian", "Thai", "Indian", "American", "Greek", "Japanese", "Korean"}
	sides := []string{"Garlic", "Yellow Onion", "Olive Oil", "Rice", "Green Beans", "Carrot", "Lemon", "Sour Cream",
		"Cilantro", "Cheddar Cheese", "Butter", "Potatoes", "Broccoli", "Bell Pepper", "Soy Sauce", "Honey"}
	for i := range perfCatalogSize {
		lines := []recipes.ImportIngredient{line(perfMeats[i%len(perfMeats)], 10, "oz")}
		for j := range 9 {
			lines = append(lines, line(sides[(i+j*3)%len(sides)], 1, "count"))
		}
		r := recipes.ImportRecipe{
			Source: recipes.SourceHelloFresh, SourceRecipeID: "starter-" + strconv.Itoa(i),
			SourceURL: "https://recipes.example.com/starter-" + strconv.Itoa(i),
			Name:      fmt.Sprintf("Dinner %d with %s", i, perfMeats[i%len(perfMeats)]),
			Servings:  []int{2, 4}, PrepMinutes: 10 + i%15, TotalMinutes: 20 + (i*7)%50,
			Cuisines: []string{cuisines[i%len(cuisines)]}, Tags: []string{"Tag " + strconv.Itoa(i%12)},
			Description: strings.Repeat("A weeknight dinner. ", 10),
			Ingredients: lines,
		}
		for k := range 6 {
			r.Steps = append(r.Steps, recipes.ImportStep{Index: k + 1, Text: strings.Repeat("Cook it well. ", 8)})
		}
		file.Recipes = append(file.Recipes, r)
	}
	if _, err := recipeSvc.Import(ctx, testHousehold, file); err != nil {
		t.Fatal(err)
	}
	page, err := recipeSvc.List(ctx, testHousehold, recipes.ListQuery{Limit: 100})
	if err != nil {
		t.Fatal(err)
	}
	actor := memberOf(testUser)
	for i, r := range page.Items[:60] {
		if _, err := ratingSvc.Rate(ctx, actor, r.ID, ratings.RateInput{Score: 1 + i%5}); err != nil {
			t.Fatal(err)
		}
	}
	for i, r := range page.Items[:80] {
		if err := eventSvc.Record(ctx, events.Event{
			HouseholdID: testHousehold, UserID: testUser, Type: events.TypeRecipeCooked, RecipeID: r.ID,
			OccurredAt: testNow.AddDate(0, 0, -1-i), Payload: events.RecipeCooked{Date: testNow.AddDate(0, 0, -1-i).Format(time.DateOnly)},
		}); err != nil {
			t.Fatal(err)
		}
	}
	for i, name := range sides {
		if _, _, err := pantrySvc.Add(ctx, actor, pantry.AddInput{Name: name, Quantity: strconv.Itoa(2 + i), Unit: "count"}); err != nil {
			t.Fatal(err)
		}
	}
	// The week: one dinner for each meat, Wednesday to Monday, Tuesday open.
	days := []planning.Day{"wed", "thu", "fri", "sat", "sun", "mon"}
	for i, meat := range perfMeats {
		var id string
		for _, r := range page.Items {
			if strings.HasSuffix(r.Name, "with "+meat) {
				id = r.ID
				break
			}
		}
		if _, _, err := plans.AddEntry(ctx, testHousehold, testUser, testWeek, planning.NewEntry{RecipeID: id, Day: string(days[i]), Servings: 2}); err != nil {
			t.Fatal(err)
		}
	}
	g, err := plans.GroceryList(ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	keys := map[string]string{}
	for _, c := range g.Categories {
		for _, it := range c.Items {
			keys[it.Name] = it.IngredientKey
		}
	}
	store := NewMongoStore(db)
	svc := NewService(ServiceOptions{
		Store: store, Providers: providers.NewRegistry(providers.NewWalmart(providers.WalmartOptions{})),
		Grocery: plans, Catalog: recipeSvc, Pantry: pantrySvc, Frozen: pantrySvc, Freezer: pantrySvc,
		Leftovers: recSvc, Plans: plans, Households: perfHouseholds{}, Events: &recorder{},
	})
	svc.now = func() time.Time { return clock }
	if _, err := svc.UpdateSettings(ctx, actor, "walmart", "5435"); err != nil {
		t.Fatal(err)
	}
	for i, meat := range perfMeats {
		if _, _, err := svc.PutPreference(ctx, actor, "walmart", keys[meat], PreferenceInput{
			ProductURL:  fmt.Sprintf("https://www.walmart.com/ip/Test-Meat/10000000%d", i),
			DisplayName: meat + " (store)", PackageSize: &PackageSize{Quantity: "64", Unit: "oz"},
		}); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := svc.CreateHandoff(ctx, actor, testWeek, "walmart", MatchInput{}); err != nil {
		t.Fatal(err)
	}
	session, err := svc.PrepSession(ctx, testHousehold, testWeek)
	if err != nil {
		t.Fatal(err)
	}
	if len(session.Cards) < 4 {
		t.Fatalf("the repro needs four or more packs; got %d", len(session.Cards))
	}
	if ms, err := strconv.Atoi(os.Getenv("PREP_PERF_RTT_MS")); err == nil {
		counter.delay = time.Duration(ms) * time.Millisecond
	}
	counter.reset()
	catalog.loads.Store(0)
	return &prepPerf{ctx: ctx, svc: svc, counter: counter, catalog: catalog, session: session}
}

// prepPerfMaxCommands bounds the MongoDB commands one answer makes. Before
// the fix a Done made 213; it makes 32 now, most of them Autopilot's one
// input build.
const prepPerfMaxCommands = 40

// TestIntegrationPrepDoneIsQuick times every Done (and one Skip) in a week of
// six bulk packs, with a production-sized catalog. A Done took half a minute
// when every pack built Autopilot's input on its own, twice over. Each answer
// must read the catalog once, make a bounded number of MongoDB commands, and
// typically finish under prepPerfBudget (the median, so one answer slowed by
// a busy machine doesn't fail the build). The setup reads the session first,
// as the app does when the sheet opens, so Autopilot's catalog cache is warm
// the way it is for a member putting groceries away (catalog_cache.go in
// recommendations). The budget holds under -race, which CI runs.
func TestIntegrationPrepDoneIsQuick(t *testing.T) {
	p := newPrepPerf(t)
	actor := memberOf(testUser)
	var times []time.Duration
	for i, card := range p.session.Cards {
		start := time.Now()
		var err error
		if i == len(p.session.Cards)-1 {
			_, _, err = p.svc.SkipPrepCard(p.ctx, actor, testWeek, card.ID)
		} else {
			_, _, err = p.svc.CompletePrepCard(p.ctx, actor, testWeek, card.ID, PrepInput{})
		}
		elapsed := time.Since(start)
		if err != nil {
			t.Fatalf("answering %s: %v", card.Pack.Name, err)
		}
		trips, loads := p.counter.n.Load(), p.catalog.loads.Load()
		by := p.counter.reset()
		p.catalog.loads.Store(0)
		t.Logf("%s: %v, %d MongoDB commands, %d catalog loads %v", card.Pack.Name, elapsed, trips, loads, by)
		times = append(times, elapsed)
		if loads != 1 {
			t.Errorf("answering %s read the catalog %d times, want once", card.Pack.Name, loads)
		}
		if trips > prepPerfMaxCommands {
			t.Errorf("answering %s made %d MongoDB commands, want at most %d", card.Pack.Name, trips, prepPerfMaxCommands)
		}
	}
	slices.Sort(times)
	if median := times[len(times)/2]; p.counter.delay == 0 && median > prepPerfBudget {
		t.Errorf("an answer typically took %v (all: %v), want under %v", median, times, prepPerfBudget)
	}
}
