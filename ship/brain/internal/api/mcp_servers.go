package api

// mcp_servers.go — HTTP endpoints for MCP server configuration.
//
//   GET   /v1/projects/{pid}/mcp-servers              — list both servers
//   PATCH /v1/projects/{pid}/mcp-servers/{server_id}  — partial update

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
)

// MCPServerEntry is the response shape for a single server in the
// GET /v1/projects/{pid}/mcp-servers response. UpdatedAt is a pointer so
// synthesised defaults (no DB row yet) serialise as null rather than a
// misleading fresh timestamp.
type MCPServerEntry struct {
	TenantID    uuid.UUID  `json:"tenant_id"`
	ServerID    string     `json:"server_id"`
	Active      bool       `json:"active"`
	Description *string    `json:"description"`
	UpdatedAt   *time.Time `json:"updated_at"`
}

// MCPServerDetail is the response shape returned by the PATCH endpoint.
// UpdatedAt is a pointer so a zero/unset timestamp serialises as null on the
// wire rather than the misleading zero-time string "0001-01-01T00:00:00Z".
// The client already knows the project from the URL, so there is no
// ProjectID field.
//
// Intentional duplication: MCPServerDetail carries the same wire fields as
// MCPServerEntry. They are kept as separate types so each endpoint's response
// shape can evolve independently — the list endpoint may later include
// additional summary fields (e.g. call counts) while the PATCH endpoint
// returns the canonical post-write state. Merging them into one type would
// couple those evolutions.
type MCPServerDetail struct {
	TenantID    uuid.UUID  `json:"tenant_id"`
	ServerID    string     `json:"server_id"`
	Active      bool       `json:"active"`
	Description *string    `json:"description"`
	UpdatedAt   *time.Time `json:"updated_at"`
}

// MCPServerPatch carries the decoded PATCH body fields. The *Set flags
// indicate which fields were explicitly present in the request body so the
// handler / store can distinguish "absent" from "explicitly set to zero".
//
// *Set is true when the corresponding field was explicitly provided in the JSON body.
type MCPServerPatch struct {
	ActiveSet bool
	Active    bool

	DescSet bool
	Desc    *string
}

// MountMCPServers registers the GET and PATCH routes for MCP server
// configuration on r. The router must already have RequireSharedSecret +
// RequireTenant applied.
func MountMCPServers(r chi.Router, store MCPServerStore, notes NoteStore) {
	r.Get("/v1/projects/{pid}/mcp-servers", listMCPServersHandler(store, notes))
	r.Patch("/v1/projects/{pid}/mcp-servers/{server_id}", patchMCPServerHandler(store, notes))
}

// listMCPServersHandler returns both MCP server entries for a project,
// synthesising defaults for any missing rows.
func listMCPServersHandler(store MCPServerStore, notes NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, pid, ok := mcpServersPreFlight(w, r, notes)
		if !ok {
			return
		}

		servers, err := store.ListMCPServers(r.Context(), pid, tenant)
		if err != nil {
			// Defense-in-depth: the DB store re-checks tenant ownership and
			// returns ErrProjectNotFound on a stale pre-flight.
			if errors.Is(err, ErrProjectNotFound) {
				slog.Warn("mcp_servers list: store rejected after preflight passed",
					"tenant_id", tenant,
					"project_id", pid,
					"err", err)
			}
			respondNotFoundOr500(w, err, "list failed")
			return
		}
		RespondJSON(w, http.StatusOK, map[string]any{"servers": servers})
	}
}

// mcpServerPatchMaxBodyBytes caps the PATCH body. Two small string fields
// fit comfortably in 64 KiB; oversized payloads are rejected before decode.
const mcpServerPatchMaxBodyBytes = 64 * 1024

// mcpServersPreFlight extracts tenant from context, parses project ID from URL
// params, and checks that the project exists for the tenant. Returns ok=false
// (and writes the HTTP error) when preflight fails. This is a defense-in-depth
// check to prevent cross-tenant leaks in store operations.
func mcpServersPreFlight(w http.ResponseWriter, r *http.Request, notes NoteStore) (tenantID uuid.UUID, pid uuid.UUID, ok bool) {
	tenantID, ok = requireTenant(w, r)
	if !ok {
		return uuid.UUID{}, uuid.UUID{}, false
	}
	pid, ok = parseProjectIDParam(w, r, "pid")
	if !ok {
		return uuid.UUID{}, uuid.UUID{}, false
	}

	if !requireProjectExists(w, r, notes, tenantID, pid) {
		return uuid.UUID{}, uuid.UUID{}, false
	}
	return tenantID, pid, true
}

// patchMCPServerHandler partially updates a single mcp_servers row. The patch
// is decoded into a raw map first so absent vs. explicit-null can be
// distinguished — encoding/json's DisallowUnknownFields only operates on
// structs, so unknown-field rejection is enforced manually below.
func patchMCPServerHandler(store MCPServerStore, notes NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tenant, pid, ok := mcpServersPreFlight(w, r, notes)
		if !ok {
			return
		}

		serverID := chi.URLParam(r, "server_id")
		if !slices.Contains(MCPServerIDs, serverID) {
			RespondError(w, http.StatusBadRequest, "invalid server_id", "invalid_request")
			return
		}

		patch, ok := decodeMCPServerPatch(w, r)
		if !ok {
			return
		}

		detail, err := store.UpdateMCPServer(r.Context(), pid, serverID, tenant, patch)
		if err != nil {
			if errors.Is(err, ErrServerNotConfigured) {
				RespondError(w, http.StatusUnprocessableEntity, "server has not been configured; include active to configure it", "not_configured")
				return
			}
			respondNotFoundOr500(w, err, "update failed")
			return
		}
		if detail.ServerID != serverID {
			slog.Error("mcp_servers patch: RETURNING row server_id mismatch",
				"want", serverID, "got", detail.ServerID)
			RespondError(w, http.StatusInternalServerError, "internal error", "internal")
			return
		}
		RespondJSON(w, http.StatusOK, detail)
	}
}

// decodeMCPServerPatch reads and validates the PATCH body for the
// mcp-servers endpoint. Returns ok=false (and writes the HTTP error) when
// the body is malformed, contains an unknown field, is empty, the description
// is an empty string, or the description exceeds maxProjectDescLen.
func decodeMCPServerPatch(w http.ResponseWriter, r *http.Request) (MCPServerPatch, bool) {
	r.Body = http.MaxBytesReader(w, r.Body, mcpServerPatchMaxBodyBytes)
	var raw map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&raw); err != nil {
		RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
		return MCPServerPatch{}, false
	}

	// Reject unknown fields manually — DisallowUnknownFields only works on
	// structs, and we decode into a raw map to detect explicit-null.
	for k := range raw {
		if k != "active" && k != "description" {
			RespondError(w, http.StatusBadRequest, "unknown field in request body", "invalid_request")
			return MCPServerPatch{}, false
		}
	}

	var patch MCPServerPatch
	if rawActive, ok := raw["active"]; ok {
		var active bool
		if err := json.Unmarshal(rawActive, &active); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid active value", "invalid_request")
			return MCPServerPatch{}, false
		}
		patch.ActiveSet = true
		patch.Active = active
	}
	if rawDesc, ok := raw["description"]; ok {
		// null → nil *string (clear); string → *string.
		var desc *string
		if err := json.Unmarshal(rawDesc, &desc); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid description value", "invalid_request")
			return MCPServerPatch{}, false
		}
		if desc != nil {
			if strings.TrimSpace(*desc) == "" {
				RespondError(w, http.StatusBadRequest, "description must not be empty string", "invalid_request")
				return MCPServerPatch{}, false
			}
			if !validateText(w, *desc, "description", maxProjectDescLen) {
				return MCPServerPatch{}, false
			}
		}
		patch.DescSet = true
		patch.Desc = desc
	}

	// Reject an empty body (i.e. `{}`): callers must set at least one field.
	// This is intentional — an empty PATCH is almost certainly a bug in the
	// caller. To verify the current state without mutating anything, use GET
	// on the parent collection endpoint instead.
	if !patch.ActiveSet && !patch.DescSet {
		RespondError(w, http.StatusBadRequest, "at least one field must be provided", "invalid_request")
		return MCPServerPatch{}, false
	}
	return patch, true
}
