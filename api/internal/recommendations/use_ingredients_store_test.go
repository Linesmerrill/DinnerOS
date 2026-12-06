package recommendations

import (
	"context"
	"slices"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
)

func TestIntegrationUseIngredientsStore(t *testing.T) {
	store, _ := newTestMongoStore(t)
	ctx := context.Background()
	hh := bson.NewObjectID().Hex()

	if got, err := store.GetUseIngredients(ctx, hh, testWeek); err != nil || got != nil {
		t.Fatalf("GetUseIngredients(missing) = %v, %v", got, err)
	}
	if err := store.SaveUseIngredients(ctx, hh, testWeek, []string{pChives, pAsparagus}, userAda, testNow); err != nil {
		t.Fatal(err)
	}
	if err := store.SaveUseIngredients(ctx, hh, "2026-W39", []string{pAsparagus}, userAda, testNow); err != nil {
		t.Fatal(err)
	}
	// Saving again replaces the week's list.
	if err := store.SaveUseIngredients(ctx, hh, testWeek, []string{pAsparagus, pChives}, userAda, testNow); err != nil {
		t.Fatal(err)
	}
	if got, err := store.GetUseIngredients(ctx, hh, testWeek); err != nil || !slices.Equal(got, []string{pAsparagus, pChives}) {
		t.Fatalf("GetUseIngredients() = %v, %v", got, err)
	}
	// The week context is a different document.
	if _, err := store.DeleteWeekContext(ctx, hh, testWeek); err == nil {
		t.Error("a week context exists that nobody saved")
	}
	if got, _ := store.GetUseIngredients(ctx, hh, testWeek); len(got) != 2 {
		t.Errorf("list = %v after deleting the context, want it kept", got)
	}
	// An empty save clears it.
	if err := store.SaveUseIngredients(ctx, hh, testWeek, nil, userAda, testNow); err != nil {
		t.Fatal(err)
	}
	if got, _ := store.GetUseIngredients(ctx, hh, testWeek); got != nil {
		t.Errorf("list = %v after an empty save, want none", got)
	}
	if err := store.DeleteUseIngredients(ctx, hh, testWeek); err != nil {
		t.Errorf("DeleteUseIngredients(missing) error = %v", err)
	}
	// The household purge removes the rest.
	if err := store.PurgeHousehold(ctx, hh); err != nil {
		t.Fatal(err)
	}
	if got, _ := store.GetUseIngredients(ctx, hh, "2026-W39"); got != nil {
		t.Errorf("list = %v after the purge, want none", got)
	}
}
