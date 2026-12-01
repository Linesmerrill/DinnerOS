package recommendations

import (
	"context"
	"maps"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/autopilot/baseline"
	"github.com/Linesmerrill/DinnerOS/api/internal/events"
	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/planning"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
	"github.com/Linesmerrill/DinnerOS/api/internal/ratings"
	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// The second meals a Done shows come from a catalog kept between requests
// (catalog_cache.go). They must be exactly what a fresh read gives: on the
// first read, on the next, and after a recipe changes in the database
// without the API knowing — a command-line tool or a migration.
func TestIntegrationLeftoverCatalogCacheMatchesAFreshRead(t *testing.T) {
	client := mongotest.Client(t)
	ctx := context.Background()
	if err := client.EnsureIndexes(ctx, slices.Concat(recipes.Indexes(), ratings.Indexes(), events.Indexes(), planning.Indexes(), Indexes())...); err != nil {
		t.Fatal(err)
	}
	db := client.Database()
	hh := bson.NewObjectID().Hex()
	recipeService := recipes.NewService(recipes.NewMongoStore(db))
	eventService := events.NewService(events.ServiceOptions{Store: events.NewMongoStore(db), Recipes: recipeService})
	ratingService := ratings.NewService(ratings.ServiceOptions{Store: ratings.NewMongoStore(db), Recipes: recipeService, Events: eventService})
	planService := planning.NewService(planning.NewMongoStore(db), recipeService).WithEvents(eventService, nil)
	clock := beforeTestWeeks
	newService := func() *Service {
		return NewService(ServiceOptions{
			Store: NewMongoStore(db), Provider: baseline.New(baseline.Options{}),
			Households: fakeHouseholds{hh: {ID: hh, DefaultServings: 2, TimeZone: "America/Denver"}},
			Recipes:    recipeService, Ratings: ratingService, Events: eventService, Plans: planService,
			Now: func() time.Time { return clock },
		})
	}
	cached, fresh := newService(), newService()
	fresh.leftoverCatalog = nil // reads and derives the whole catalog every time

	if _, err := recipeService.Import(ctx, hh, syntheticCatalog(300)); err != nil {
		t.Fatal(err)
	}
	page, err := recipeService.List(ctx, hh, recipes.ListQuery{Limit: 20})
	if err != nil {
		t.Fatal(err)
	}
	member := households.Membership{HouseholdID: hh, UserID: userAda, Role: households.RoleMember}
	for i, r := range page.Items[:10] {
		if _, err := ratingService.Rate(ctx, member, r.ID, ratings.RateInput{Score: 1 + i%5}); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := planService.AddEntries(ctx, hh, userAda, testWeek, []planning.NewEntry{
		{RecipeID: page.Items[0].ID, Day: "tue", Servings: 2}, {RecipeID: page.Items[1].ID, Day: "thu", Servings: 2},
	}); err != nil {
		t.Fatal(err)
	}
	queries := []LeftoverQuery{
		{IngredientName: "Ground Beef"}, {IngredientName: "Pork Tenderloin"}, {IngredientName: "Salmon Fillet"},
		{IngredientName: "Tofu"}, {IngredientName: "Garlic"},
	}
	same := func(when string) []LeftoverResult {
		t.Helper()
		want, err := fresh.LeftoverPicksFor(ctx, hh, testWeek, queries, 0)
		if err != nil {
			t.Fatal(err)
		}
		got, err := cached.LeftoverPicksFor(ctx, hh, testWeek, queries, 0)
		if err != nil {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("%s: cached picks differ from a fresh read\ngot  %+v\nwant %+v", when, got, want)
		}
		return got
	}
	entries := func() map[string]*cachedRecipe {
		cached.leftoverCatalog.mu.Lock()
		defer cached.leftoverCatalog.mu.Unlock()
		return maps.Clone(cached.leftoverCatalog.households[hh])
	}
	changed := func(before, after map[string]*cachedRecipe) int {
		n := len(before) - len(after)
		for id, e := range after {
			if before[id] != e {
				n++
			}
		}
		return n
	}
	first := same("first read")
	if len(first[0].Picks) == 0 {
		t.Fatal("no second meals for ground beef; the comparison proves nothing")
	}
	warm := entries()
	if len(warm) != 300 {
		t.Fatalf("cached %d recipes, want the catalog's 300", len(warm))
	}
	same("second read")
	if n := changed(warm, entries()); n != 0 {
		t.Errorf("the second read re-derived %d unchanged recipes, want none", n)
	}

	// A tool renames the top beef pick and calls it Mexican, straight in the
	// database. The next read must show it.
	top, err := bson.ObjectIDFromHex(first[0].Picks[0].RecipeID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Collection(recipes.RecipesCollection).UpdateOne(ctx, bson.D{{Key: "_id", Value: top}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "name", Value: "Renamed Beef Dinner"}, {Key: "cuisines", Value: bson.A{"Mexican"}}}}}); err != nil {
		t.Fatal(err)
	}
	after := same("after a direct edit")
	if n := changed(warm, entries()); n != 1 {
		t.Errorf("a direct edit to one recipe re-derived %d, want just it", n)
	}
	var renamed bool
	for _, p := range after[0].Picks {
		renamed = renamed || strings.Contains(p.RecipeName, "Renamed")
	}
	if !renamed && slices.ContainsFunc(after[0].Picks, func(p LeftoverPick) bool { return p.RecipeID == first[0].Picks[0].RecipeID }) {
		t.Errorf("the edited recipe kept its old name: %+v", after[0].Picks)
	}

	// A deleted recipe leaves the cache with the catalog.
	if _, err := db.Collection(recipes.RecipesCollection).UpdateOne(ctx, bson.D{{Key: "_id", Value: top}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "deletedAt", Value: time.Now()}}}}); err != nil {
		t.Fatal(err)
	}
	gone := same("after a delete")
	for _, p := range gone[0].Picks {
		if p.RecipeID == first[0].Picks[0].RecipeID {
			t.Errorf("a deleted recipe is still suggested: %+v", gone[0].Picks)
		}
	}
}
