package qaimagesearch

import (
	"bytes"
	"encoding/base64"
	"html"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
)

func newServer(t *testing.T) *httptest.Server {
	t.Helper()
	r := chi.NewRouter()
	r.Route("/api/v1", NewHandler().Mount)
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return srv
}

func get(t *testing.T, address string) (*http.Response, []byte) {
	t.Helper()
	res, err := http.Get(address)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	var buf bytes.Buffer
	if _, err := buf.ReadFrom(res.Body); err != nil {
		t.Fatal(err)
	}
	return res, buf.Bytes()
}

var (
	resultRE = regexp.MustCompile(`<a href="([^"]+)"><div class="frame"><img src="([^"]+)" alt="([^"]+)">`)
)

func TestThePageLooksLikeGoogleImagesForTheQuery(t *testing.T) {
	srv := newServer(t)
	res, body := get(t, srv.URL+"/api/v1"+Base+"?q="+url.QueryEscape("Tomato  Soup <b>"))
	if res.StatusCode != http.StatusOK || !strings.HasPrefix(res.Header.Get("Content-Type"), "text/html") {
		t.Fatalf("page = %d %s", res.StatusCode, res.Header.Get("Content-Type"))
	}
	page := string(body)
	if !strings.Contains(page, "Results for Tomato Soup &lt;b&gt;") {
		t.Errorf("the page doesn't name the search (escaped): %s", page)
	}
	matches := resultRE.FindAllStringSubmatch(page, -1)
	if len(matches) != Results {
		t.Fatalf("%d results; want %d", len(matches), Results)
	}
	for i, m := range matches {
		href := html.UnescapeString(m[1])
		link, err := url.Parse(href)
		if err != nil || link.Path != "/imgres" {
			t.Fatalf("result %d link %q", i+1, href)
		}
		full := link.Query().Get("imgurl")
		src := html.UnescapeString(m[2])
		if i+1 == FallbackResult {
			if !strings.HasSuffix(full, Base+"/not-a-photo") || !strings.HasPrefix(src, "data:image/jpeg;base64,") {
				t.Errorf("fallback result: full %q, thumbnail %.40q", full, src)
			}
			data, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(src, "data:image/jpeg;base64,"))
			if err != nil {
				t.Fatal(err)
			}
			wantSize(t, data, ThumbWidth, ThumbHeight)
			// The full-size link is a page, not a photo.
			res, body := get(t, full)
			if !strings.HasPrefix(res.Header.Get("Content-Type"), "text/html") || bytes.HasPrefix(body, []byte{0xff, 0xd8}) {
				t.Errorf("not-a-photo answered %s", res.Header.Get("Content-Type"))
			}
			continue
		}
		if !strings.HasPrefix(full, srv.URL+"/api/v1"+Base+"/full/") {
			t.Errorf("result %d imgurl %q", i+1, full)
		}
		res, data := get(t, full)
		if res.StatusCode != http.StatusOK || res.Header.Get("Content-Type") != "image/jpeg" {
			t.Fatalf("full %d = %d %s", i+1, res.StatusCode, res.Header.Get("Content-Type"))
		}
		wantSize(t, data, FullWidth, FullHeight)
		_, thumb := get(t, src)
		wantSize(t, thumb, ThumbWidth, ThumbHeight)
		if m[3] != "Tomato Soup &lt;b&gt; photo "+string(rune('0'+i+1)) {
			t.Errorf("alt = %q", m[3])
		}
	}
}

func TestABlankQueryStillShowsResults(t *testing.T) {
	_, body := get(t, newServer(t).URL+"/api/v1"+Base)
	if len(resultRE.FindAllString(string(body), -1)) != Results {
		t.Errorf("blank query page: %s", body)
	}
}

func TestUnknownPhotosAreNotFound(t *testing.T) {
	srv := newServer(t)
	for _, p := range []string{"/full/0.jpg", "/full/9.jpg", "/thumb/x.jpg"} {
		if res, _ := get(t, srv.URL+"/api/v1"+Base+p); res.StatusCode != http.StatusNotFound {
			t.Errorf("%s = %d", p, res.StatusCode)
		}
	}
}

func wantSize(t *testing.T, data []byte, w, h int) {
	t.Helper()
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("not a JPEG: %v", err)
	}
	if cfg.Width != w || cfg.Height != h {
		t.Errorf("size %dx%d; want %dx%d", cfg.Width, cfg.Height, w, h)
	}
}

// The heading and grid sit 16px from each side, the app's margin everywhere else, not 8px
// (Hark's build 136 review, item 13).
func TestThePageKeepsTheAppsSideMargin(t *testing.T) {
	srv := newServer(t)
	_, body := get(t, srv.URL+"/api/v1"+Base+"?q=soup")
	page := string(body)
	for _, rule := range []string{
		"h1 { font-size: 15px; font-weight: 600; margin: 12px 16px 8px; }",
		"padding: 0 16px 24px; }",
	} {
		if !strings.Contains(page, rule) {
			t.Errorf("the page doesn't have %q", rule)
		}
	}
}
