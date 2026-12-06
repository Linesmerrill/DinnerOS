package appstoreconnect

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// fakeASC is App Store Connect: one app, one group, the monthly
// subscription with two offers, and a batch list that pages.
func fakeASC(t *testing.T, key *ecdsa.PrivateKey) (*httptest.Server, *[]map[string]any) {
	t.Helper()
	var created []map[string]any
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		tok, err := jwt.Parse(auth, func(tk *jwt.Token) (any, error) { return &key.PublicKey, nil },
			jwt.WithValidMethods([]string{"ES256"}), jwt.WithAudience("appstoreconnect-v1"), jwt.WithIssuer("69a6de70-0000-47e3-e053-5b8c7c11a4d1"))
		if err != nil || tok.Header["kid"] != "ABCDE12345" {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = io.WriteString(w, `{"errors":[{"code":"NOT_AUTHORIZED","title":"Authentication credentials are missing or invalid."}]}`)
			return
		}
		claims := tok.Claims.(jwt.MapClaims)
		exp, _ := claims.GetExpirationTime()
		iat, _ := claims.GetIssuedAt()
		if exp == nil || iat == nil || exp.Sub(iat.Time) > 20*time.Minute {
			t.Errorf("token lifetime: iat %v exp %v", iat, exp)
		}
		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/apps/1234567890/subscriptionGroups":
			_, _ = io.WriteString(w, `{"data":[{"type":"subscriptionGroups","id":"g1","attributes":{"referenceName":"Plus"}}],"links":{}}`)
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptionGroups/g1/subscriptions":
			if r.URL.Query().Get("filter[productId]") != "com.linesmerrill.dinneros.plus.monthly" {
				t.Errorf("filter = %q", r.URL.RawQuery)
			}
			_, _ = io.WriteString(w, `{"data":[{"type":"subscriptions","id":"s1","attributes":{"productId":"com.linesmerrill.dinneros.plus.monthly"}}],"links":{}}`)
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/s1/offerCodes":
			_, _ = io.WriteString(w, `{"data":[{"type":"subscriptionOfferCodes","id":"o0","attributes":{"name":"Something else"}},{"type":"subscriptionOfferCodes","id":"o1","attributes":{"name":"Invite free month"}}],"links":{}}`)
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptionOfferCodes/o1/oneTimeUseCodes":
			if r.URL.Query().Get("cursor") == "" {
				_, _ = io.WriteString(w, `{"data":[{"type":"subscriptionOfferCodeOneTimeUseCodes","id":"b1","attributes":{"numberOfCodes":2000,"createdDate":"2026-12-05T12:00:00.000+0000","expirationDate":"2027-06-04","active":true,"environment":"PRODUCTION"}}],"links":{"next":"`+srv.URL+`/v1/subscriptionOfferCodes/o1/oneTimeUseCodes?cursor=2"}}`)
				return
			}
			_, _ = io.WriteString(w, `{"data":[{"type":"subscriptionOfferCodeOneTimeUseCodes","id":"b2","attributes":{"numberOfCodes":500,"expirationDate":"2027-01-01","active":false,"environment":"SANDBOX"}}],"links":{}}`)
		case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptionOfferCodeOneTimeUseCodes":
			var body map[string]any
			_ = json.NewDecoder(r.Body).Decode(&body)
			created = append(created, body)
			attrs := body["data"].(map[string]any)["attributes"].(map[string]any)
			if attrs["expirationDate"] == "2099-01-01" {
				w.WriteHeader(http.StatusConflict)
				_, _ = io.WriteString(w, `{"errors":[{"code":"ENTITY_ERROR.ATTRIBUTE.INVALID","title":"An attribute value is invalid.","detail":"expirationDate is too far out"}]}`)
				return
			}
			w.WriteHeader(http.StatusCreated)
			_, _ = io.WriteString(w, `{"data":{"type":"subscriptionOfferCodeOneTimeUseCodes","id":"b3","attributes":{"numberOfCodes":2000,"createdDate":"2026-12-05T12:00:00Z","expirationDate":"2027-06-04","active":true,"environment":"PRODUCTION"}}}`)
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptionOfferCodeOneTimeUseCodes/b3/values":
			w.Header().Set("Content-Type", "text/csv")
			_, _ = io.WriteString(w, "SECRETCODE01\nSECRETCODE02\n")
		case r.URL.Path == "/v1/subscriptionOfferCodeOneTimeUseCodes/b4/values":
			// An error whose body would hold codes if it were echoed.
			w.WriteHeader(http.StatusInternalServerError)
			_, _ = io.WriteString(w, "SECRETCODE99 partial")
		default:
			w.WriteHeader(http.StatusNotFound)
			_, _ = io.WriteString(w, `{"errors":[{"code":"NOT_FOUND","title":"The specified resource does not exist"}]}`)
		}
	}))
	t.Cleanup(srv.Close)
	return srv, &created
}

func testKey(t *testing.T) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return key
}

func TestFindOfferListMakeAndRead(t *testing.T) {
	key := testKey(t)
	srv, created := fakeASC(t, key)
	c := New(Options{KeyID: "ABCDE12345", IssuerID: "69a6de70-0000-47e3-e053-5b8c7c11a4d1", PrivateKey: key, BaseURL: srv.URL})
	ctx := t.Context()
	sub, err := c.FindSubscription(ctx, "1234567890", "com.linesmerrill.dinneros.plus.monthly")
	if err != nil || sub != "s1" {
		t.Fatalf("subscription = %q, %v", sub, err)
	}
	offer, err := c.FindOfferCode(ctx, sub, "Invite free month")
	if err != nil || offer != "o1" {
		t.Fatalf("offer = %q, %v", offer, err)
	}
	if _, err := c.FindOfferCode(ctx, sub, "Missing offer"); err == nil {
		t.Error("a missing offer was found")
	}
	batches, err := c.Batches(ctx, offer)
	if err != nil || len(batches) != 2 {
		t.Fatalf("batches = %+v, %v", batches, err)
	}
	if b := batches[0]; b.ID != "b1" || b.NumberOfCodes != 2000 || !b.Active || !b.CreatedDate.Equal(time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)) || b.Environment != "PRODUCTION" || b.ExpirationDate != "2027-06-04" {
		t.Errorf("first batch = %+v", b)
	}
	if b := batches[1]; b.Active || b.Environment != "SANDBOX" {
		t.Errorf("second batch = %+v", b)
	}
	b, err := c.CreateBatch(ctx, offer, 2000, "2027-06-04")
	if err != nil || b.ID != "b3" || b.NumberOfCodes != 2000 {
		t.Fatalf("created = %+v, %v", b, err)
	}
	body := (*created)[0]["data"].(map[string]any)
	attrs := body["attributes"].(map[string]any)
	rel := body["relationships"].(map[string]any)["offerCode"].(map[string]any)["data"].(map[string]any)
	if body["type"] != "subscriptionOfferCodeOneTimeUseCodes" || attrs["numberOfCodes"] != float64(2000) ||
		attrs["expirationDate"] != "2027-06-04" || attrs["environment"] != "PRODUCTION" || rel["id"] != "o1" || rel["type"] != "subscriptionOfferCodes" {
		t.Errorf("create body = %+v", body)
	}
	csv, err := c.Values(ctx, "b3")
	if err != nil || !strings.Contains(csv, "SECRETCODE01") {
		t.Errorf("values = %q, %v", csv, err)
	}
}

// Errors carry Apple's code and title, never a response body that isn't
// Apple's error JSON; a refused request says so.
func TestErrorsNeverHoldTheBody(t *testing.T) {
	key := testKey(t)
	srv, _ := fakeASC(t, key)
	c := New(Options{KeyID: "ABCDE12345", IssuerID: "69a6de70-0000-47e3-e053-5b8c7c11a4d1", PrivateKey: key, BaseURL: srv.URL})
	_, err := c.Values(t.Context(), "b4")
	var e *Error
	if !errors.As(err, &e) || e.Status != 500 || strings.Contains(err.Error(), "SECRETCODE") || e.Rejected() {
		t.Errorf("values error = %v", err)
	}
	_, err = c.CreateBatch(t.Context(), "o1", 2000, "2099-01-01")
	if !errors.As(err, &e) || !e.Rejected() || e.Code != "ENTITY_ERROR.ATTRIBUTE.INVALID" {
		t.Errorf("create error = %v", err)
	}
	bad := New(Options{KeyID: "ZZZZZ99999", IssuerID: "69a6de70-0000-47e3-e053-5b8c7c11a4d1", PrivateKey: key, BaseURL: srv.URL})
	if _, err := bad.Batches(t.Context(), "o1"); !errors.As(err, &e) || e.Status != 401 || e.Rejected() {
		t.Errorf("auth error = %v", err)
	}
}

// A next link to another host is refused, so the token never leaves Apple.
func TestNextLinkMustStayOnTheAPI(t *testing.T) {
	key := testKey(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, `{"data":[],"links":{"next":"https://example.com/steal"}}`)
	}))
	defer srv.Close()
	c := New(Options{KeyID: "ABCDE12345", IssuerID: "x", PrivateKey: key, BaseURL: srv.URL})
	if _, err := c.Batches(t.Context(), "o1"); err == nil {
		t.Error("followed a next link off the API")
	}
}

func TestParseDateTime(t *testing.T) {
	want := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	for _, s := range []string{"2026-12-05T12:00:00Z", "2026-12-05T12:00:00.000+0000", "2026-12-05T05:00:00.000-07:00", "2026-12-05T12:00:00+0000"} {
		if got := parseDateTime(s); !got.Equal(want) {
			t.Errorf("parseDateTime(%q) = %v", s, got)
		}
	}
	if !parseDateTime("soon").IsZero() {
		t.Error("parsed nonsense")
	}
}
