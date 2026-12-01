package recipes

import (
	"testing"
)

// A shared recipe's new photo reaches Shared Recipes, where it waits for the
// explicit-image check (build 124). A photo picked from Google Images is
// uploaded like any other, so it is shared the same way (Merrill's decision
// 1). An unshared recipe's photo stays home, and other edits don't publish.
func TestEditingASharedRecipesPhotoPublishesIt(t *testing.T) {
	ctx := t.Context()
	service, _, publisher := newSharingService(t)
	shared := importOne(t, service, hhAda, SourceManual, "m-1", "Lemon Pilaf")
	private := importOne(t, service, hhAda, SourceManual, "m-2", "Secret Soup")
	if _, err := service.Share(ctx, hhAda, shared.ID, true); err != nil {
		t.Fatal(err)
	}
	publisher.published = nil

	webPicked := "https://api.example.com" + PhotoPathPrefix + "0123456789abcdef0123456789abcdef"
	if _, err := service.Edit(ctx, hhAda, shared.ID, EditInput{ImageURL: &webPicked}); err != nil {
		t.Fatal(err)
	}
	if len(publisher.published) != 1 || publisher.published[0].ImageURL != webPicked || publisher.published[0].Name != "Lemon Pilaf" {
		t.Fatalf("published = %+v", publisher.published)
	}
	// The same photo again, a name change, and a private recipe's photo
	// publish nothing.
	if _, err := service.Edit(ctx, hhAda, shared.ID, EditInput{ImageURL: &webPicked}); err != nil {
		t.Fatal(err)
	}
	name := "Lemon Herb Pilaf"
	if _, err := service.Edit(ctx, hhAda, shared.ID, EditInput{Name: &name}); err != nil {
		t.Fatal(err)
	}
	if _, err := service.Edit(ctx, hhAda, private.ID, EditInput{ImageURL: &webPicked}); err != nil {
		t.Fatal(err)
	}
	if len(publisher.published) != 1 {
		t.Errorf("published %d times, want once: %+v", len(publisher.published), publisher.names())
	}
	// Removing the photo goes too, so the shared copy loses it.
	none := ""
	if _, err := service.Edit(ctx, hhAda, shared.ID, EditInput{ImageURL: &none}); err != nil {
		t.Fatal(err)
	}
	if len(publisher.published) != 2 || publisher.published[1].ImageURL != "" {
		t.Errorf("after removing the photo published = %+v", publisher.published)
	}
}
