package migrations

import (
	"bytes"
	"log/slog"
	"strconv"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb/mongotest"
)

func turmericLine(two, four string, value bool) bson.D {
	amount := func(servings int32, q string) bson.D {
		d := bson.D{{Key: "servings", Value: servings}, {Key: "quantity", Value: q}, {Key: "unit", Value: "tsp"},
			{Key: "rawText", Value: q + " teaspoon Turmeric"}}
		if value {
			d = append(d, bson.E{Key: "quantityValue", Value: 1.0})
		}
		return d
	}
	return bson.D{{Key: "name", Value: "Turmeric"}, {Key: "amounts", Value: bson.A{amount(2, two), amount(4, four)}}}
}

func TestIntegrationStreetCartTurmeric(t *testing.T) {
	client := mongotest.Client(t)
	ctx := t.Context()
	db := client.Database()
	rice := bson.D{{Key: "name", Value: "Jasmine Rice"}, {Key: "amounts", Value: bson.A{
		bson.D{{Key: "servings", Value: int32(2)}, {Key: "quantity", Value: "1/2"}, {Key: "unit", Value: "cup"}},
	}}}
	ids := map[string]bson.ObjectID{}
	doc := func(key, url string, turmeric bson.D) any {
		ids[key] = bson.NewObjectID()
		return bson.D{{Key: "_id", Value: ids[key]}, {Key: "name", Value: "Street Cart-Style Chicken Bowls"},
			{Key: "sourceUrl", Value: url}, {Key: "ingredients", Value: bson.A{rice, turmeric}}}
	}
	if _, err := db.Collection("recipes").InsertMany(ctx, []any{
		doc("copy", streetCartURL, turmericLine("1", "1", true)),
		// Someone set their own turmeric: left alone.
		doc("edited", streetCartURL, turmericLine("1/2", "1", true)),
		// Another card with a 1 tsp turmeric: not this one.
		doc("other", "https://www.hellofresh.com/recipes/street-cart-style-turkey-bowls-1", turmericLine("1", "1", true)),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Collection(catalog.RecipesCollection).InsertOne(ctx, doc("entry", streetCartURL, turmericLine("1", "1", false))); err != nil {
		t.Fatal(err)
	}
	var logs bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logs, nil))
	if err := Run(ctx, db, []Migration{StreetCartTurmeric()}, log, time.Now); err != nil {
		t.Fatal(err)
	}
	if want := "on 1 recipes and 1 Shared Recipes entries"; !strings.Contains(logs.String(), want) {
		t.Errorf("logs = %q, want %q", logs.String(), want)
	}
	turmeric := func(coll, key string) []string {
		var d struct {
			Ingredients []struct {
				Name    string `bson:"name"`
				Amounts []struct {
					Quantity      string   `bson:"quantity"`
					QuantityValue *float64 `bson:"quantityValue"`
					RawText       string   `bson:"rawText"`
				} `bson:"amounts"`
			} `bson:"ingredients"`
		}
		if err := db.Collection(coll).FindOne(ctx, bson.D{{Key: "_id", Value: ids[key]}}).Decode(&d); err != nil {
			t.Fatal(err)
		}
		var out []string
		for _, ing := range d.Ingredients {
			if ing.Name != "Turmeric" {
				continue
			}
			for _, a := range ing.Amounts {
				v := "none"
				if a.QuantityValue != nil {
					v = strconv.FormatFloat(*a.QuantityValue, 'f', -1, 64)
				}
				out = append(out, a.Quantity+"|"+v+"|"+a.RawText)
			}
		}
		return out
	}
	for _, c := range []struct {
		coll, key string
		want      string
	}{
		{"recipes", "copy", "1/4|0.25|¼ teaspoon Turmeric 1/2|0.5|½ teaspoon Turmeric"},
		{"recipes", "edited", "1/2|1|1/2 teaspoon Turmeric 1|1|1 teaspoon Turmeric"},
		{"recipes", "other", "1|1|1 teaspoon Turmeric 1|1|1 teaspoon Turmeric"},
		{catalog.RecipesCollection, "entry", "1/4|none|¼ teaspoon Turmeric 1/2|none|½ teaspoon Turmeric"},
	} {
		if got := strings.Join(turmeric(c.coll, c.key), " "); got != c.want {
			t.Errorf("%s %s turmeric = %q, want %q", c.coll, c.key, got, c.want)
		}
	}
	var row bson.M
	if err := db.Collection(Collection).FindOne(ctx, bson.D{{Key: "_id", Value: StreetCartTurmericID}}).Decode(&row); err != nil {
		t.Fatal(err)
	}
	if changed, _ := row["changed"].(bson.A); row["status"] != "done" || len(changed) != 2 {
		t.Errorf("row = %v", row)
	}
	// The rice is untouched.
	var d struct {
		Ingredients []struct {
			Name    string `bson:"name"`
			Amounts []struct {
				Quantity string `bson:"quantity"`
			} `bson:"amounts"`
		} `bson:"ingredients"`
	}
	if err := db.Collection("recipes").FindOne(ctx, bson.D{{Key: "_id", Value: ids["copy"]}}).Decode(&d); err != nil {
		t.Fatal(err)
	}
	if d.Ingredients[0].Name != "Jasmine Rice" || d.Ingredients[0].Amounts[0].Quantity != "1/2" {
		t.Errorf("rice = %+v", d.Ingredients[0])
	}
}
