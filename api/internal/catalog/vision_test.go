package catalog

import (
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// The flagging rule (Merrill, build 124): adult or violence LIKELY or
// VERY_LIKELY, or racy VERY_LIKELY.
func TestSafeSearchVerdict(t *testing.T) {
	for _, tc := range []struct {
		a    SafeSearch
		want bool
	}{
		{SafeSearch{Adult: "VERY_UNLIKELY", Violence: "UNLIKELY", Racy: "POSSIBLE"}, false},
		{SafeSearch{Adult: "POSSIBLE", Violence: "POSSIBLE", Racy: "LIKELY"}, false},
		{SafeSearch{Adult: "LIKELY"}, true},
		{SafeSearch{Adult: "VERY_LIKELY"}, true},
		{SafeSearch{Violence: "LIKELY"}, true},
		{SafeSearch{Violence: "VERY_LIKELY"}, true},
		{SafeSearch{Racy: "VERY_LIKELY"}, true},
		{SafeSearch{Medical: "VERY_LIKELY", Spoof: "VERY_LIKELY"}, false},
		{SafeSearch{}, false},
	} {
		v := tc.a.Verdict()
		if v.Flagged != tc.want {
			t.Errorf("%+v: flagged = %v, want %v", tc.a, v.Flagged, tc.want)
		}
		if !strings.Contains(v.Detail, "adult ") || !strings.Contains(v.Detail, "racy ") {
			t.Errorf("%+v: detail = %q", tc.a, v.Detail)
		}
	}
}

// The checker downloads the photo, sends its bytes for SAFE_SEARCH_DETECTION
// with the key, and reads the answer.
func TestVisionCheckerCallsSafeSearch(t *testing.T) {
	photo := []byte("\xff\xd8\xff fake jpeg")
	var asked struct {
		key     string
		content string
		feature string
	}
	answer := `{"responses":[{"safeSearchAnnotation":{"adult":"VERY_UNLIKELY","violence":"UNLIKELY","racy":"VERY_LIKELY"}}]}`
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/photo.jpg":
			_, _ = w.Write(photo)
		case "/v1/images:annotate":
			asked.key = r.URL.Query().Get("key")
			var body struct {
				Requests []struct {
					Image struct {
						Content string `json:"content"`
					} `json:"image"`
					Features []struct {
						Type string `json:"type"`
					} `json:"features"`
				} `json:"requests"`
			}
			raw, _ := io.ReadAll(r.Body)
			if err := json.Unmarshal(raw, &body); err != nil || len(body.Requests) != 1 || len(body.Requests[0].Features) != 1 {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
			asked.content = body.Requests[0].Image.Content
			asked.feature = body.Requests[0].Features[0].Type
			_, _ = io.WriteString(w, answer)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	c := &VisionChecker{APIKey: "test-key", Endpoint: srv.URL + "/v1/images:annotate", HTTP: srv.Client()}

	v, err := c.Check(t.Context(), srv.URL+"/photo.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if !v.Flagged || v.Detail != "adult VERY_UNLIKELY, violence UNLIKELY, racy VERY_LIKELY" {
		t.Errorf("verdict = %+v", v)
	}
	if asked.key != "test-key" || asked.feature != "SAFE_SEARCH_DETECTION" || asked.content != base64.StdEncoding.EncodeToString(photo) {
		t.Errorf("asked = %+v", asked)
	}

	answer = `{"responses":[{"error":{"message":"Bad image data."}}]}`
	if _, err := c.Check(t.Context(), srv.URL+"/photo.jpg"); err == nil || !strings.Contains(err.Error(), "Bad image data") {
		t.Errorf("an error answer = %v", err)
	}
	if _, err := c.Check(t.Context(), srv.URL+"/missing.jpg"); err == nil {
		t.Error("a missing photo was checked")
	}
	// Only https photos are fetched, and never without a key.
	if _, err := c.Check(t.Context(), "http://169.254.169.254/latest"); err == nil {
		t.Error("an http address was fetched")
	}
	if _, err := (&VisionChecker{}).Check(t.Context(), srv.URL+"/photo.jpg"); err == nil {
		t.Error("checked with no key")
	}
}

// A failed call to Vision never puts the key in the error, which is stored
// and logged.
func TestVisionErrorsHideTheKey(t *testing.T) {
	photo := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("jpeg")) }))
	defer photo.Close()
	c := &VisionChecker{APIKey: "secret-key-123", Endpoint: "https://127.0.0.1:1/v1/images:annotate", HTTP: photo.Client()}
	_, err := c.Check(t.Context(), photo.URL+"/a.jpg")
	if err == nil || strings.Contains(err.Error(), "secret-key-123") {
		t.Errorf("error = %v", err)
	}
}
