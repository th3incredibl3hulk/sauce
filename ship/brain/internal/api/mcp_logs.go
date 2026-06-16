package api

// mcp_logs.go — MCP call-log read endpoints.
//
//   GET /v1/projects/{id}/mcp-logs              — paginated reverse-chron list
//   GET /v1/projects/{id}/mcp-logs/{log_id}     — single-row detail
//
// Tenant scoping is enforced by the underlying store via JOIN through projects;
// any cross-tenant lookup returns ErrMCPLogNotFound, which this handler maps
// to 404 (never 403) so existence cannot be probed across tenants.

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
)

// ErrMCPLogNotFound is returned when an mcp_call_log row is missing or
// belongs to a different project / tenant. The handler layer maps this to
// 404 — never 403 — so existence cannot be probed across projects.
var ErrMCPLogNotFound = errors.New("mcp log not found")

// MCPLogListOpts is the keyset-pagination input for ListMCPCallLog.
//
// Limit is clamped at the handler layer (default 50, max 100). The store
// honours whatever value it receives; SQL always applies LIMIT.
//
// Before, when non-nil, is the id of the last (oldest) row seen on the
// previous page. The store looks up that row's created_at via primary
// key to construct the keyset predicate
// `(created_at, id) < (cursor_ts, cursor_id)`.
//
// An unknown / cross-project / cross-tenant Before yields an empty page
// with a nil cursor — never an error and never a 400 — so a caller cannot
// derive a row's existence by passing its id as a cursor.
type MCPLogListOpts struct {
	Limit  int
	Before *uuid.UUID
}

// MCPCallLogEntry is the list-row shape of an mcp_call_log row. Output
// is intentionally absent from list rows — at limit=100 the cumulative
// output bytes can hit 400 KiB, which is wasteful for a list view. The
// full output column is present only in MCPCallLogDetail (the single-row
// detail endpoint). Use OutputSize to decide whether to fetch the detail.
//
// HasError is `error IS NOT NULL AND error != ”` — empty strings are
// treated as success.
//
// Principal and DurationMS are pointers so SQL NULL distinguishes from
// the zero value.
type MCPCallLogEntry struct {
	ID         uuid.UUID       `json:"id"`
	ProjectID  uuid.UUID       `json:"project_id"`
	TenantID   uuid.UUID       `json:"tenant_id"`
	ServerID   string          `json:"server_id"`
	ToolName   string          `json:"tool_name"`
	Principal  *string         `json:"principal"`
	DurationMS *int            `json:"duration_ms"`
	Input      json.RawMessage `json:"input"`
	OutputSize int             `json:"output_size"`
	HasError   bool            `json:"has_error"`
	CreatedAt  time.Time       `json:"created_at"`
}

// MCPCallLogDetail extends MCPCallLogEntry with the full Output JSONB and
// the Error column text. Output is nil when the column is SQL NULL;
// Error is *string so SQL NULL distinguishes from "".
type MCPCallLogDetail struct {
	MCPCallLogEntry
	Output json.RawMessage `json:"output"`
	Error  *string         `json:"error"`
}

// MCPLogReader is the read-side persistence contract for the mcp_call_log
// list/detail endpoints. The write-side contract is MCPCallLogStore.
type MCPLogReader interface {
	// ListMCPCallLog returns up to opts.Limit rows for projectID within
	// tenantID, ordered by created_at DESC, id DESC. The pointer return
	// is the next-page cursor (id of the oldest row in the slice) or nil
	// when fewer than opts.Limit rows remain.
	ListMCPCallLog(ctx context.Context, projectID, tenantID uuid.UUID, opts MCPLogListOpts) ([]MCPCallLogEntry, *uuid.UUID, error)
	// GetMCPCallLog returns the full row for id iff it belongs to
	// projectID within tenantID. ErrMCPLogNotFound on miss / cross-project
	// / cross-tenant.
	GetMCPCallLog(ctx context.Context, id, projectID, tenantID uuid.UUID) (MCPCallLogDetail, error)
}

// Defaults / clamps for the list endpoint.
const (
	mcpLogsDefaultLimit = 50
	mcpLogsMaxLimit     = 100
)

// mcpLogsHandlerTimeout applies to both the list and detail handlers. 10 s is
// generous for indexed reads but prevents a slow replica from holding a
// goroutine forever.
const mcpLogsHandlerTimeout = 10 * time.Second

// listMCPLogsResponse is the wire shape for GET /v1/projects/{id}/mcp-logs.
type listMCPLogsResponse struct {
	Logs       []MCPCallLogEntry `json:"logs"`
	NextCursor *uuid.UUID        `json:"next_cursor"`
}

// MountMCPLogs registers the /v1/projects/{id}/mcp-logs routes. The provided
// router must already have RequireSharedSecret + RequireTenant applied —
// handlers read the tenant via TenantFrom and assume it is present.
//
// notes is used for the cross-tenant pre-flight on the list endpoint:
// listMCPLogs calls ProjectExistsForTenant before consulting the reader so
// unknown / cross-tenant projects 404 instead of returning an empty 200
// (the production reader's JOIN through projects yields zero rows in that
// case, which would otherwise mask the access violation). This mirrors
// MountExploreMCP.
func MountMCPLogs(r chi.Router, reader MCPLogReader, notes NoteStore) {
	r.Get("/v1/projects/{id}/mcp-logs", listMCPLogs(reader, notes))
	r.Get("/v1/projects/{id}/mcp-logs/{log_id}", getMCPLog(reader))
}

func listMCPLogs(reader MCPLogReader, notes NoteStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")

		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectID(w, r)
		if !ok {
			return
		}

		// Cross-tenant pre-flight: must run before any reader work so an
		// unknown / cross-tenant project 404s rather than 200-with-empty-rows.
		// Mirrors mcp_explore.go.
		if !requireProjectExists(w, r, notes, tenant, pid) {
			return
		}

		// limit: missing -> default; non-int / <1 / empty value -> 400; >max -> clamp.
		// Note: Query().Has distinguishes ?limit= (empty value, 400) from a
		// missing key (default). Get("limit") collapses both to "".
		limit := mcpLogsDefaultLimit
		if r.URL.Query().Has("limit") {
			raw := r.URL.Query().Get("limit")
			n, err := strconv.Atoi(raw)
			if err != nil || n < 1 {
				RespondError(w, http.StatusBadRequest, "invalid limit", "invalid_limit")
				return
			}
			if n > mcpLogsMaxLimit {
				n = mcpLogsMaxLimit
			}
			limit = n
		}

		// before: missing -> nil; not a UUID -> 400.
		var before *uuid.UUID
		if raw := r.URL.Query().Get("before"); raw != "" {
			cur, err := uuid.Parse(raw)
			if err != nil {
				RespondError(w, http.StatusBadRequest, "invalid cursor", "invalid_cursor")
				return
			}
			before = &cur
		}

		ctx, cancel := context.WithTimeout(r.Context(), mcpLogsHandlerTimeout)
		defer cancel()

		rows, next, err := reader.ListMCPCallLog(ctx, pid, tenant, MCPLogListOpts{Limit: limit, Before: before})
		if err != nil {
			if errors.Is(err, ErrProjectNotFound) || errors.Is(err, ErrMCPLogNotFound) {
				RespondError(w, http.StatusNotFound, "project not found", "not_found")
				return
			}
			RespondError(w, http.StatusInternalServerError, "list failed", "internal")
			return
		}
		if rows == nil {
			rows = []MCPCallLogEntry{}
		}
		RespondJSON(w, http.StatusOK, listMCPLogsResponse{
			Logs:       rows,
			NextCursor: next,
		})
	}
}

func getMCPLog(reader MCPLogReader) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")

		tenant, ok := requireTenant(w, r)
		if !ok {
			return
		}
		pid, ok := parseProjectID(w, r)
		if !ok {
			return
		}
		logID, err := uuid.Parse(chi.URLParam(r, "log_id"))
		if err != nil {
			RespondError(w, http.StatusBadRequest, "invalid log id", "invalid_log_id")
			return
		}

		ctx, cancel := context.WithTimeout(r.Context(), mcpLogsHandlerTimeout)
		defer cancel()

		detail, err := reader.GetMCPCallLog(ctx, logID, pid, tenant)
		if err != nil {
			// GetMCPCallLog JOINs through projects, so a missing project and a
			// missing log row both return ErrMCPLogNotFound. The ErrProjectNotFound
			// branch is unreachable here and has been removed to avoid dead code.
			if errors.Is(err, ErrMCPLogNotFound) {
				RespondError(w, http.StatusNotFound, "mcp log not found", "not_found")
				return
			}
			RespondError(w, http.StatusInternalServerError, "get failed", "internal")
			return
		}
		RespondJSON(w, http.StatusOK, detail)
	}
}
