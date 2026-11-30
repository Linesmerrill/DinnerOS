package migrations

import (
	"context"
	"fmt"
	"log/slog"
	"strings"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
)

// StreetCartTurmericID is the Street Cart chicken bowls' turmeric fix in
// schema_migrations.
const StreetCartTurmericID = "street-cart-turmeric"

// streetCartURL is the meal kit card the bowls were imported from.
const streetCartURL = "https://www.hellofresh.com/recipes/street-cart-style-chicken-bowls-63ecaed802dfc404e006c190"

// streetCartTurmeric is what the card's steps use: "Stir in ¼ tsp turmeric
// (½ tsp for 4 servings)". The card's list said the whole 1 tsp packet at
// both sizes, so the recipe page said 1 tsp and cooking said ¾ tsp was left
// over (Hark's build 123 review, round 9, item 4).
var streetCartTurmeric = map[int32]struct {
	quantity string
	value    float64
	raw      string
}{
	2: {"1/4", 0.25, "¼ teaspoon Turmeric"},
	4: {"1/2", 0.5, "½ teaspoon Turmeric"},
}

// StreetCartTurmeric sets the Street Cart-Style Chicken Bowls' turmeric to
// what its steps use, ¼ tsp for 2 and ½ tsp for 4, on every recipe and Shared
// Recipes entry from that card whose turmeric still says the card's 1 tsp at
// every size. A turmeric someone changed is left alone. Each changed id is
// noted on the migration's row.
func StreetCartTurmeric() Migration {
	return Migration{ID: StreetCartTurmericID, Run: func(ctx context.Context, db *mongo.Database, rec *Record, log *slog.Logger) (string, error) {
		counts := map[string]int{}
		var changed []string
		for _, name := range []string{"recipes", catalog.RecipesCollection} {
			coll := db.Collection(name)
			cur, err := coll.Find(ctx, bson.D{{Key: "sourceUrl", Value: streetCartURL}})
			if err != nil {
				return "", fmt.Errorf("%s: %w", name, err)
			}
			var docs []bson.M
			if err := cur.All(ctx, &docs); err != nil {
				return "", fmt.Errorf("%s: %w", name, err)
			}
			for _, doc := range docs {
				set := turmericFix(doc)
				if set == nil {
					continue
				}
				if _, err := coll.UpdateByID(ctx, doc["_id"], bson.D{{Key: "$set", Value: set}}); err != nil {
					return "", fmt.Errorf("%s %v: %w", name, doc["_id"], err)
				}
				counts[name]++
				changed = append(changed, fmt.Sprintf("%s:%v", name, idHex(doc["_id"])))
			}
		}
		if err := rec.Set(ctx, "changed", changed); err != nil {
			return "", err
		}
		return fmt.Sprintf("set the turmeric to ¼ tsp (½ tsp for 4) on %d recipes and %d Shared Recipes entries",
			counts["recipes"], counts[catalog.RecipesCollection]), nil
	}}
}

// turmericFix is the $set that gives doc's turmeric the steps' amounts, or
// nil when there's nothing to change: no turmeric, already fixed, or changed
// by someone.
func turmericFix(doc bson.M) bson.D {
	ings, _ := doc["ingredients"].(bson.A)
	for i, raw := range ings {
		ing, ok := asM(raw)
		if !ok || !strings.EqualFold(fmt.Sprint(ing["name"]), "Turmeric") {
			continue
		}
		amounts, _ := ing["amounts"].(bson.A)
		if len(amounts) == 0 {
			return nil
		}
		fixed := make(bson.A, 0, len(amounts))
		for _, a := range amounts {
			amount, ok := asM(a)
			if !ok || amount["quantity"] != "1" || amount["unit"] != "tsp" {
				return nil
			}
			servings, _ := amount["servings"].(int32)
			if s, ok := amount["servings"].(int64); ok {
				servings = int32(s)
			}
			want, ok := streetCartTurmeric[servings]
			if !ok {
				return nil
			}
			next := bson.M{}
			for k, v := range amount {
				next[k] = v
			}
			next["quantity"] = want.quantity
			if _, has := amount["quantityValue"]; has {
				next["quantityValue"] = want.value
			}
			if _, has := amount["rawText"]; has {
				next["rawText"] = want.raw
			}
			fixed = append(fixed, next)
		}
		return bson.D{{Key: fmt.Sprintf("ingredients.%d.amounts", i), Value: fixed}}
	}
	return nil
}

// asM reads a nested document, which the driver decodes as bson.D.
func asM(v any) (bson.M, bool) {
	switch d := v.(type) {
	case bson.M:
		return d, true
	case bson.D:
		m := make(bson.M, len(d))
		for _, e := range d {
			m[e.Key] = e.Value
		}
		return m, true
	}
	return nil, false
}

func idHex(id any) string {
	if oid, ok := id.(bson.ObjectID); ok {
		return oid.Hex()
	}
	return fmt.Sprint(id)
}
