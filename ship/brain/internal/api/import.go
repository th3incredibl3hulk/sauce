package api

// import.go — bulk note import endpoint for benchmark/eval workloads.
//
// POST /v1/projects/{pid}/import
//
// Accepts a JSON envelope with a list of notes, validates them with the
// same rules as the typed Create path, and bulk-creates them. Idempotency
// is the caller's responsibility: re-running against the same project will
// duplicate notes unless the caller scopes the project per run (the
// tasting harness embeds {run_id} into the project name for this reason).
//
// The endpoint is intended for the tasting benchmark platform's
// engine.setup step (cell yaml engine.mcp.tool: import_corpus form is
// satisfied by either this REST endpoint or a future Admin MCP wrapper).
// Brain's existing per-note POST is fine for interactive use; bulk-import
// avoids 50–500 round trips when seeding a benchmark corpus.

import (
	"encoding/json"
	"errors"
	"net/http"

	"github.com/go-chi/chi/v5"
)

// maxImportNotes caps the number of notes per import request. Each note
// can be up to maxNoteBodyBytes (~900 KiB), so 5000 × 900 KiB ≈ 4.5 GiB
// worst case — but the request-body cap below stops things long before
// that. The note count cap exists to bound the per-request loop and the
// response payload size.
const maxImportNotes = 5000

// maxImportRequestBytes caps the bulk-import request body. 64 MiB is
// generous: a typical BIRD-Interact db slice is ~200 nodes × ~1 KiB each,
// and the largest published WixQA snapshots are <20 MiB.
const maxImportRequestBytes = 64 * 1024 * 1024

// importNoteRequest is one entry in the bulk-import body. Mirrors
// createNoteRequest's typed shape; raw markdown-with-frontmatter parsing
// is intentionally not supported here — the caller (the tasting harness or
// an engine-side wrapper script) is expected to have already produced the
// typed shape.
type importNoteRequest struct {
	Type        string         `json:"type"`
	Title       string         `json:"title"`
	Body        string         `json:"body"`
	Aliases     []string       `json:"aliases"`
	Frontmatter map[string]any `json:"frontmatter"`
	AuthorType  string         `json:"author_type"`
	AuthorID    *string        `json:"author_id"`
}

// importRequest is the wire envelope.
type importRequest struct {
	Notes []importNoteRequest `json:"notes"`
}

// importResponse summarises the run.
type importResponse struct {
	ProjectID string        `json:"project_id"`
	Created   int           `json:"created"`
	Failed    int           `json:"failed"`
	NoteIDs   []string      `json:"note_ids,omitempty"`
	Errors    []importError `json:"errors,omitempty"`
}

// importError reports per-note failures without aborting the batch.
type importError struct {
	Index int    `json:"index"`
	Title string `json:"title,omitempty"`
	Code  string `json:"code"`
	Msg   string `json:"msg"`
}

// MountImport registers the bulk-import route. Mounted alongside MountNotes
// so it shares the same RequireSharedSecret + RequireTenant gating.
func MountImport(r chi.Router, store NoteStore) {
	r.Post("/v1/projects/{pid}/import", bulkImport(store))
}

// bulkImport handles POST /v1/projects/{pid}/import.
//
// Validates the project exists for the tenant, then iterates the notes and
// calls store.Create for each. Per-note failures are reported in errors[]
// without aborting the batch — the harness wants partial progress when one
// pathological note tickles a validation rule.
func bulkImport(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectIDFromPath(w, r)
		if !ok {
			return
		}

		// Cross-tenant gate: 404 (never 403) on foreign-tenant projects.
		exists, err := store.ProjectExistsForTenant(r.Context(), tenant, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "project lookup failed", "internal")
			return
		}
		if !exists {
			respondNoteNotFound(w)
			return
		}

		r.Body = http.MaxBytesReader(w, r.Body, maxImportRequestBytes)
		var req importRequest
		dec := json.NewDecoder(r.Body)
		dec.DisallowUnknownFields()
		if err := dec.Decode(&req); err != nil {
			if checkMaxBytesError(w, err) {
				return
			}
			RespondError(w, http.StatusBadRequest, "invalid JSON: "+err.Error(), "invalid_request")
			return
		}

		if len(req.Notes) == 0 {
			RespondError(w, http.StatusBadRequest, "notes array is empty", "invalid_request")
			return
		}
		if len(req.Notes) > maxImportNotes {
			RespondError(w, http.StatusBadRequest, "too many notes (max 5000 per request)", "invalid_request")
			return
		}

		resp := importResponse{ProjectID: pid.String()}
		for i, n := range req.Notes {
			input := NoteInput{
				ProjectID:   pid,
				Type:        n.Type,
				Title:       n.Title,
				Body:        n.Body,
				Aliases:     n.Aliases,
				Frontmatter: n.Frontmatter,
				AuthorType:  n.AuthorType,
				AuthorID:    n.AuthorID,
			}
			if code, msg := validateImportNote(&input); code != "" {
				resp.Failed++
				resp.Errors = append(resp.Errors, importError{Index: i, Title: input.Title, Code: code, Msg: msg})
				continue
			}
			created, createErr := store.Create(r.Context(), tenant, input)
			if createErr != nil {
				resp.Failed++
				code := "internal"
				if errors.Is(createErr, ErrNoteNotFound) {
					code = "not_found"
				}
				resp.Errors = append(resp.Errors, importError{Index: i, Title: input.Title, Code: code, Msg: createErr.Error()})
				continue
			}
			resp.Created++
			resp.NoteIDs = append(resp.NoteIDs, created.ID.String())
		}

		// Always 200; per-note errors are in resp.Errors. Mirrors the design
		// of POST /v1/notes/{id}/links which returns 201/409 holistically;
		// here partial success is the expected case for benchmark seeding.
		status := http.StatusOK
		if resp.Created == 0 && resp.Failed > 0 {
			// Pure-failure batch — mark 422 so callers can detect quickly.
			status = http.StatusUnprocessableEntity
		}
		RespondJSON(w, status, resp)
	}
}

// validateImportNote runs the same validation rules as the typed Create
// path, but returns (code, msg) instead of writing HTTP 400 — the bulk
// importer accumulates per-note errors rather than aborting on the first.
func validateImportNote(in *NoteInput) (string, string) {
	if in.Title == "" {
		return "invalid_request", "title is required"
	}
	if len(in.Body) > maxNoteBodyBytes {
		return "invalid_request", "body exceeds 921600 bytes"
	}
	// Reuse the per-field text-shape validators.
	if code, msg := validateTextPure(in.Title, "title", maxNoteTitleLen); code != "" {
		return code, msg
	}
	if in.Type != "" {
		if code, msg := validateTextPure(in.Type, "type", maxNoteTypeLen); code != "" {
			return code, msg
		}
	}
	if code, msg := validateAuthorFields(in.AuthorType, in.AuthorID); code != "" {
		return code, msg
	}
	if len(in.Aliases) > maxNoteAliasCount {
		return "invalid_request", "too many aliases"
	}
	seen := make(map[string]struct{}, len(in.Aliases))
	for _, a := range in.Aliases {
		if a == "" {
			return "invalid_request", "alias must not be empty"
		}
		if _, dup := seen[a]; dup {
			return "invalid_request", "duplicate alias"
		}
		seen[a] = struct{}{}
		if code, msg := validateTextPure(a, "alias", maxNoteAliasLen); code != "" {
			return code, msg
		}
	}
	return "", ""
}
