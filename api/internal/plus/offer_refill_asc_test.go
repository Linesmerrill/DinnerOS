package plus

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"io"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/appstoreconnect"
)

// The App Store Connect maker finds the offer once, maps Apple's batches,
// and makes a batch with the day's date.
func TestAppStoreOfferCodes(t *testing.T) {
	var lookups atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/apps/1234567890/subscriptionGroups":
			lookups.Add(1)
			_, _ = io.WriteString(w, `{"data":[{"id":"g1","type":"subscriptionGroups"}],"links":{}}`)
		case "/v1/subscriptionGroups/g1/subscriptions":
			_, _ = io.WriteString(w, `{"data":[{"id":"s1","type":"subscriptions","attributes":{"productId":"com.linesmerrill.dinneros.plus.monthly"}}],"links":{}}`)
		case "/v1/subscriptions/s1/offerCodes":
			_, _ = io.WriteString(w, `{"data":[{"id":"o1","type":"subscriptionOfferCodes","attributes":{"name":"Invite free month"}}],"links":{}}`)
		case "/v1/subscriptionOfferCodes/o1/oneTimeUseCodes":
			_, _ = io.WriteString(w, `{"data":[{"id":"b1","type":"subscriptionOfferCodeOneTimeUseCodes","attributes":{"numberOfCodes":2000,"createdDate":"2026-12-05T12:00:00.000+0000","expirationDate":"2027-06-04","active":true,"environment":"PRODUCTION"}},`+
				`{"id":"b2","type":"subscriptionOfferCodeOneTimeUseCodes","attributes":{"numberOfCodes":500,"expirationDate":"2027-01-01","active":true,"environment":"SANDBOX"}}],"links":{}}`)
		case "/v1/subscriptionOfferCodeOneTimeUseCodes":
			w.WriteHeader(http.StatusCreated)
			_, _ = io.WriteString(w, `{"data":{"id":"b3","type":"subscriptionOfferCodeOneTimeUseCodes","attributes":{"numberOfCodes":2000,"createdDate":"2026-12-05T12:00:00Z","expirationDate":"2027-06-04","active":true,"environment":"PRODUCTION"}}}`)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	m := &AppStoreOfferCodes{
		Client: appstoreconnect.New(appstoreconnect.Options{KeyID: "ABCDE12345", IssuerID: "i", PrivateKey: key, BaseURL: srv.URL}),
		AppID:  "1234567890", ProductID: "com.linesmerrill.dinneros.plus.monthly", OfferName: DefaultOfferName,
	}
	got, err := m.Batches(t.Context())
	if err != nil || len(got) != 2 {
		t.Fatalf("batches = %+v, %v", got, err)
	}
	want := AppleBatch{ID: "b1", Codes: 2000, CreatedAt: time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC),
		ExpiresAt: time.Date(2027, 6, 4, 0, 0, 0, 0, time.UTC), Active: true, Production: true}
	if got[0] != want || got[1].Production {
		t.Errorf("batches = %+v", got)
	}
	b, err := m.CreateBatch(t.Context(), 2000, time.Date(2027, 6, 4, 0, 0, 0, 0, time.UTC))
	if err != nil || b.ID != "b3" || !b.Production {
		t.Errorf("created = %+v, %v", b, err)
	}
	if lookups.Load() != 1 {
		t.Errorf("offer looked up %d times, want once", lookups.Load())
	}
}
