package appconfig

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/go-chi/chi/v5"
)

type fakeTokens map[string]string

func (f fakeTokens) ValidateAccessToken(token string) (string, error) {
	if id, ok := f[token]; ok {
		return id, nil
	}
	return "", errors.New("invalid")
}

func get(t *testing.T, opts Options, token string) (*httptest.ResponseRecorder, map[string]any) {
	t.Helper()
	opts.Tokens = fakeTokens{"good": "user-1"}
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler(opts).Mount)
	req := httptest.NewRequest(http.MethodGet, "/api/v1/app-config", nil)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	var body map[string]any
	if rec.Code == http.StatusOK {
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
			t.Fatalf("body %q: %v", rec.Body, err)
		}
	}
	return rec, body
}

func TestAppConfigServesTheBetaLink(t *testing.T) {
	const link = "https://testflight.apple.com/join/6YfBsjF8"
	rec, body := get(t, Options{TestFlightURL: link}, "good")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d (%s)", rec.Code, rec.Body)
	}
	if body["testFlightUrl"] != link {
		t.Errorf("testFlightUrl = %v, want %s", body["testFlightUrl"], link)
	}
}

func TestAppConfigLeavesOutAnUnsetLink(t *testing.T) {
	rec, body := get(t, Options{}, "good")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d (%s)", rec.Code, rec.Body)
	}
	if _, ok := body["testFlightUrl"]; ok {
		t.Errorf("body = %v, want no testFlightUrl", body)
	}
}

func TestAppConfigNeedsSignIn(t *testing.T) {
	for _, token := range []string{"", "bad"} {
		rec, _ := get(t, Options{TestFlightURL: "https://testflight.apple.com/join/6YfBsjF8"}, token)
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("token %q: status = %d, want 401", token, rec.Code)
		}
	}
}
