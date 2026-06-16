package api

// mcp_explore.go — MCP Explore server handler (sauce-2fm).
//
// The active-gate and cross-tenant checks run as plain HTTP pre-flight before
// the mcp-go handler sees the request, so RespondError can write a correct
// HTTP envelope rather than embedding security failures inside JSON-RPC.
//
// Per-tool call-log wrapping is factored via wrapWithCallLog so sauce-qll
// (Admin MCP) can reuse it with a different serverID.

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/mark3labs/mcp-go/mcp"
	mcpserver "github.com/mark3labs/mcp-go/server"
)

// MCPServerIDExplore is the server_id value used in mcp_servers and
// mcp_call_log for the read-only Explore MCP. sauce-qll will introduce a
// matching MCPServerIDAdmin constant.
const MCPServerIDExplore = "explore"

// MCPServerIDs is the canonical ordered list of MCP server identifiers.
// Add new server IDs here; handler allowlist and DB synthesis both reference this slice.
//
// WARNING: do not mutate this slice after init — it is used as a security
// allowlist in patchMCPServerHandler. Append-only additions should go through
// a code review that also updates the DB CHECK constraint in migrations.
var MCPServerIDs = []string{MCPServerIDExplore, MCPServerIDAdmin}

// -----------------------------------------------------------------------
// Interfaces
// -----------------------------------------------------------------------

// MCPServerStore checks whether an MCP server is enabled for a project, and
// exposes the configuration endpoints (list + update).
type MCPServerStore interface {
	// IsMCPServerActive returns true iff there is an active=true row in
	// mcp_servers for (projectID, serverID) and the project belongs to tenantID.
	// Defense-in-depth: even when the handler has already verified tenant
	// ownership via ProjectExistsForTenant, this query joins through projects so
	// a stale or bypassed pre-flight cannot reach rows for a different tenant.
	IsMCPServerActive(ctx context.Context, projectID uuid.UUID, serverID string, tenantID uuid.UUID) (bool, error)

	// ListMCPServers returns configuration for both MCP servers ("explore" and
	// "admin") for the given project. Missing rows are synthesised with
	// defaults (active=false, description=nil). Returns ErrProjectNotFound
	// when the project does not belong to tenantID.
	ListMCPServers(ctx context.Context, projectID, tenantID uuid.UUID) ([]MCPServerEntry, error)

	// UpdateMCPServer upserts a single mcp_servers row, applying only the
	// fields that were explicitly present in the PATCH body (tracked by
	// MCPServerPatch flags). Returns ErrProjectNotFound when the project does
	// not belong to tenantID.
	UpdateMCPServer(ctx context.Context, projectID uuid.UUID, serverID string, tenantID uuid.UUID, patch MCPServerPatch) (MCPServerDetail, error)
}

// MCPCallLogStore persists one row per tool invocation.
type MCPCallLogStore interface {
	WriteMCPCallLog(ctx context.Context, row MCPCallLogRow) error
}

// MCPCallLogRow is the write shape for mcp_call_log.
// Input/Output are JSONB — callers pass any JSON-serialisable value.
type MCPCallLogRow struct {
	ProjectID  uuid.UUID
	ServerID   string
	ToolName   string
	Input      any
	Output     any
	Error      string
	Principal  string
	DurationMS int
}

// -----------------------------------------------------------------------
// Mount
// -----------------------------------------------------------------------

// MountExploreMCP registers the POST /mcp/explore/{pid} route (and GET/DELETE
// for the streamable-HTTP transport) on r. The router must already have
// RequireSharedSecret + RequireTenant applied.
func MountExploreMCP(r chi.Router, notes NoteStore, servers MCPServerStore, callLog MCPCallLogStore) {
	h := exploreHandler(notes, servers, callLog)
	// Streamable-HTTP transport uses POST for tool calls, GET for SSE listen,
	// DELETE for session teardown. Register all three under the same path.
	r.Post("/mcp/explore/{pid}", h)
	r.Get("/mcp/explore/{pid}", h)
	r.Delete("/mcp/explore/{pid}", h)
}

// -----------------------------------------------------------------------
// Handler
// -----------------------------------------------------------------------

// mcpExploreMaxBodyBytes is the hard cap applied to every POST body before
// mcp-go reads it. mcp-go calls io.ReadAll(r.Body) with no internal cap, so
// an unbounded POST would tie up the goroutine until the client stops sending.
// JSON-RPC tool calls (cursor + q + type args) are at most a few KB; 64 KiB
// is generous and prevents a trivial goroutine-exhaustion DoS.
const mcpExploreMaxBodyBytes = 64 * 1024

// mcpPreFlightRejectedToolName is the synthetic tool_name stored in
// mcp_call_log when a pre-flight check rejects a request before tool
// dispatch. The angle brackets cannot appear in real MCP tool names
// (which are lowercase identifiers), so this value is collision-safe.
const mcpPreFlightRejectedToolName = "<pre_flight_rejected>"

// mcpPreFlightResult is the outcome of mcpPreFlight. ok==true means the
// caller should proceed to dispatch the MCP request; ok==false means the
// pre-flight already wrote the response (and audit row, if applicable).
type mcpPreFlightResult struct {
	tenant    uuid.UUID
	pid       uuid.UUID
	principal string
	ok        bool
}

// mcpPreFlight performs the body cap, tenant parse, pid parse, cross-tenant
// gate, and active-server gate that are identical for every MCP server. On
// rejection it writes the HTTP error response and (when pid is known) a
// synthetic mcp_call_log audit row tagged tool_name=<pre_flight_rejected>.
//
// serverID is the constant tag for this MCP (e.g. MCPServerIDExplore /
// MCPServerIDAdmin) — it is written into both the active-gate query and the
// audit row, never sourced from the caller. The shared helper centralizes
// the audit-write contract so Explore and Admin cannot drift.
func mcpPreFlight(
	w http.ResponseWriter,
	r *http.Request,
	serverID string,
	notes NoteStore,
	servers MCPServerStore,
	callLog MCPCallLogStore,
) mcpPreFlightResult {
	start := time.Now()

	// Cap body before mcp-go reads it. mcp-go does io.ReadAll(r.Body) with no
	// internal limit; an oversized POST would tie up the goroutine. On
	// read error mcp-go returns 400 with a PARSE_ERROR JSON-RPC envelope.
	r.Body = http.MaxBytesReader(w, r.Body, mcpExploreMaxBodyBytes)

	tenant, ok := requireTenant(w, r)
	if !ok {
		return mcpPreFlightResult{}
	}
	pid, err := uuid.Parse(chi.URLParam(r, "pid"))
	if err != nil || pid == uuid.Nil {
		// No validated project_id — audit row cannot be written without a FK target.
		// This path stays unaudited by design (documented gap).
		RespondError(w, http.StatusBadRequest, "invalid project id", "invalid_request")
		return mcpPreFlightResult{}
	}

	principal := PrincipalFrom(r.Context())

	// writeAudit writes a synthetic call-log row for a pre-flight rejection.
	// Best-effort: slog.Warn on failure, never fails the response.
	//
	// NOTE: mcp_call_log.project_id is FK ON DELETE CASCADE. If the project is
	// deleted between pre-flight and this INSERT, the row is lost. Tracking
	// issue: sauce-nq0 — "Denormalize mcp_call_log.project_id for
	// project-deletion-safe audit" (drop FK, store project_id as TEXT).
	writeAudit := func(reason string) {
		row := MCPCallLogRow{
			ProjectID:  pid,
			ServerID:   serverID,
			ToolName:   mcpPreFlightRejectedToolName,
			Input:      map[string]any{"reason": reason},
			Output:     nil,
			Error:      "",
			Principal:  principal,
			DurationMS: int(time.Since(start).Milliseconds()),
		}
		auditCtx, auditCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
		defer auditCancel()
		if writeErr := callLog.WriteMCPCallLog(auditCtx, row); writeErr != nil {
			slog.Warn("mcp_call_log pre-flight write failed", "err", writeErr, "reason", reason, "project_id", pid, "server_id", serverID)
		}
	}

	// Cross-tenant gate.
	exists, err := notes.ProjectExistsForTenant(r.Context(), tenant, pid)
	if err != nil {
		writeAudit("project_lookup_error")
		RespondError(w, http.StatusInternalServerError, "project lookup failed", "internal")
		return mcpPreFlightResult{}
	}
	if !exists {
		writeAudit("project_not_found")
		respondNoteNotFound(w)
		return mcpPreFlightResult{}
	}

	// Active gate — server_id is hardcoded, never caller-supplied.
	// tenant is passed for defense-in-depth (JOIN through projects in the DB layer).
	active, err := servers.IsMCPServerActive(r.Context(), pid, serverID, tenant)
	if err != nil {
		writeAudit("server_lookup_error")
		RespondError(w, http.StatusInternalServerError, "server gate failed", "internal")
		return mcpPreFlightResult{}
	}
	if !active {
		writeAudit("server_inactive")
		respondNoteNotFound(w)
		return mcpPreFlightResult{}
	}

	return mcpPreFlightResult{tenant: tenant, pid: pid, principal: principal, ok: true}
}

// exploreHandler returns an http.HandlerFunc that runs mcpPreFlight, then
// builds a per-request MCPServer with the explore tools registered.
func exploreHandler(notes NoteStore, servers MCPServerStore, callLog MCPCallLogStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pf := mcpPreFlight(w, r, MCPServerIDExplore, notes, servers, callLog)
		if !pf.ok {
			return
		}

		// One MCPServer per request so handler closures capture this
		// caller's tenant/project/principal — these change every call, so
		// caching across requests would require re-keying anyway.
		mcpSrv := buildExploreMCPServer(notes, callLog, pf.tenant, pf.pid, pf.principal)
		transport := mcpserver.NewStreamableHTTPServer(mcpSrv,
			mcpserver.WithStateLess(true),
		)
		transport.ServeHTTP(w, r)
	}
}

// -----------------------------------------------------------------------
// MCP server builder
// -----------------------------------------------------------------------

// buildExploreMCPServer creates a fresh MCPServer for one request with the
// three Explore tools registered. Each tool handler is wrapped by
// wrapWithCallLog so every invocation writes an mcp_call_log row.
func buildExploreMCPServer(
	notes NoteStore,
	callLog MCPCallLogStore,
	tenant, projectID uuid.UUID,
	principal string,
) *mcpserver.MCPServer {
	srv := mcpserver.NewMCPServer("brain-explore", "0.1.0")

	// Tool error convention: tool handlers return mcp.NewToolResultText("error: ...")
	// instead of mcp.NewToolResultError / IsError:true. This is intentional — both
	// Brain Explore and the forthcoming Admin MCP (sauce-h99) will adopt IsError:true
	// together in a single cut-over so Claude Desktop clients see a consistent shape.
	// sauce-h99 is blocked by sauce-h6s.10 (demo dry-run). Until it lands, the
	// plain-text error pattern works for all known clients.

	// --- search_notes ---
	searchTool := mcp.NewTool("search_notes",
		mcp.WithDescription("Full-text search of notes within the project. Returns: bare JSON array of {note_id, title, score, snippet, aliases} objects (NOT wrapped in {\"results\":...}). aliases[0] is the canonical benchmark ID (e.g. 'kb-4') per the Wave 13 contract."),
		mcp.WithString("q",
			mcp.Required(),
			mcp.Description("Search query (max 1024 runes)"),
		),
		mcp.WithString("type",
			mcp.Description("Optional note type filter (e.g. ce:Note)"),
		),
		mcp.WithNumber("limit",
			mcp.Description("Max results (default 50, max 200)"),
		),
		mcp.WithNumber("cursor",
			mcp.Description("Offset for pagination (0..10000)"),
		),
	)
	srv.AddTool(searchTool, wrapWithCallLog(callLog, projectID, MCPServerIDExplore, "search_notes", principal, false,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			q := strings.TrimSpace(req.GetString("q", ""))
			if q == "" {
				return mcp.NewToolResultText("error: q is required"), nil
			}
			// Mirror validateText: reject invalid UTF-8 and NUL bytes before
			// passing to the DB. The HTTP search handler uses validateText;
			// here we return an MCP error string instead of writing an HTTP 400.
			if !utf8.ValidString(q) || strings.ContainsRune(q, '\x00') {
				return mcp.NewToolResultText("error: q contains invalid characters"), nil
			}
			if utf8.RuneCountInString(q) > maxSearchQueryLen {
				return mcp.NewToolResultText("error: q too long (max 1024 runes)"), nil
			}

			typeFilter := strings.TrimSpace(req.GetString("type", ""))
			if typeFilter != "" {
				if !utf8.ValidString(typeFilter) || strings.ContainsRune(typeFilter, '\x00') {
					return mcp.NewToolResultText("error: type contains invalid characters"), nil
				}
				if utf8.RuneCountInString(typeFilter) > maxNoteTypeLen {
					return mcp.NewToolResultText("error: type too long"), nil
				}
			}

			limit := req.GetInt("limit", defaultSearchLimit)
			if limit < 1 {
				limit = 1
			}
			if limit > maxSearchLimit {
				limit = maxSearchLimit
			}

			offset := req.GetInt("cursor", 0)
			if offset < 0 {
				offset = 0
			}
			if offset > maxSearchOffset {
				offset = maxSearchOffset
			}

			results, err := notes.Search(ctx, tenant, projectID, SearchOptions{
				Query:  q,
				Type:   typeFilter,
				Limit:  limit,
				Offset: offset,
			})
			if err != nil {
				if errors.Is(err, ErrNoteNotFound) {
					return mcp.NewToolResultText("error: not found"), nil
				}
				return nil, err
			}
			if results == nil {
				results = []SearchResult{}
			}
			b, _ := json.Marshal(results)
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	// --- get_note ---
	getNoteTool := mcp.NewTool("get_note",
		mcp.WithDescription("Retrieve a single note by ID."),
		mcp.WithString("note_id",
			mcp.Required(),
			mcp.Description("UUID of the note to retrieve"),
		),
	)
	srv.AddTool(getNoteTool, wrapWithCallLog(callLog, projectID, MCPServerIDExplore, "get_note", principal, false,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			raw := req.GetString("note_id", "")
			nid, err := uuid.Parse(raw)
			if err != nil || nid == uuid.Nil {
				return mcp.NewToolResultText("error: invalid note_id"), nil
			}

			note, err := notes.GetInProject(ctx, tenant, projectID, nid)
			if err != nil {
				if errors.Is(err, ErrNoteNotFound) {
					return mcp.NewToolResultText("error: note not found"), nil
				}
				return nil, err
			}
			normalizeNote(&note)
			b, _ := json.Marshal(note)
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	// --- follow_links ---
	followLinksTool := mcp.NewTool("follow_links",
		mcp.WithDescription("List outbound edges from a note (max 500)."),
		mcp.WithString("note_id",
			mcp.Required(),
			mcp.Description("UUID of the source note"),
		),
	)
	srv.AddTool(followLinksTool, wrapWithCallLog(callLog, projectID, MCPServerIDExplore, "follow_links", principal, false,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			raw := req.GetString("note_id", "")
			nid, err := uuid.Parse(raw)
			if err != nil || nid == uuid.Nil {
				return mcp.NewToolResultText("error: invalid note_id"), nil
			}

			edges, err := notes.ListReferencesFromInProject(ctx, tenant, projectID, nid)
			if err != nil {
				if errors.Is(err, ErrNoteNotFound) {
					return mcp.NewToolResultText("error: note not found"), nil
				}
				return nil, err
			}
			if edges == nil {
				edges = []Edge{}
			}
			b, _ := json.Marshal(edges)
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	return srv
}

// -----------------------------------------------------------------------
// Call-log middleware
// -----------------------------------------------------------------------

// wrapWithCallLog wraps a ToolHandlerFunc so that every invocation writes
// one mcp_call_log row.
//
// When mutating is true, audit-write failure converts the response to a tool
// error so callers see the inconsistency between committed state and missing
// audit row. Read tools preserve best-effort behavior (mutating=false) so
// they return the original result even when the audit write fails.
//
// The wrapper captures start time, invokes fn, then records
// projectID/serverID/toolName/input/output/error/duration_ms/principal.
//
// This function is intentionally a plain closure (no shared mutable state)
// so concurrent invocations are race-safe. It is designed to be reused by
// sauce-qll (Admin MCP) by passing a different serverID.
func wrapWithCallLog(
	callLog MCPCallLogStore,
	projectID uuid.UUID,
	serverID string,
	toolName string,
	principal string,
	// mutating: when true, audit-write failure converts the response to a tool
	// error so callers see the inconsistency between committed state and missing
	// audit row. Read tools preserve best-effort behavior (mutating=false).
	mutating bool,
	fn mcpserver.ToolHandlerFunc,
) mcpserver.ToolHandlerFunc {
	return func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		start := time.Now()
		args := req.GetArguments()

		result, toolErr := fn(ctx, req)

		durationMS := int(time.Since(start).Milliseconds())

		errStr := ""
		if toolErr != nil {
			errStr = toolErr.Error()
		}

		var outputVal any
		if result != nil {
			outputVal = result
		}

		row := MCPCallLogRow{
			ProjectID:  projectID,
			ServerID:   serverID,
			ToolName:   toolName,
			Input:      args,
			Output:     outputVal,
			Error:      errStr,
			Principal:  principal,
			DurationMS: durationMS,
		}
		// Best-effort audit write. Use context.WithoutCancel so a client
		// disconnect after the tool succeeds does not cancel the INSERT.
		// A 5-second deadline caps the write to prevent indefinite goroutine
		// hold under DB latency.
		//
		// TODO(sauce-ad3): move to async/fire-and-forget to decouple user-visible
		// latency from audit-write latency (currently up to 5s under DB pressure).
		//
		// NOTE: mcp_call_log.project_id is FK ON DELETE CASCADE. If the project
		// is deleted between tool dispatch and this INSERT, the row is lost
		// (FK violation or cascade). This is a known gap; see tracking issue:
		// sauce-nq0 — "Denormalize mcp_call_log.project_id for
		// project-deletion-safe audit" (drop FK, store project_id as TEXT).
		auditCtx, auditCancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer auditCancel()
		if writeErr := callLog.WriteMCPCallLog(auditCtx, row); writeErr != nil {
			slog.Warn("mcp_call_log write failed", "err", writeErr, "tool", toolName, "project_id", projectID)
			if mutating {
				origText := ""
				if result != nil {
					for _, c := range result.Content {
						if tc, ok := c.(mcp.TextContent); ok {
							origText = tc.Text
							break
						}
					}
				}
				msg := "error: audit write failed; mutation may have committed"
				if origText != "" {
					msg = msg + "; result: " + origText
				}
				result = mcp.NewToolResultText(msg)
			}
		}

		return result, toolErr
	}
}
