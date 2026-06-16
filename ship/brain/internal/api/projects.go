package api

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
)

// maxProjectNameLen is the inclusive upper bound for the project name field.
// This is a pure application-layer cap — the DB column is TEXT (no width
// constraint) — chosen to keep names human-readable and URL-safe without
// relying on a DB error for enforcement.
const maxProjectNameLen = 255

// maxProjectDescLen is the inclusive upper bound for the project description
// field. Enforced at the application layer; the DB column is TEXT with no
// width constraint.
const maxProjectDescLen = 4096

// Project is the API-shaped projection of a row in the projects table.
// TenantID is emitted on the wire so Bird can correlate projects across
// tenants (see sauce-fxss ADR — reverses the prior opaque-handle pattern).
type Project struct {
	ID          uuid.UUID `json:"id"`
	TenantID    uuid.UUID `json:"tenant_id"`
	Name        string    `json:"name"`
	Description string    `json:"description"`
	UseCase     string    `json:"use_case"`
	CreatedAt   time.Time `json:"created_at"`
	UpdatedAt   time.Time `json:"updated_at"`
}

// ErrProjectNotFound is returned when a row is missing OR belongs to a
// different tenant. The handler layer translates it to 404 — never 403 — so
// existence cannot be probed across tenants.
var ErrProjectNotFound = errors.New("project not found")

// ErrServerNotConfigured is returned by UpdateMCPServer when a description-only
// PATCH targets a server that has never been configured (no mcp_servers row).
// The handler layer translates this to 422 — the server must have active set
// before a description can be applied.
var ErrServerNotConfigured = errors.New("server not configured")

// ErrProjectNameTaken is returned when a Create or Update would violate the
// case-insensitive unique-name constraint. Translated to 409 Conflict with
// code "conflict" by createProject / patchProject — matches the notes-link
// 409 envelope at notes.go:889.
var ErrProjectNameTaken = errors.New("project name already taken")

// ProjectUpdate carries the optional fields for a PATCH /v1/projects/{id}
// request. A nil pointer means the field was absent from the JSON body and
// should be left unchanged.
type ProjectUpdate struct {
	Name        *string
	Description *string
	UseCase     *string
}

// ProjectStore is the persistence contract used by the projects HTTP handlers.
// All methods scope by tenant: a cross-tenant lookup MUST return
// ErrProjectNotFound, not a 403.
type ProjectStore interface {
	Create(ctx context.Context, tenantID uuid.UUID, name, description, useCase string) (Project, error)
	Get(ctx context.Context, tenantID, id uuid.UUID) (Project, error)
	List(ctx context.Context, tenantID uuid.UUID) ([]Project, error)
	Delete(ctx context.Context, tenantID, id uuid.UUID) error
	Update(ctx context.Context, tenantID, id uuid.UUID, in ProjectUpdate) (Project, error)
}

// MountProjects registers the /v1/projects routes on r. The provided router
// must already have RequireSharedSecret + RequireTenant applied — handlers
// read the tenant via TenantFrom and assume it is present.
func MountProjects(r chi.Router, store ProjectStore) {
	r.Get("/v1/projects", listProjects(store))
	r.Post("/v1/projects", createProject(store))
	r.Get("/v1/projects/{id}", getProject(store))
	r.Delete("/v1/projects/{id}", deleteProject(store))
	r.Patch("/v1/projects/{id}", patchProject(store))
}

type createProjectRequest struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	UseCase     string `json:"use_case"`
}

// requireTenant resolves the tenant from context and writes a 400 if absent.
// Returns ok=false when the caller should stop processing.
func requireTenant(w http.ResponseWriter, r *http.Request) (uuid.UUID, bool) {
	tenant, ok := TenantFrom(r.Context())
	if !ok {
		RespondError(w, http.StatusBadRequest, "missing tenant", "invalid_request")
		return uuid.UUID{}, false
	}
	return tenant, true
}

// parseProjectID parses the {id} URL param as a UUID and writes a 400 if it
// is malformed. Returns ok=false when the caller should stop processing.
func parseProjectID(w http.ResponseWriter, r *http.Request) (uuid.UUID, bool) {
	return parseProjectIDParam(w, r, "id")
}

// parseProjectIDParam is parseProjectID for routes whose URL param is named
// something other than "id" (e.g. "pid" on nested mcp-servers / mcp-logs
// routes). The 400 error code/message is identical so clients see the same
// envelope regardless of param name.
func parseProjectIDParam(w http.ResponseWriter, r *http.Request, paramName string) (uuid.UUID, bool) {
	id, err := uuid.Parse(chi.URLParam(r, paramName))
	if err != nil {
		RespondError(w, http.StatusBadRequest, "invalid project id", "invalid_request")
		return uuid.UUID{}, false
	}
	return id, true
}

// respondNotFoundOr500 maps a store error to either a 404 (ErrProjectNotFound)
// or a generic 500. Centralised so every handler maps errors identically and
// no internal detail leaks into the response.
func respondNotFoundOr500(w http.ResponseWriter, err error, internalMsg string) {
	if errors.Is(err, ErrProjectNotFound) {
		RespondError(w, http.StatusNotFound, "project not found", "not_found")
		return
	}
	slog.Error(internalMsg, "err", err)
	RespondError(w, http.StatusInternalServerError, internalMsg, "internal")
}

func listProjects(store ProjectStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		projects, err := store.List(r.Context(), tenant)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "list failed", "internal")
			return
		}
		if projects == nil {
			projects = []Project{}
		}
		RespondJSON(w, http.StatusOK, map[string]any{"projects": projects})
	}
}

func createProject(store ProjectStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		// Cap the request body before decoding to prevent memory exhaustion
		// from oversized payloads. 64 KiB is generous for a name + description.
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		var req createProjectRequest
		dec := json.NewDecoder(r.Body)
		dec.DisallowUnknownFields()
		if err := dec.Decode(&req); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		// Trim leading/trailing whitespace from the name before validation so
		// that "   " is rejected as blank and "  hello  " is persisted as
		// "hello" — matching patchProject's behaviour.
		req.Name = strings.TrimSpace(req.Name)
		if req.Name == "" {
			RespondError(w, http.StatusBadRequest, "name is required", "invalid_request")
			return
		}
		req.Description = strings.TrimSpace(req.Description)
		req.UseCase = strings.TrimSpace(req.UseCase)
		if !validateText(w, req.Name, "name", maxProjectNameLen) {
			return
		}
		if !validateText(w, req.Description, "description", maxProjectDescLen) {
			return
		}
		if !validateText(w, req.UseCase, "use_case", maxProjectDescLen) {
			return
		}
		p, err := store.Create(r.Context(), tenant, req.Name, req.Description, req.UseCase)
		if err != nil {
			if errors.Is(err, ErrProjectNameTaken) {
				RespondError(w, http.StatusConflict, "project name already taken", "conflict")
				return
			}
			RespondError(w, http.StatusInternalServerError, "create failed", "internal")
			return
		}
		w.Header().Set("Location", "/v1/projects/"+p.ID.String())
		RespondJSON(w, http.StatusCreated, p)
	}
}

func getProject(store ProjectStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseProjectID(w, r)
		if !ok {
			return
		}
		p, err := store.Get(r.Context(), tenant, id)
		if err != nil {
			respondNotFoundOr500(w, err, "get failed")
			return
		}
		RespondJSON(w, http.StatusOK, p)
	}
}

func deleteProject(store ProjectStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseProjectID(w, r)
		if !ok {
			return
		}
		if err := store.Delete(r.Context(), tenant, id); err != nil {
			respondNotFoundOr500(w, err, "delete failed")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

type patchProjectRequest struct {
	Name        *string `json:"name"`
	Description *string `json:"description"`
	UseCase     *string `json:"use_case"`
}

func patchProject(store ProjectStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// TODO: projects have no If-Match protection (last-write-wins).
		// Add a version column + ETag/If-Match when concurrent project editing becomes a use-case.
		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		id, ok := parseProjectID(w, r)
		if !ok {
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 64*1024)
		var req patchProjectRequest
		dec := json.NewDecoder(r.Body)
		dec.DisallowUnknownFields()
		// JSON null on name or description is treated as field absent (same as omission);
		// empty string clears description; name cannot be cleared (blank is rejected).
		if err := dec.Decode(&req); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		if req.Name == nil && req.Description == nil && req.UseCase == nil {
			RespondError(w, http.StatusBadRequest, "at least one field required", "invalid_request")
			return
		}
		if req.Name != nil {
			trimmed := strings.TrimSpace(*req.Name)
			if trimmed == "" {
				RespondError(w, http.StatusBadRequest, "name must not be blank", "invalid_request")
				return
			}
			if !validateText(w, trimmed, "name", maxProjectNameLen) {
				return
			}
			req.Name = &trimmed
		}
		if req.Description != nil {
			// Trim for consistency with the name-trim behaviour above. Unlike
			// name, an empty string after trim is valid — it clears the
			// description.
			trimmedDesc := strings.TrimSpace(*req.Description)
			if !validateText(w, trimmedDesc, "description", maxProjectDescLen) {
				return
			}
			req.Description = &trimmedDesc
		}
		if req.UseCase != nil {
			trimmedUC := strings.TrimSpace(*req.UseCase)
			if !validateText(w, trimmedUC, "use_case", maxProjectDescLen) {
				return
			}
			req.UseCase = &trimmedUC
		}
		in := ProjectUpdate(req)
		p, err := store.Update(r.Context(), tenant, id, in)
		if err != nil {
			if errors.Is(err, ErrProjectNameTaken) {
				RespondError(w, http.StatusConflict, "project name already taken", "conflict")
				return
			}
			respondNotFoundOr500(w, err, "update failed")
			return
		}
		RespondJSON(w, http.StatusOK, p)
	}
}
