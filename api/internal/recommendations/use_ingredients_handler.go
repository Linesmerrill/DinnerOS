package recommendations

import (
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/httpx"
)

// UseIngredientJSON is a chosen pantry item as the pantry has it now.
type UseIngredientJSON struct {
	PantryItemID string `json:"pantryItemId"`
	Name         string `json:"name"`
	Quantity     string `json:"quantity"`
	Unit         string `json:"unit"`
}

// UseIngredientsResponse is a week's "Use these ingredients" list.
type UseIngredientsResponse struct {
	Items []UseIngredientJSON `json:"items"`
}

type useIngredientsRequest struct {
	PantryItemIDs *[]string `json:"pantryItemIds"`
}

func newUseIngredientsResponse(items []UseIngredient) UseIngredientsResponse {
	out := UseIngredientsResponse{Items: make([]UseIngredientJSON, 0, len(items))}
	for _, it := range items {
		out.Items = append(out.Items, UseIngredientJSON{PantryItemID: it.PantryItemID, Name: it.Name, Quantity: it.Quantity, Unit: it.Unit})
	}
	return out
}

func (h *Handler) getUseIngredients(w http.ResponseWriter, r *http.Request) {
	items, err := h.opts.Service.UseIngredients(r.Context(), actor(r).HouseholdID, chi.URLParam(r, "week"))
	if err != nil {
		h.writeError(w, r, "get use ingredients failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, newUseIngredientsResponse(items))
}

func (h *Handler) putUseIngredients(w http.ResponseWriter, r *http.Request) {
	var req useIngredientsRequest
	if !httpx.DecodeJSON(w, r, &req) {
		return
	}
	if req.PantryItemIDs == nil {
		validationFailed(w, r, "Choose the ingredients to use.")
		return
	}
	m := actor(r)
	items, err := h.opts.Service.SetUseIngredients(r.Context(), m.HouseholdID, m.UserID, chi.URLParam(r, "week"), *req.PantryItemIDs)
	if err != nil {
		h.writeError(w, r, "save use ingredients failed", err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, newUseIngredientsResponse(items))
}

func (h *Handler) deleteUseIngredients(w http.ResponseWriter, r *http.Request) {
	m := actor(r)
	if err := h.opts.Service.ClearUseIngredients(r.Context(), m.HouseholdID, m.UserID, chi.URLParam(r, "week")); err != nil {
		h.writeError(w, r, "clear use ingredients failed", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
