package api

import (
	"errors"
	"net/http"

	"github.com/go-chi/chi/v5"
)

// listReferencesResponse is the wire shape for GET /v1/notes/{id}/references.
// Total is the count returned (server-capped at MaxReferenceResults).
type listReferencesResponse struct {
	Edges []Edge `json:"edges"`
	Total int    `json:"total"`
}

// MaxReferenceResults is the server-side hard cap on outbound references
// returned by GET /v1/notes/{id}/references. No exposed pagination
// parameter in v1; the db layer enforces the same cap in SQL.
const MaxReferenceResults = 500

// MountReferences registers the /v1/notes/{id}/references route.
func MountReferences(r chi.Router, store NoteStore) {
	r.Get("/v1/notes/{id}/references", listReferences(store))
	r.Get("/v1/projects/{pid}/edges", listProjectEdges(store))
}

// listProjectEdges handles GET /v1/projects/{pid}/edges.
func listProjectEdges(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectIDFromPath(w, r)
		if !ok {
			return
		}
		edges, err := store.ListEdgesByProject(r.Context(), tenant, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "list edges failed", "internal")
			return
		}
		if edges == nil {
			edges = []Edge{}
		}
		RespondJSON(w, http.StatusOK, listReferencesResponse{
			Edges: edges,
			Total: len(edges),
		})
	}
}

// listReferences handles GET /v1/notes/{id}/references.
func listReferences(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseNoteID(w, r)
		if !ok {
			return
		}
		edges, err := store.ListReferencesFrom(r.Context(), tenant, id)
		if err != nil {
			if errors.Is(err, ErrNoteNotFound) {
				respondNoteNotFound(w)
				return
			}
			RespondError(w, http.StatusInternalServerError, "list references failed", "internal")
			return
		}
		if edges == nil {
			edges = []Edge{}
		}
		RespondJSON(w, http.StatusOK, listReferencesResponse{
			Edges: edges,
			Total: len(edges),
		})
	}
}
