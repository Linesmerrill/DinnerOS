package migrations

import (
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
)

func TestChipotleChiliPowderIsLastAndScoped(t *testing.T) {
	if m := ChipotleChiliPowder("", time.Now); m.NotReady == "" || m.Run != nil {
		t.Fatalf("no starter household: %+v", m)
	}
	all := All(merrillHousehold, time.Now)
	if all[len(all)-1].ID != ChipotleChiliPowderID || ChipotleChiliPowderID != "chipotle-chili-powder" {
		t.Errorf("last migration = %s", all[len(all)-1].ID)
	}
}

func TestChipotleFixRenamesOnlyTheOldName(t *testing.T) {
	doc := bson.M{"ingredients": bson.A{
		bson.M{"name": "Tomato Paste"},
		bson.M{"name": "chipotle  powder", "amounts": bson.A{bson.M{"rawText": "1 tsp Chipotle Powder"}, bson.M{"quantity": "1"}}},
		bson.M{"name": "Chipotle Chili Powder"},
	}}
	d, ok := chipotleFix(doc)
	if !ok || d.Lines != 1 || len(d.updates) != 1 {
		t.Fatalf("fix = %+v, %v; want one line", d, ok)
	}
	u := d.updates[0]
	if u.filter[0].Key != "ingredients.1.name" || u.filter[0].Value != "chipotle  powder" {
		t.Errorf("filter = %+v, want a guard on the text read", u.filter)
	}
	if u.set[0].Value != "Chipotle Chili Powder" || u.set[1].Key != "ingredients.1.amounts.0.rawText" ||
		u.set[1].Value != "1 tsp Chipotle Chili Powder" {
		t.Errorf("set = %+v", u.set)
	}
	// Already renamed: a rerun plans nothing.
	if _, ok := chipotleFix(bson.M{"ingredients": bson.A{bson.M{"name": "Chipotle Chili Powder"}}}); ok {
		t.Error("a renamed line was planned again")
	}
}
