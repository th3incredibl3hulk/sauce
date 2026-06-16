package api

import (
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/go-chi/chi/v5"
)

// Application-layer caps for the search API.
const (
	// maxSearchQueryLen is the rune cap for the q parameter.
	maxSearchQueryLen = 1024
	// defaultSearchLimit is applied when the caller omits the limit param.
	defaultSearchLimit = 50
	// maxSearchLimit caps the limit param. Values above this are clamped down
	// (not rejected) so naive callers get useful results.
	maxSearchLimit = 200
	// maxSearchOffset caps the cursor/offset param to prevent unbounded
	// OFFSET values from causing expensive Postgres scans (?cursor=999999999 DoS).
	maxSearchOffset = 10000
)

// SearchOptions parameterizes NoteStore.Search.
//
// Offset is the v1 pagination handle: the URL accepts a `cursor` query
// parameter that is treated as a numeric offset until keyset pagination
// lands (sauce-73q). The field is intentionally named Offset because that
// is the actual SQL semantic; `cursor` is the wire alias we expose so the
// future keyset rollout can replace the implementation without renaming
// the param.
type SearchOptions struct {
	Query  string
	Type   string
	Limit  int
	Offset int
}

// SearchResult is one hit from a full-text search.
type SearchResult struct {
	NoteID string  `json:"note_id"`
	Title  string  `json:"title"`
	Score  float64 `json:"score"`
	// Snippet is HTML with <mark>...</mark> wrapping matched terms.
	// Consumers MUST escape any surrounding context if rendered into a DOM —
	// the body content itself is user-controlled. The tags are guaranteed safe;
	// the text between them is not.
	Snippet string `json:"snippet"`
	// Aliases are the note's stable external identifiers in insertion order.
	// aliases[0] is the canonical benchmark ID (e.g. "kb-4") per the Wave 13
	// contract: engines must populate aliases[0] with the kb-slug at ingest so
	// tasting evaluators can match retrieved hits against gold references without
	// per-engine adapter code.
	Aliases []string `json:"aliases"`
}

// searchResponse is the wire shape for GET /v1/projects/{pid}/search.
// Total and NextCursor are reserved (always null in v1) — keyset pagination
// is a future refactor.
type searchResponse struct {
	Results    []SearchResult `json:"results"`
	Total      *int           `json:"total"`
	NextCursor *string        `json:"next_cursor"`
}

// MountSearch registers the /v1/projects/{pid}/search route.
func MountSearch(r chi.Router, store NoteStore) {
	r.Get("/v1/projects/{pid}/search", searchNotes(store))
}

// searchNotes handles GET /v1/projects/{pid}/search.
func searchNotes(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectIDFromPath(w, r)
		if !ok {
			return
		}
		q := strings.TrimSpace(r.URL.Query().Get("q"))
		if q == "" {
			RespondError(w, http.StatusBadRequest, "q is required", "invalid_request")
			return
		}
		if !validateText(w, q, "q", maxSearchQueryLen) {
			return
		}
		typeFilter := strings.TrimSpace(r.URL.Query().Get("type"))
		if typeFilter != "" && !validateText(w, typeFilter, "type", maxNoteTypeLen) {
			return
		}
		// Be permissive on limit/cursor parsing: non-numeric values fall back to
		// defaults rather than 400. Naive callers (curl, copy-paste from URL bar)
		// get useful results; strict typed clients pass valid ints.
		limit := defaultSearchLimit
		if raw := r.URL.Query().Get("limit"); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil {
				limit = v
			}
		}
		if limit < 1 {
			limit = 1
		}
		if limit > maxSearchLimit {
			limit = maxSearchLimit
		}
		offset := 0
		if raw := r.URL.Query().Get("cursor"); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil {
				offset = v
			}
		}
		if offset < 0 {
			offset = 0
		}
		if offset > maxSearchOffset {
			offset = maxSearchOffset
		}

		exists, err := store.ProjectExistsForTenant(r.Context(), tenant, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "search failed", "internal")
			return
		}
		if !exists {
			respondNoteNotFound(w)
			return
		}

		results, err := store.Search(r.Context(), tenant, pid, SearchOptions{
			Query:  q,
			Type:   typeFilter,
			Limit:  limit,
			Offset: offset,
		})
		if err != nil {
			if errors.Is(err, ErrNoteNotFound) {
				respondNoteNotFound(w)
				return
			}
			RespondError(w, http.StatusInternalServerError, "search failed", "internal")
			return
		}
		if results == nil {
			results = []SearchResult{}
		}
		RespondJSON(w, http.StatusOK, searchResponse{
			Results:    results,
			Total:      nil,
			NextCursor: nil,
		})
	}
}
