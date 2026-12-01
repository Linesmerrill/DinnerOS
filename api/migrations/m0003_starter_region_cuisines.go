package migrations

import (
	"context"
	"fmt"
	"log/slog"
	"slices"
	"sort"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/cuisine"
)

// StarterRegionCuisinesID is the starters' region cuisine fix in
// schema_migrations.
const StarterRegionCuisinesID = "starter-region-cuisines"

// starterRegionCuisines are the starters the meal kit filed under a region
// only ("East Asian", "Latin American"), whose titles name no cuisine to
// guess from, so their cards showed none: regions are never shown (decision
// 732). Each gets the cuisine its sauce and ingredients read as (Hark's build
// 123 review, round 11).
var starterRegionCuisines = map[string]string{
	// Ponzu and ginger sauce with sesame ("East Asian").
	"Ginger Chicken & Rice Bowls": "Japanese",
	// Orange soy sauce with ginger and cashews ("Asian", "Fusion").
	"Orange and Cashew Chicken Stir-Fry": "Chinese",
	// Bami is the Indonesian bakmi Suriname took from Java: noodles with soy,
	// ginger and turmeric ("Latin American").
	"Surinamese-Style Chicken Bami Stir-Fry": "Indonesian",
	// Italian chicken sausage, pearl couscous, lemon and dill ("Southern
	// European").
	"Lemon-Dill Chicken Sausage Couscous": "Mediterranean",
}

// StarterRegionCuisines gives each starterRegionCuisines recipe its cuisine,
// on every copy and Shared Recipes entry whose cuisines still show none. A
// cuisine someone chose or edited is left alone. Each changed id is noted on
// the migration's row, and so is every Shared Recipes entry whose cuisines are
// still only regions, with no guess from its title, so the next ones can be
// added.
func StarterRegionCuisines() Migration {
	return Migration{ID: StarterRegionCuisinesID, Run: func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		names := make([]string, 0, len(starterRegionCuisines))
		for n := range starterRegionCuisines {
			names = append(names, n)
		}
		// Copies of both collections first (Merrill's rule for data changes), checked by count.
		var backups []string
		for _, name := range []string{"recipes", catalog.RecipesCollection} {
			b, err := backUpAs(ctx, db, rec, name, time.Now(), "regioncuisines")
			if err != nil {
				return "", fmt.Errorf("backing up %s: %w", name, err)
			}
			backups = append(backups, fmt.Sprintf("%s (%d docs)", b.name, b.count))
		}
		log.Info(fmt.Sprintf("migration %s: backed up %s", StarterRegionCuisinesID, strings.Join(backups, " and ")))
		counts := map[string]int{}
		var changed []string
		for _, name := range []string{"recipes", catalog.RecipesCollection} {
			coll := db.Collection(name)
			cur, err := coll.Find(ctx, bson.D{
				{Key: "name", Value: bson.D{{Key: "$in", Value: names}}},
				{Key: "cuisinesChosen", Value: bson.D{{Key: "$ne", Value: true}}},
			})
			if err != nil {
				return "", fmt.Errorf("%s: %w", name, err)
			}
			var docs []regionDoc
			if err := cur.All(ctx, &docs); err != nil {
				return "", fmt.Errorf("%s: %w", name, err)
			}
			for _, d := range docs {
				if !onlyRegions(d.Cuisines) {
					continue
				}
				// The read cuisines again, so one changed since stays.
				res, err := coll.UpdateOne(ctx,
					bson.D{{Key: "_id", Value: d.ID}, {Key: "cuisines", Value: d.Cuisines}},
					bson.D{{Key: "$set", Value: bson.D{{Key: "cuisines", Value: bson.A{starterRegionCuisines[d.Name]}}}}})
				if err != nil {
					return "", fmt.Errorf("%s %s: %w", name, d.ID.Hex(), err)
				}
				if res.ModifiedCount == 1 {
					counts[name]++
					changed = append(changed, name+":"+d.ID.Hex())
				}
			}
		}
		hidden, err := stillHidden(ctx, db)
		if err != nil {
			return "", err
		}
		if err := rec.Set(ctx, "changed", changed); err != nil {
			return "", err
		}
		if err := rec.Set(ctx, "stillHidden", hidden); err != nil {
			return "", err
		}
		return fmt.Sprintf("backups %s; gave %d recipes and %d Shared Recipes entries a cuisine in place of a region; %d Shared Recipes entries still show none",
			strings.Join(backups, " and "), counts["recipes"], counts[catalog.RecipesCollection], len(hidden)), nil
	}}
}

type regionDoc struct {
	ID       bson.ObjectID `bson:"_id"`
	Name     string        `bson:"name"`
	Cuisines []string      `bson:"cuisines"`
	Tags     []string      `bson:"tags"`
}

// onlyRegions is true for cuisines that are there but none of them shown.
func onlyRegions(values []string) bool {
	return len(values) > 0 && len(cuisine.Shown(values)) == 0
}

// stillHidden names the Shared Recipes entries whose cuisines are only
// regions and whose titles and tags give no guess either.
func stillHidden(ctx context.Context, db *mongo.Database) ([]string, error) {
	cur, err := db.Collection(catalog.RecipesCollection).Find(ctx, bson.D{{Key: "cuisines.0", Value: bson.D{{Key: "$exists", Value: true}}}})
	if err != nil {
		return nil, fmt.Errorf("%s: %w", catalog.RecipesCollection, err)
	}
	var docs []regionDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, fmt.Errorf("%s: %w", catalog.RecipesCollection, err)
	}
	out := []string{}
	for _, d := range docs {
		if onlyRegions(d.Cuisines) && len(cuisine.Fill(d.Cuisines, false, d.Name, d.Tags)) == 0 && !slices.Contains(out, d.Name) {
			out = append(out, d.Name)
		}
	}
	sort.Strings(out)
	return out, nil
}
