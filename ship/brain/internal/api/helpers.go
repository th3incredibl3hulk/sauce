package api

import (
	"net/http"

	"github.com/google/uuid"
)

// requireProjectExists writes a 404 or 500 and returns false when the project
// does not belong to the tenant. Returns true when the caller may proceed.
// notes must be non-nil.
func requireProjectExists(w http.ResponseWriter, r *http.Request, notes NoteStore, tenant, pid uuid.UUID) bool {
	exists, err := notes.ProjectExistsForTenant(r.Context(), tenant, pid)
	if err != nil {
		RespondError(w, http.StatusInternalServerError, "internal error", "internal")
		return false
	}
	if !exists {
		RespondError(w, http.StatusNotFound, "project not found", "not_found")
		return false
	}
	return true
}
