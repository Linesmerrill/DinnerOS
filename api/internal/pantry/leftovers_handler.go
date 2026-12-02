package pantry

import (
	"net/http"
	"strconv"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/households"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
)

// --- Wire types: leftovers (leftovers.go) ----------------------------------------

// LeftoversResponse is returned by GET and PUT .../pantry/leftovers.
type LeftoversResponse struct {
	// Default is keep, ask, or dont_keep: the household's choice for every
	// item without its own.
	Default LeftoverChoice `json:"default"`
	// Choices are the household's own per-item choices, by name.
	Choices []LeftoverChoiceResponse `json:"choices"`
	// Items decide each name asked for (?name=), or else every pantry item
	// and every ingredient of the household's recipes. A name not listed
	// follows Default when it's ask or dont_keep, and is kept otherwise.
	Items []LeftoverItemResponse `json:"items"`
	// KeepWhatsLeft are pantry items stocked in the last two weeks whose
	// choice is ask and that nobody answered: putting the groceries away
	// asks "Keep what's left?" about them.
	KeepWhatsLeft []LeftoverItemResponse `json:"keepWhatsLeft"`
}

// LeftoverChoiceResponse is one of the household's per-item choices.
type LeftoverChoiceResponse struct {
	Key       string         `json:"key"`
	Name      string         `json:"name"`
	Choice    LeftoverChoice `json:"choice"`
	UpdatedAt time.Time      `json:"updatedAt"`
}

// LeftoverItemResponse is one item's choice. Source is yours (the
// household chose it for this item), household (its default), or suggested.
// Once is keep or toss when "Keep what's left?" was answered for what's at
// home now, else null.
type LeftoverItemResponse struct {
	Key    string         `json:"key"`
	Name   string         `json:"name"`
	Choice LeftoverChoice `json:"choice"`
	Source LeftoverSource `json:"source"`
	Once   *LeftoverOnce  `json:"once"`
}

// SetLeftoverDefaultRequest is the body of PUT .../pantry/leftovers.
type SetLeftoverDefaultRequest struct {
	Default LeftoverChoice `json:"default"`
}

// SetLeftoverChoiceRequest is the body of PUT .../pantry/leftovers/items.
type SetLeftoverChoiceRequest struct {
	Name   string         `json:"name"`
	Choice LeftoverChoice `json:"choice"`
}

// RemoveLeftoverChoiceRequest is the body of DELETE
// .../pantry/leftovers/items.
type RemoveLeftoverChoiceRequest struct {
	Name string `json:"name"`
}

// AnswerKeepWhatsLeftRequest is the body of POST
// .../pantry/leftovers/answers: "Keep what's left?" from putting the
// groceries away. remember also makes it the item's choice.
type AnswerKeepWhatsLeftRequest struct {
	Name     string `json:"name"`
	Keep     bool   `json:"keep"`
	Remember bool   `json:"remember"`
}

// MealLeftoversResponse is returned by GET .../pantry/leftovers/meal: the
// pantry items the meal will leave some of whose rest isn't simply kept.
type MealLeftoversResponse struct {
	Items []MealLeftoverResponse `json:"items"`
}

// MealLeftoverResponse is one of them. Choice is ask (no answer yet) or
// dont_keep (tossed unless saved this time).
type MealLeftoverResponse struct {
	ItemID string         `json:"itemId"`
	Key    string         `json:"key"`
	Name   string         `json:"name"`
	Choice LeftoverChoice `json:"choice"`
	Source LeftoverSource `json:"source"`
}

func newLeftoversResponse(o LeftoverOverview) LeftoversResponse {
	resp := LeftoversResponse{
		Default: o.Default, Choices: []LeftoverChoiceResponse{}, Items: []LeftoverItemResponse{}, KeepWhatsLeft: []LeftoverItemResponse{},
	}
	for _, c := range o.Choices {
		resp.Choices = append(resp.Choices, LeftoverChoiceResponse{Key: c.Key, Name: c.Name, Choice: c.Choice, UpdatedAt: c.UpdatedAt.UTC()})
	}
	item := func(it LeftoverItem) LeftoverItemResponse {
		r := LeftoverItemResponse{Key: it.Key, Name: it.Name, Choice: it.Choice, Source: it.Source}
		if it.Once != "" {
			once := it.Once
			r.Once = &once
		}
		return r
	}
	for _, it := range o.Items {
		resp.Items = append(resp.Items, item(it))
	}
	for _, it := range o.KeepWhatsLeft {
		resp.KeepWhatsLeft = append(resp.KeepWhatsLeft, item(it))
	}
	return resp
}

// --- Handlers -----------------------------------------------------------------

func (h *Handler) getLeftovers(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	h.writeLeftovers(w, r, actor.HouseholdID, r.URL.Query()["name"])
}

func (h *Handler) writeLeftovers(w http.ResponseWriter, r *http.Request, householdID string, names []string) {
	o, err := h.opts.Service.Leftovers(r.Context(), householdID, names)
	if err != nil {
		h.writeError(w, r, "list leftover choices failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, newLeftoversResponse(o))
}

func (h *Handler) putLeftoverDefault(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req SetLeftoverDefaultRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if _, err := h.opts.Service.SetLeftoverDefault(r.Context(), actor, req.Default); err != nil {
		h.writeError(w, r, "set leftover default failed", err)
		return
	}
	h.writeLeftovers(w, r, actor.HouseholdID, nil)
}

func (h *Handler) putLeftoverChoice(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req SetLeftoverChoiceRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	p, err := h.opts.Service.SetLeftoverChoice(r.Context(), actor, req.Name, req.Choice)
	if err != nil {
		h.writeError(w, r, "set leftover choice failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, LeftoverChoiceResponse{Key: p.Key, Name: p.Name, Choice: p.Choice, UpdatedAt: p.UpdatedAt.UTC()})
}

func (h *Handler) deleteLeftoverChoice(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req RemoveLeftoverChoiceRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if err := h.opts.Service.RemoveLeftoverChoice(r.Context(), actor, req.Name); err != nil {
		h.writeError(w, r, "remove leftover choice failed", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (h *Handler) answerKeepWhatsLeft(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	var req AnswerKeepWhatsLeftRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if _, err := h.opts.Service.AnswerKeepWhatsLeft(r.Context(), actor, req.Name, req.Keep, req.Remember); err != nil {
		h.writeError(w, r, "answer keep what's left failed", err)
		return
	}
	h.writeLeftovers(w, r, actor.HouseholdID, nil)
}

func (h *Handler) mealLeftovers(w http.ResponseWriter, r *http.Request) {
	actor, _ := households.MembershipFromContext(r.Context())
	q := r.URL.Query()
	servings, err := strconv.Atoi(q.Get("servings"))
	if err != nil {
		h.writeError(w, r, "", invalid("Say how many servings."))
		return
	}
	list, err := h.opts.Service.MealLeftovers(r.Context(), actor.HouseholdID, q.Get("recipeId"), q.Get("entryId"), servings)
	if err != nil {
		h.writeError(w, r, "list meal leftovers failed", err)
		return
	}
	resp := MealLeftoversResponse{Items: []MealLeftoverResponse{}}
	for _, m := range list {
		resp.Items = append(resp.Items, MealLeftoverResponse(m))
	}
	httpx.WriteJSON(w, http.StatusOK, resp)
}
