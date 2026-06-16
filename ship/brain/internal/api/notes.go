package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/collibra/finch/internal/frontmatter"
)

// Application-layer caps for the notes API. The DB columns are TEXT/JSONB
// with no width constraint; these caps live at the boundary so we never
// rely on a DB error to enforce input shape.
const (
	maxNoteTitleLen     = 512     // runes
	maxNoteTypeLen      = 64      // runes
	maxNoteAliasLen     = 256     // runes per alias entry
	maxNoteAliasCount   = 32      // total aliases
	maxAuthorTypeLen    = 64      // runes; same budget as maxNoteTypeLen
	maxAuthorIDLen      = 256     // runes; opaque-from-Bird, but capped to keep the column bounded
	maxNoteRequestBytes = 1 << 20 // 1 MiB request body cap (notes are larger than projects)
	// maxNoteBodyBytes caps note body to keep title||' '||body under Postgres tsvector's
	// 1,048,575 byte limit (search.go uses to_tsvector for FTS). The 1 MiB request cap
	// is approximately equal to the tsvector limit, but the title||' '||body concatenation
	// in the FTS query can push over — a body at this cap plus a max-length title stays safe.
	maxNoteBodyBytes = 900 * 1024
)

// Ontology namespace prefix for all typed identifiers.
const OntologyPrefix = "ce:"

// Note types.
const (
	DefaultNoteType = OntologyPrefix + "Note"
	ConceptNoteType = OntologyPrefix + "ConceptNote"
	DistillAuthor   = OntologyPrefix + "DistillAuthor"
)

// Edge relation types.
const (
	RelReferences    = OntologyPrefix + "references"
	RelExtractedFrom = OntologyPrefix + "extractedFrom"
	RelRelatedTo     = OntologyPrefix + "relatedTo"
)

// defaultEdgeRelType is the rel_type used for /links when the caller does
// not specify one.
const defaultEdgeRelType = RelReferences

// Note is the API-shaped projection of a row in the notes table. TenantID is
// exported on the wire (sauce-lsly): Bird treats tenant as opaque, but the
// JSON envelope must include it so Bird-side validators can confirm rows
// match the requesting tenant. Reverses the earlier opaque-handle design
// from sauce-fxss.
type Note struct {
	ID          uuid.UUID      `json:"id"`
	TenantID    uuid.UUID      `json:"tenant_id"`
	ProjectID   uuid.UUID      `json:"project_id"`
	Type        string         `json:"type"`
	Title       string         `json:"title"`
	Body        string         `json:"body"`
	Frontmatter map[string]any `json:"frontmatter"`
	Aliases     []string       `json:"aliases"`
	// AuthorType is the kind of author that produced this note
	// (e.g. ce:HumanAuthor, ce:AgentAuthor). Always present in API output;
	// column default ce:HumanAuthor applies at the schema level.
	AuthorType string `json:"author_type"`
	// AuthorID is an opaque identifier for the author — Bird user id,
	// rodauth-oauth client id, or extractor identity. Pointer for null-vs-set
	// distinction; JSON serializes as null when unset. Brain does not validate.
	AuthorID  *string   `json:"author_id"`
	Version   int64     `json:"version"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

// NewNoteRow constructs a Note from individual columns returned by a DB
// scan. The positional signature is constrained by the canonical column scan
// order in db/notes.go::scanNote. Tests use newTestNote helper to avoid the
// long-tail.
//
// authorType is the (non-null) author kind, defaulting to ce:HumanAuthor at
// the schema level. authorID is nullable — pass nil for SQL NULL. version is
// the optimistic-concurrency counter (DB column default 1).
func NewNoteRow(id, tenantID, projectID uuid.UUID, noteType, title, body string,
	frontmatter map[string]any, aliases []string, createdAt, updatedAt time.Time,
	authorType string, authorID *string, version int64) Note {
	return Note{
		ID:          id,
		TenantID:    tenantID,
		ProjectID:   projectID,
		Type:        noteType,
		Title:       title,
		Body:        body,
		Frontmatter: frontmatter,
		Aliases:     aliases,
		AuthorType:  authorType,
		AuthorID:    authorID,
		Version:     version,
		CreatedAt:   createdAt,
		UpdatedAt:   updatedAt,
	}
}

// Edge is the API-shaped projection of a row in the edges table.
type Edge struct {
	ID        uuid.UUID `json:"id"`
	ProjectID uuid.UUID `json:"project_id"`
	FromNote  uuid.UUID `json:"from_note"`
	ToNote    uuid.UUID `json:"to_note"`
	RelType   string    `json:"rel_type"`
	CreatedAt time.Time `json:"created_at"`
}

// NewEdgeRow constructs an Edge from columns. Symmetry with NewNoteRow.
func NewEdgeRow(id, projectID, fromNote, toNote uuid.UUID, relType string, createdAt time.Time) Edge {
	return Edge{
		ID:        id,
		ProjectID: projectID,
		FromNote:  fromNote,
		ToNote:    toNote,
		RelType:   relType,
		CreatedAt: createdAt,
	}
}

// NoteFilter parameterizes ListByProject. Empty fields mean "no filter".
// Alias filters by alias membership (the ?alias= query parameter). The
// "tags" convention (frontmatter-level tags used for internal categorization)
// is a separate future concept — it is NOT this field.
//
// Limit/Offset support pagination (sauce-qll, MCP list_notes). Limit==0
// means "use the store's hard cap" (currently 500). Offset is clamped at the
// handler layer; the store treats negatives as 0.
type NoteFilter struct {
	Type   string
	Alias  string
	Limit  int
	Offset int
}

// NoteInput is the typed write-shape for Create/Update.
//
// AuthorType is the author kind; empty string lets the DB column default
// (ce:HumanAuthor) apply via COALESCE(NULLIF(...)). AuthorID is the opaque
// author identifier; nil means SQL NULL.
//
// Version is the optimistic-concurrency sentinel for Update. Zero means "no
// check" (backward-compatible / wildcard If-Match). Non-zero is compared to
// the stored version; mismatch returns ErrVersionConflict.
type NoteInput struct {
	ProjectID   uuid.UUID
	Type        string
	Title       string
	Body        string
	Aliases     []string
	Frontmatter map[string]any
	AuthorType  string
	AuthorID    *string
	Version     int64
}

// ErrNoteNotFound is returned when a row is missing OR belongs to a project
// outside the caller's tenant. Mirrors ErrProjectNotFound: the handler maps
// it to 404 (never 403) so existence cannot be probed across tenants.
var ErrNoteNotFound = errors.New("note not found")

// ErrVersionConflict is returned by Update when the caller supplied a non-zero
// Version that does not match the current stored version. The handler maps this
// to 412 Precondition Failed with code "version_conflict".
var ErrVersionConflict = errors.New("version conflict")

// ErrNoteSelfLink is returned when a link request specifies the same id for
// both endpoints. A self-edge is meaningless and likely a caller bug.
var ErrNoteSelfLink = errors.New("note cannot link to itself")

// ErrEdgeAlreadyExists is returned when (from_note, to_note, rel_type) already
// exists in the edges table. The handler maps this to 409.
var ErrEdgeAlreadyExists = errors.New("edge already exists")

// NoteStore is the persistence contract used by the notes HTTP handlers.
// All methods are tenant-scoped via a JOIN through projects.tenant_id; the
// notes table itself has no tenant_id column.
//
// Cross-tenant lookups MUST return ErrNoteNotFound, never a 403-style error.
type NoteStore interface {
	// ProjectExistsForTenant returns true iff projectID belongs to tenantID.
	// It is used by listNotes to distinguish "project not found" (404) from
	// "project exists but has no notes" (200+[]), preventing cross-tenant
	// enumeration via the empty-list oracle.
	ProjectExistsForTenant(ctx context.Context, tenantID, projectID uuid.UUID) (bool, error)
	ListByProject(ctx context.Context, tenantID, projectID uuid.UUID, f NoteFilter) ([]Note, error)
	Create(ctx context.Context, tenantID uuid.UUID, in NoteInput) (Note, error)
	Get(ctx context.Context, tenantID, noteID uuid.UUID) (Note, error)
	Update(ctx context.Context, tenantID, noteID uuid.UUID, in NoteInput) (Note, error)
	Delete(ctx context.Context, tenantID, noteID uuid.UUID) error
	Link(ctx context.Context, tenantID, fromID, toID uuid.UUID, relType string) (Edge, error)
	// Search runs a tenant-scoped full-text search within projectID.
	Search(ctx context.Context, tenantID, projectID uuid.UUID, opts SearchOptions) ([]SearchResult, error)
	// ListReferencesFrom returns outbound edges from noteID iff the note's
	// project belongs to tenantID. Server-side hard cap of 500.
	ListReferencesFrom(ctx context.Context, tenantID, noteID uuid.UUID) ([]Edge, error)
	// GetInProject returns the note iff it belongs to projectID within tenantID.
	// Returns ErrNoteNotFound if the note exists in the tenant but not in projectID.
	// Used by the MCP path which scopes by both tenant and project.
	GetInProject(ctx context.Context, tenantID, projectID, noteID uuid.UUID) (Note, error)
	// ListReferencesFromInProject returns outbound edges from fromNoteID iff the
	// note belongs to projectID within tenantID. Same semantics as GetInProject.
	ListReferencesFromInProject(ctx context.Context, tenantID, projectID, fromNoteID uuid.UUID) ([]Edge, error)
	// DeleteInProject deletes a note iff it belongs to projectID within tenantID.
	// Returns ErrNoteNotFound if the note does not exist OR if it belongs to a
	// different project within the tenant. Used by the Admin MCP delete_note
	// tool — never bypass projectID scoping (regression guard for HIGH #1
	// re-leak fixed in #62).
	DeleteInProject(ctx context.Context, tenantID, projectID, noteID uuid.UUID) error
	// LinkInProject creates an edge from fromID to toID iff BOTH endpoints
	// belong to projectID within tenantID. Returns ErrNoteSelfLink for
	// self-links and ErrNoteNotFound if either endpoint is missing or in a
	// different project. Used by the Admin MCP link_notes tool.
	LinkInProject(ctx context.Context, tenantID, projectID, fromID, toID uuid.UUID, relType string) (Edge, error)
	ListEdgesByProject(ctx context.Context, tenantID, projectID uuid.UUID) ([]Edge, error)
	// LinkBatch inserts multiple edges in one round-trip, skipping duplicates.
	LinkBatch(ctx context.Context, projectID uuid.UUID, fromIDs, toIDs []uuid.UUID, relType string) (int, error)
}

// MountNotes registers the /v1/projects/{pid}/notes and /v1/notes routes on
// r. The router must already have RequireSharedSecret + RequireTenant
// applied — handlers read the tenant via TenantFrom and assume it is set.
func MountNotes(r chi.Router, store NoteStore) {
	r.Get("/v1/projects/{pid}/notes", listNotes(store))
	r.Post("/v1/projects/{pid}/notes", createNote(store))
	r.Get("/v1/notes/{id}", getNote(store))
	r.Put("/v1/notes/{id}", updateNote(store))
	r.Delete("/v1/notes/{id}", deleteNote(store))
	r.Post("/v1/notes/{id}/links", createNoteLink(store))
	MountSearch(r, store)
	MountReferences(r, store)
	MountImport(r, store)
}

// parseNoteID parses the {id} URL param as a UUID and writes a 400 if it
// is malformed or the nil UUID. Returns ok=false to stop processing.
func parseNoteID(w http.ResponseWriter, r *http.Request) (uuid.UUID, bool) {
	id, err := uuid.Parse(chi.URLParam(r, "id"))
	if err != nil || id == uuid.Nil {
		RespondError(w, http.StatusBadRequest, "invalid note id", "invalid_request")
		return uuid.UUID{}, false
	}
	return id, true
}

// parseProjectIDFromPath parses {pid} URL param as a UUID.
func parseProjectIDFromPath(w http.ResponseWriter, r *http.Request) (uuid.UUID, bool) {
	id, err := uuid.Parse(chi.URLParam(r, "pid"))
	if err != nil || id == uuid.Nil {
		RespondError(w, http.StatusBadRequest, "invalid project id", "invalid_request")
		return uuid.UUID{}, false
	}
	return id, true
}

// respondNoteNotFoundOr500 maps a store error to 404 (ErrNoteNotFound) or 500.
func respondNoteNotFoundOr500(w http.ResponseWriter, err error, internalMsg string) {
	if errors.Is(err, ErrNoteNotFound) {
		RespondError(w, http.StatusNotFound, "note not found", "not_found")
		return
	}
	RespondError(w, http.StatusInternalServerError, internalMsg, "internal")
}

// validateText runs the standard "no nulls, valid UTF-8, within rune cap"
// check against a single field. Returns false (and writes 400) on failure.
func validateText(w http.ResponseWriter, value, fieldLabel string, maxRunes int) bool {
	if code, msg := validateTextPure(value, fieldLabel, maxRunes); code != "" {
		RespondError(w, http.StatusBadRequest, msg, code)
		return false
	}
	return true
}

// validateTextPure is the I/O-free core of validateText. Returns (errCode, errMsg)
// where errCode == "" indicates success. Used by transport-agnostic validators
// (e.g. MCP tool handlers) that cannot write to an http.ResponseWriter.
func validateTextPure(value, fieldLabel string, maxRunes int) (string, string) {
	if !utf8.ValidString(value) || strings.ContainsRune(value, '\x00') {
		return "invalid_request", fieldLabel + " contains invalid characters"
	}
	if utf8.RuneCountInString(value) > maxRunes {
		return "invalid_request", fieldLabel + " too long"
	}
	return "", ""
}

// validateAuthorFields enforces the shared author_type / author_id rules used
// by every Create entry point (HTTP create, raw-shape import, MCP add_note).
// Pure: no I/O, no ResponseWriter dependency. Returns ("", "") on success;
// otherwise (errCode, errMsg) suitable for either RespondError or an MCP
// error tool result.
//
// Rules:
//   - author_type runs validateTextPure (NUL / invalid UTF-8 / maxAuthorTypeLen
//     rune cap), PLUS rejects whitespace-only and any U+FFFD replacement
//     character (encoding/json silently substitutes U+FFFD for invalid UTF-8
//     bytes, which would otherwise slip past utf8.ValidString). Empty is
//     allowed — callers rely on the DB column default.
//   - author_id (when non-nil) runs validateTextPure with the maxAuthorIDLen
//     rune cap and rejects U+FFFD. Whitespace-only is permitted because
//     identity schemes from Bird are opaque and may legitimately contain
//     whitespace. Callers convert empty-string to nil before invoking this.
func validateAuthorFields(authorType string, authorID *string) (string, string) {
	if code, msg := validateTextPure(authorType, "author_type", maxAuthorTypeLen); code != "" {
		return code, msg
	}
	if authorType != "" && strings.TrimSpace(authorType) == "" {
		return "invalid_request", "author_type must not be blank"
	}
	if strings.ContainsRune(authorType, '�') {
		return "invalid_request", "author_type contains invalid characters"
	}
	if authorID != nil {
		if code, msg := validateTextPure(*authorID, "author_id", maxAuthorIDLen); code != "" {
			return code, msg
		}
		if strings.ContainsRune(*authorID, '�') {
			return "invalid_request", "author_id contains invalid characters"
		}
	}
	return "", ""
}

// validateNoteInput enforces the per-field caps shared by Create and Update.
// Body has no rune cap (only the 1 MiB request cap), but it must be valid
// UTF-8 with no NUL bytes.
func validateNoteInput(w http.ResponseWriter, in *NoteInput) bool {
	if in.Title == "" {
		RespondError(w, http.StatusBadRequest, "title is required", "invalid_request")
		return false
	}
	// Whitespace-only title is meaningless — reject it before the rune cap check.
	if strings.TrimSpace(in.Title) == "" {
		RespondError(w, http.StatusBadRequest, "title must not be blank", "invalid_request")
		return false
	}
	if !validateText(w, in.Title, "title", maxNoteTitleLen) {
		return false
	}
	if !utf8.ValidString(in.Body) || strings.ContainsRune(in.Body, '\x00') {
		RespondError(w, http.StatusBadRequest, "body contains invalid characters", "invalid_request")
		return false
	}
	if len(in.Body) > maxNoteBodyBytes {
		RespondError(w, http.StatusBadRequest, "body exceeds 921600 bytes", "invalid_request")
		return false
	}
	if in.Type != "" && !validateText(w, in.Type, "type", maxNoteTypeLen) {
		return false
	}
	// author_type / author_id share the transport-agnostic validateAuthorFields
	// rules (NUL / invalid UTF-8 / U+FFFD / rune-cap; whitespace-only on
	// author_type only). Same checks fire on the MCP add_note path.
	if code, msg := validateAuthorFields(in.AuthorType, in.AuthorID); code != "" {
		RespondError(w, http.StatusBadRequest, msg, code)
		return false
	}
	if len(in.Aliases) > maxNoteAliasCount {
		RespondError(w, http.StatusBadRequest, "too many aliases", "invalid_request")
		return false
	}
	seen := make(map[string]struct{}, len(in.Aliases))
	for _, a := range in.Aliases {
		if a == "" {
			RespondError(w, http.StatusBadRequest, "alias must not be empty", "invalid_request")
			return false
		}
		if _, dup := seen[a]; dup {
			RespondError(w, http.StatusBadRequest, "duplicate alias", "invalid_request")
			return false
		}
		seen[a] = struct{}{}
		if !validateText(w, a, "alias", maxNoteAliasLen) {
			return false
		}
	}
	return true
}

// normalizeNote ensures non-nil Aliases and Frontmatter so JSON emits [] / {}
// instead of null. Called by every handler that emits a Note on the wire.
func normalizeNote(n *Note) {
	if n.Aliases == nil {
		n.Aliases = []string{}
	}
	if n.Frontmatter == nil {
		n.Frontmatter = map[string]any{}
	}
}

// noteResponse renders a Note via JSON. Centralized so the wire shape is
// uniform across handlers.
func noteResponse(w http.ResponseWriter, status int, n Note) {
	normalizeNote(&n)
	RespondJSON(w, status, n)
}

// respondNoteNotFound responds with a 404 "not found" using the canonical
// notes-API code. Used for both notes and projects that don't belong to the
// tenant, keeping cross-tenant message uniformity.
func respondNoteNotFound(w http.ResponseWriter) {
	RespondError(w, http.StatusNotFound, "not found", "not_found")
}

// checkMaxBytesError checks whether err was caused by exceeding the
// MaxBytesReader limit and writes 413 if so. Returns true when handled.
func checkMaxBytesError(w http.ResponseWriter, err error) bool {
	var maxBytesErr *http.MaxBytesError
	if errors.As(err, &maxBytesErr) {
		RespondError(w, http.StatusRequestEntityTooLarge, "request body too large", "payload_too_large")
		return true
	}
	return false
}

// listNotesResponse is the wire shape for GET /v1/projects/{pid}/notes.
// Total and NextCursor are reserved for pagination (sauce-73q) and emitted
// as null (omitempty) until cursor pagination lands.
type listNotesResponse struct {
	Notes      []Note  `json:"notes"`
	Total      *int    `json:"total,omitempty"`
	NextCursor *string `json:"next_cursor,omitempty"`
}

// listNotes handles GET /v1/projects/{pid}/notes.
// Returns 404 when the project does not belong to the tenant — prevents
// cross-tenant enumeration via the empty-list oracle (sauce-dk3 critique #2).
// Hard cap of 500 results; cursor pagination is sauce-73q.
func listNotes(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectIDFromPath(w, r)
		if !ok {
			return
		}
		q := r.URL.Query()
		filterType := q.Get("type")
		filterAlias := q.Get("alias")
		// Validate query params to prevent garbage from reaching the store.
		if filterType != "" && !validateText(w, filterType, "type", maxNoteTypeLen) {
			return
		}
		if filterAlias != "" && !validateText(w, filterAlias, "alias", maxNoteAliasLen) {
			return
		}
		// Project-exists check: 404 if the project doesn't belong to this tenant.
		// Without this, a foreign-tenant project ID returns 200+[] — an existence oracle.
		exists, err := store.ProjectExistsForTenant(r.Context(), tenant, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "list failed", "internal")
			return
		}
		if !exists {
			respondNoteNotFound(w)
			return
		}
		filter := NoteFilter{
			Type:  filterType,
			Alias: filterAlias,
		}
		notes, err := store.ListByProject(r.Context(), tenant, pid, filter)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "list failed", "internal")
			return
		}
		if notes == nil {
			notes = []Note{}
		}
		// normalizeNote ensures each note's slice/map fields render as [] / {}.
		for i := range notes {
			normalizeNote(&notes[i])
		}
		RespondJSON(w, http.StatusOK, listNotesResponse{Notes: notes})
	}
}

// createNoteRequest is the typed JSON body for POST /v1/projects/{pid}/notes.
// Raw is mutually exclusive with the typed fields — handlers detect it and
// re-decode through the raw path.
type createNoteRequest struct {
	Type        string         `json:"type"`
	Title       string         `json:"title"`
	Body        string         `json:"body"`
	Aliases     []string       `json:"aliases"`
	Frontmatter map[string]any `json:"frontmatter"`
	AuthorType  string         `json:"author_type"`
	// AuthorID is plain string on the wire (not *string). Empty string ""
	// is the documented sentinel for "no id"; maps to NULL via NULLIF in SQL.
	AuthorID string `json:"author_id"`
}

// rawNoteRequest is the alternative shape: { "raw": "..." } where raw is
// markdown with optional YAML frontmatter.
type rawNoteRequest struct {
	Raw string `json:"raw"`
}

// isRawShape returns true if the JSON object's top-level keys are exactly
// {"raw"} and the raw value is a JSON string (not null). It does not consume
// the body — pass a fresh slice.
func isRawShape(b []byte) bool {
	var probe map[string]json.RawMessage
	if err := json.Unmarshal(b, &probe); err != nil {
		return false
	}
	rm, ok := probe["raw"]
	if !ok {
		return false
	}
	// Reject {"raw": null} — null is not a valid raw document.
	if len(rm) == 0 || rm[0] != '"' {
		return false
	}
	return true
}

// absoluteLocation builds the Location header value for a newly created
// resource. Uses X-Forwarded-Proto / X-Forwarded-Host when available (reverse
// proxy case), falling back to r.URL.Scheme + r.Host, and finally to a
// relative path when neither scheme nor host is available (httptest).
func absoluteLocation(r *http.Request, path string) string {
	scheme := r.Header.Get("X-Forwarded-Proto")
	if scheme == "" {
		scheme = r.URL.Scheme
	}
	host := r.Header.Get("X-Forwarded-Host")
	if host == "" {
		host = r.Host
	}
	if scheme != "" && host != "" {
		return scheme + "://" + host + path
	}
	return path
}

func createNote(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectIDFromPath(w, r)
		if !ok {
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, maxNoteRequestBytes)
		// Read the body so we can peek shape, then re-decode strictly.
		// Bounded by MaxBytesReader.
		buf, err := io.ReadAll(r.Body)
		if err != nil {
			if checkMaxBytesError(w, err) {
				return
			}
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		var in NoteInput
		in.ProjectID = pid
		if isRawShape(buf) {
			// Strict raw decode — disallow stray fields alongside "raw".
			var rawReq rawNoteRequest
			dec := json.NewDecoder(bytes.NewReader(buf))
			dec.DisallowUnknownFields()
			if err := dec.Decode(&rawReq); err != nil {
				RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
				return
			}
			fm, body, perr := frontmatter.Parse(rawReq.Raw)
			if perr != nil {
				RespondError(w, http.StatusBadRequest, "invalid frontmatter", "invalid_request")
				return
			}
			if fm.Title == "" {
				RespondError(w, http.StatusBadRequest, "title is required", "invalid_request")
				return
			}
			// Whitespace-only title from frontmatter is rejected the same as typed path.
			if strings.TrimSpace(fm.Title) == "" {
				RespondError(w, http.StatusBadRequest, "title must not be blank", "invalid_request")
				return
			}
			in.Title = fm.Title
			in.Type = fm.Type
			in.Aliases = fm.Aliases
			in.Body = body
			// Lift reserved author_* keys out of fm.Extra before assigning the
			// remainder to in.Frontmatter — these belong on dedicated columns,
			// not the JSONB grab-bag. Non-string YAML values (e.g. `author_type: 42`)
			// are rejected at the boundary rather than silently coerced. The
			// lifted values then flow through validateNoteInput just like the
			// typed-shape author fields, so over-length / NUL-byte content from
			// YAML is caught the same way.
			if v, ok := fm.Extra["author_type"]; ok {
				s, isString := v.(string)
				if !isString {
					RespondError(w, http.StatusBadRequest, "frontmatter author_type must be a string", "invalid_request")
					return
				}
				in.AuthorType = s
				delete(fm.Extra, "author_type")
			}
			if v, ok := fm.Extra["author_id"]; ok {
				s, isString := v.(string)
				if !isString {
					RespondError(w, http.StatusBadRequest, "frontmatter author_id must be a string", "invalid_request")
					return
				}
				// Empty-string sentinel maps to SQL NULL, matching the typed-path
				// handler — leave AuthorID nil rather than &"" .
				if s != "" {
					in.AuthorID = &s
				}
				delete(fm.Extra, "author_id")
			}
			if len(fm.Extra) > 0 {
				in.Frontmatter = fm.Extra
			}
		} else {
			var req createNoteRequest
			dec := json.NewDecoder(bytes.NewReader(buf))
			dec.DisallowUnknownFields()
			if err := dec.Decode(&req); err != nil {
				RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
				return
			}
			in.Type = req.Type
			in.Title = req.Title
			in.Body = req.Body
			in.Aliases = req.Aliases
			in.Frontmatter = req.Frontmatter
			in.AuthorType = req.AuthorType
			// Empty author_id is the documented sentinel for SQL NULL — the
			// store applies NULLIF($N, '') so this also produces NULL there,
			// but converting at the handler keeps the in-memory NoteInput
			// representation honest (nil == NULL).
			if req.AuthorID != "" {
				aid := req.AuthorID
				in.AuthorID = &aid
			}
		}
		if !validateNoteInput(w, &in) {
			return
		}
		n, err := store.Create(r.Context(), tenant, in)
		if err != nil {
			if errors.Is(err, ErrNoteNotFound) {
				// Cross-tenant or missing project — uniform 404 to avoid existence probes.
				respondNoteNotFound(w)
				return
			}
			RespondError(w, http.StatusInternalServerError, "create failed", "internal")
			return
		}
		notePath := "/v1/notes/" + n.ID.String()
		w.Header().Set("Location", absoluteLocation(r, notePath))
		noteResponse(w, http.StatusCreated, n)
	}
}

func getNote(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseNoteID(w, r)
		if !ok {
			return
		}
		n, err := store.Get(r.Context(), tenant, id)
		if err != nil {
			respondNoteNotFoundOr500(w, err, "get failed")
			return
		}
		w.Header().Set("ETag", fmt.Sprintf("\"%d\"", n.Version))
		noteResponse(w, http.StatusOK, n)
	}
}

// updateNoteRequest is the typed JSON body for PUT /v1/notes/{id}. It must
// NOT include a "raw" field — DisallowUnknownFields rejects raw on this
// shape, which is the documented contract: raw is create-only.
// Note: author_type and author_id are intentionally omitted. PUT rejects them
// with 400 (DisallowUnknownFields). Authorship is immutable post-create; delete
// and re-post if you must rewrite a note's author (and accept the new ID).
type updateNoteRequest struct {
	Type        string         `json:"type"`
	Title       string         `json:"title"`
	Body        string         `json:"body"`
	Aliases     []string       `json:"aliases"`
	Frontmatter map[string]any `json:"frontmatter"`
}

// parseIfMatch interprets the If-Match request header values and returns the
// version to use for the optimistic-concurrency check. The contract:
//
//	absent (nil/empty slice)  → (0, "", "")        — version bypass
//	"*"                       → (0, "", "")        — wildcard, version bypass
//	`"<positive int>"`        → (v, "", "")        — version check
//	present-but-empty ("")    → (0, code, msg)     — must not silently bypass
//	bare integer / no quotes  → (0, code, msg)
//	`W/"1"` (weak ETag)       → (0, code, msg)     — fails outer-quote check; Brain
//	                                                  emits only strong ETags
//	`"0"`                     → (0, code, msg)     — sentinel collision: version 0
//	                                                  is the in-process "no check"
//	                                                  marker; explicit "0" is rejected
//	                                                  to prevent silent bypass.
//
// On success errCode is "" and errMsg is "". On failure both are non-empty and
// the caller should write a 400 with them via RespondError.
func parseIfMatch(vals []string) (int64, string, string) {
	if len(vals) == 0 {
		return 0, "", "" // absent → version bypass
	}
	ifMatch := vals[0]
	if ifMatch == "" {
		return 0, "invalid_request", "If-Match header must not be empty"
	}
	if ifMatch == "*" {
		return 0, "", "" // wildcard → version bypass
	}
	if len(ifMatch) < 2 || ifMatch[0] != '"' || ifMatch[len(ifMatch)-1] != '"' {
		return 0, "invalid_request", "If-Match must be a quoted string"
	}
	inner := ifMatch[1 : len(ifMatch)-1]
	v, err := strconv.ParseInt(inner, 10, 64)
	if err != nil {
		return 0, "invalid_request", "If-Match must be a quoted string"
	}
	if v == 0 {
		return 0, "invalid_request", "If-Match version must be positive"
	}
	return v, "", ""
}

func updateNote(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseNoteID(w, r)
		if !ok {
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, maxNoteRequestBytes)
		buf, err := io.ReadAll(r.Body)
		if err != nil {
			if checkMaxBytesError(w, err) {
				return
			}
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		var req updateNoteRequest
		dec := json.NewDecoder(bytes.NewReader(buf))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&req); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		// Scrub reserved author_* keys from the inbound frontmatter. PUT does
		// not accept author_type / author_id as top-level fields (they're
		// create-only), so smuggling them via the JSONB blob would defeat the
		// immutability guard. Reject the request rather than silently strip.
		if req.Frontmatter != nil {
			if _, hasType := req.Frontmatter["author_type"]; hasType {
				RespondError(w, http.StatusBadRequest, "frontmatter author_type is reserved on PUT", "invalid_request")
				return
			}
			if _, hasID := req.Frontmatter["author_id"]; hasID {
				RespondError(w, http.StatusBadRequest, "frontmatter author_id is reserved on PUT", "invalid_request")
				return
			}
		}
		in := NoteInput{
			Type:        req.Type,
			Title:       req.Title,
			Body:        req.Body,
			Aliases:     req.Aliases,
			Frontmatter: req.Frontmatter,
		}
		// If-Match header: absent or "*" → version bypass (in.Version stays 0).
		// Quoted positive integer (e.g. "42") → version check. Anything else (bare
		// integer, weak ETag, zero, present-but-empty) → 400.
		v, errCode, errMsg := parseIfMatch(r.Header.Values("If-Match"))
		if errCode != "" {
			RespondError(w, http.StatusBadRequest, errMsg, errCode)
			return
		}
		in.Version = v
		// PUT is full-replace: if type is omitted, caller must have sent a valid
		// title and body. Validation rejects empty type at the handler layer.
		// We apply the default so the DB receives a valid value.
		if in.Type == "" {
			in.Type = DefaultNoteType
		}
		if !validateNoteInput(w, &in) {
			return
		}
		n, err := store.Update(r.Context(), tenant, id, in)
		if err != nil {
			if errors.Is(err, ErrVersionConflict) {
				RespondError(w, http.StatusPreconditionFailed, "version conflict", "version_conflict")
				return
			}
			respondNoteNotFoundOr500(w, err, "update failed")
			return
		}
		w.Header().Set("ETag", fmt.Sprintf("\"%d\"", n.Version))
		noteResponse(w, http.StatusOK, n)
	}
}

func deleteNote(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseNoteID(w, r)
		if !ok {
			return
		}
		if err := store.Delete(r.Context(), tenant, id); err != nil {
			respondNoteNotFoundOr500(w, err, "delete failed")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

type linkNoteRequest struct {
	ToNote string `json:"to_note"`
}

func createNoteLink(store NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		fromID, ok := parseNoteID(w, r)
		if !ok {
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, maxNoteRequestBytes)
		buf, err := io.ReadAll(r.Body)
		if err != nil {
			if checkMaxBytesError(w, err) {
				return
			}
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		var req linkNoteRequest
		dec := json.NewDecoder(bytes.NewReader(buf))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&req); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		toID, err := uuid.Parse(req.ToNote)
		if err != nil || toID == uuid.Nil {
			RespondError(w, http.StatusBadRequest, "invalid to_note", "invalid_request")
			return
		}
		if fromID == toID {
			RespondError(w, http.StatusBadRequest, "note cannot link to itself", "invalid_request")
			return
		}
		edge, err := store.Link(r.Context(), tenant, fromID, toID, defaultEdgeRelType)
		if err != nil {
			switch {
			case errors.Is(err, ErrNoteSelfLink):
				RespondError(w, http.StatusBadRequest, "note cannot link to itself", "invalid_request")
			case errors.Is(err, ErrNoteNotFound):
				RespondError(w, http.StatusNotFound, "note not found", "not_found")
			case errors.Is(err, ErrEdgeAlreadyExists):
				RespondError(w, http.StatusConflict, "edge already exists", "conflict")
			default:
				RespondError(w, http.StatusInternalServerError, "link failed", "internal")
			}
			return
		}
		RespondJSON(w, http.StatusCreated, edge)
	}
}
