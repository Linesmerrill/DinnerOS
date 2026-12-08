// Package qaimagesearch is a stand-in Google Images results page for the UI
// tests (build 124), served only by a development server with developer
// sign-in on. The app's Search the Web loads it instead of Google when a test
// launches it with QA_IMAGE_SEARCH_URL, so picking a photo is the same on
// every run and never leaves the Mac.
//
// The page is laid out the way Google's is where the app's tap catcher looks:
// each result is an <img> inside an <a> whose href is "/imgres?imgurl=<the
// full-size photo>". One result's thumbnail is a data: image and its imgurl
// answers with a web page instead of a photo, for the thumbnail fallback.
package qaimagesearch

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"html/template"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"

	"github.com/go-chi/chi/v5"
)

// Base is the results page's path under /api/v1.
const Base = "/dev/image-search"

const (
	// FullWidth and FullHeight are every full-size photo's size.
	FullWidth, FullHeight = 1200, 900
	// ThumbWidth and ThumbHeight are every thumbnail's size, data: included.
	ThumbWidth, ThumbHeight = 240, 180
	// Results is how many photos the page shows.
	Results = 8
	// FallbackResult is the result (1-based) whose full-size link isn't a
	// photo and whose thumbnail is a data: image.
	FallbackResult = 2
)

// palette colours each result's dish and plate, so the screenshots look like
// a page of food photos rather than one flat colour.
var palette = []struct{ dish, plate color.RGBA }{
	{color.RGBA{0xd9, 0x6c, 0x2b, 0xff}, color.RGBA{0xf4, 0xe9, 0xd8, 0xff}},
	{color.RGBA{0x7a, 0xa8, 0x3c, 0xff}, color.RGBA{0xee, 0xee, 0xe6, 0xff}},
	{color.RGBA{0xb8, 0x3a, 0x2e, 0xff}, color.RGBA{0xf2, 0xe4, 0xcf, 0xff}},
	{color.RGBA{0xe0, 0xb1, 0x3d, 0xff}, color.RGBA{0x3b, 0x4a, 0x5a, 0xff}},
	{color.RGBA{0x8b, 0x5a, 0x3c, 0xff}, color.RGBA{0xe8, 0xe2, 0xd6, 0xff}},
	{color.RGBA{0xc9, 0x4f, 0x6d, 0xff}, color.RGBA{0xf6, 0xf0, 0xe8, 0xff}},
	{color.RGBA{0x4f, 0x8a, 0x6b, 0xff}, color.RGBA{0xdd, 0xd3, 0xc2, 0xff}},
	{color.RGBA{0xe8, 0x8a, 0x3a, 0xff}, color.RGBA{0x2f, 0x2f, 0x33, 0xff}},
}

// Handler serves the page and its photos. It needs no sign-in: nothing on it
// is anyone's.
type Handler struct {
	mu    sync.Mutex
	cache map[string][]byte
}

// NewHandler returns a Handler.
func NewHandler() *Handler { return &Handler{cache: map[string][]byte{}} }

// Mount registers the routes on the /api/v1 router.
func (h *Handler) Mount(r chi.Router) {
	r.Get(Base, h.page)
	r.Get(Base+"/full/{n}.jpg", h.photo(FullWidth, FullHeight))
	r.Get(Base+"/thumb/{n}.jpg", h.photo(ThumbWidth, ThumbHeight))
	r.Get(Base+"/not-a-photo", h.notAPhoto)
}

type result struct {
	Href  string
	Src   template.URL
	Alt   string
	Index int
}

var pageTemplate = template.Must(template.New("page").Parse(`<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{.Query}} - Google Search</title>
<style>
/* 16px from each side, the app's margin everywhere else (Hark's build 136 review, item 13). */
:root { color-scheme: light dark; }
body { margin: 0; font: 15px -apple-system, Helvetica, sans-serif; background: Canvas; color: CanvasText; }
h1 { font-size: 15px; font-weight: 600; margin: 12px 16px 8px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 6px; padding: 0 16px 24px; }
.grid a { display: block; text-decoration: none; color: inherit; }
.grid img { width: 100%; aspect-ratio: 4 / 3; object-fit: cover; border-radius: 10px; display: block; }
.grid span { display: block; font-size: 12px; opacity: .7; padding: 4px 2px 0; }
</style></head>
<body>
<h1>Results for {{.Query}}</h1>
<div class="grid">
{{range .Results}}<div class="result"><a href="{{.Href}}"><div class="frame"><img src="{{.Src}}" alt="{{.Alt}}"></div><span>{{.Alt}}</span></a></div>
{{end}}</div>
</body></html>`))

func (h *Handler) page(w http.ResponseWriter, r *http.Request) {
	q := strings.Join(strings.Fields(r.URL.Query().Get("q")), " ")
	if q == "" {
		q = "dinner"
	}
	origin := "http://" + r.Host
	base := origin + "/api/v1" + Base
	results := make([]result, 0, Results)
	for i := 1; i <= Results; i++ {
		full := fmt.Sprintf("%s/full/%d.jpg", base, i)
		src := template.URL(fmt.Sprintf("%s/thumb/%d.jpg", base, i))
		if i == FallbackResult {
			full = base + "/not-a-photo"
			thumb := h.jpeg(i, ThumbWidth, ThumbHeight)
			src = template.URL("data:image/jpeg;base64," + base64.StdEncoding.EncodeToString(thumb))
		}
		results = append(results, result{
			Href:  "/imgres?imgurl=" + url.QueryEscape(full) + "&imgrefurl=" + url.QueryEscape(origin+"/recipes/"+strconv.Itoa(i)),
			Src:   src,
			Alt:   fmt.Sprintf("%s photo %d", q, i),
			Index: i,
		})
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_ = pageTemplate.Execute(w, struct {
		Query   string
		Results []result
	}{q, results})
}

func (h *Handler) photo(width, height int) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		n, err := strconv.Atoi(chi.URLParam(r, "n"))
		if err != nil || n < 1 || n > Results {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "image/jpeg")
		_, _ = w.Write(h.jpeg(n, width, height))
	}
}

// notAPhoto is the full-size link that answers with a page, as a site that
// blocks downloads does.
func (h *Handler) notAPhoto(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write([]byte("<!doctype html><title>Blocked</title><p>This site doesn't allow that."))
}

// jpeg draws result n at width x height: a plate with the dish on it.
func (h *Handler) jpeg(n, width, height int) []byte {
	key := fmt.Sprintf("%d-%dx%d", n, width, height)
	h.mu.Lock()
	defer h.mu.Unlock()
	if b, ok := h.cache[key]; ok {
		return b
	}
	c := palette[(n-1)%len(palette)]
	img := image.NewRGBA(image.Rect(0, 0, width, height))
	cx, cy := float64(width)/2, float64(height)/2
	plate := float64(min(width, height)) * 0.42
	dish := plate * 0.62
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			dx, dy := float64(x)-cx, float64(y)-cy
			d2 := dx*dx + dy*dy
			switch {
			case d2 < dish*dish:
				img.SetRGBA(x, y, c.dish)
			case d2 < plate*plate:
				img.SetRGBA(x, y, color.RGBA{0xfa, 0xfa, 0xf7, 0xff})
			default:
				img.SetRGBA(x, y, c.plate)
			}
		}
	}
	var buf bytes.Buffer
	_ = jpeg.Encode(&buf, img, &jpeg.Options{Quality: 85})
	h.cache[key] = buf.Bytes()
	return h.cache[key]
}
