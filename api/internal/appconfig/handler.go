// Package appconfig serves GET /api/v1/app-config: settings the app reads
// from the server so they can change without an App Store release, such as the
// public beta's join link.
package appconfig

import (
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/auth"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
)

// Options configures the handler.
type Options struct {
	Tokens auth.AccessTokenValidator
	// TestFlightURL is the public beta's join link (TESTFLIGHT_PUBLIC_URL,
	// validated by config). Empty leaves it out, and the app hides
	// "Join the Beta".
	TestFlightURL string
}

// Response is GET /api/v1/app-config's body.
type Response struct {
	// TestFlightURL is the public beta's join link, absent when unset.
	TestFlightURL string `json:"testFlightUrl,omitempty"`
}

// Handler serves the app's settings.
type Handler struct {
	opts Options
}

// NewHandler returns a Handler.
func NewHandler(opts Options) *Handler {
	return &Handler{opts: opts}
}

// Mount registers the route on r, the /api/v1 router.
func (h *Handler) Mount(r chi.Router) {
	r.With(auth.RequireAuth(h.opts.Tokens)).Get("/app-config", h.get)
}

func (h *Handler) get(w http.ResponseWriter, _ *http.Request) {
	httpx.WriteJSON(w, http.StatusOK, Response{TestFlightURL: h.opts.TestFlightURL})
}
