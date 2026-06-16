package api

// mcp_admin.go — MCP Admin server handler (sauce-qll).
//
// Mirrors mcp_explore.go's structure with mutating tools:
//   - add_note, get_note, list_notes, delete_note, link_notes, search_notes
//
// Mounted on /mcp/admin/{pid} inside the same RequireSharedSecret +
// RequireTenant group as the Explore MCP. Reuses wrapWithCallLog,
// MCPServerStore, MCPCallLogStore, mcpExploreMaxBodyBytes, and
// mcpPreFlightRejectedToolName from mcp_explore.go (sauce-2fm).

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/mark3labs/mcp-go/mcp"
	mcpserver "github.com/mark3labs/mcp-go/server"
)

// MCPServerIDAdmin is the server_id value used in mcp_servers and
// mcp_call_log for the read/write Admin MCP.
const MCPServerIDAdmin = "admin"

// MountAdminMCP registers the POST/GET/DELETE /mcp/admin/{pid} routes on r.
// The router must already have RequireSharedSecret + RequireTenant applied.
func MountAdminMCP(r chi.Router, notes NoteStore, servers MCPServerStore, callLog MCPCallLogStore) {
	h := adminHandler(notes, servers, callLog)
	r.Post("/mcp/admin/{pid}", h)
	r.Get("/mcp/admin/{pid}", h)
	r.Delete("/mcp/admin/{pid}", h)
}

// adminHandler runs the shared mcpPreFlight (body cap, tenant/pid parse,
// cross-tenant + active-server gates, audit on rejection) and dispatches to
// the per-request Admin MCP server.
func adminHandler(notes NoteStore, servers MCPServerStore, callLog MCPCallLogStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pf := mcpPreFlight(w, r, MCPServerIDAdmin, notes, servers, callLog)
		if !pf.ok {
			return
		}
		mcpSrv := buildAdminMCPServer(notes, callLog, pf.tenant, pf.pid, pf.principal)
		transport := mcpserver.NewStreamableHTTPServer(mcpSrv,
			mcpserver.WithStateLess(true),
		)
		transport.ServeHTTP(w, r)
	}
}

// buildAdminMCPServer registers the 6 admin tools, each wrapped with
// wrapWithCallLog so every invocation writes an mcp_call_log row.
func buildAdminMCPServer(
	notes NoteStore,
	callLog MCPCallLogStore,
	tenant, projectID uuid.UUID,
	principal string,
) *mcpserver.MCPServer {
	srv := mcpserver.NewMCPServer("brain-admin", "0.1.0")

	// Tool error convention: tool handlers return mcp.NewToolResultText("error: ...")
	// instead of mcp.NewToolResultError / IsError:true. This is intentional — both
	// Brain Explore and Admin MCP will adopt IsError:true together in a single
	// cut-over (sauce-h99) so Claude Desktop clients see a consistent shape.

	// --- add_note ---
	addNoteTool := mcp.NewTool("add_note",
		mcp.WithDescription("Create a new note in the project."),
		mcp.WithString("title", mcp.Required(), mcp.Description("Note title")),
		mcp.WithString("body", mcp.Description("Note body")),
		mcp.WithString("type", mcp.Description("Note type (default ce:Note)")),
		mcp.WithObject("frontmatter", mcp.Description("Optional frontmatter map")),
		mcp.WithString("author_type", mcp.Description("Author type (default ce:HumanAuthor)")),
		mcp.WithString("author_id", mcp.Description("Opaque author identifier from Bird; empty string is sentinel for no author")),
	)
	srv.AddTool(addNoteTool, wrapWithCallLog(callLog, projectID, MCPServerIDAdmin, "add_note", principal, true,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			title := req.GetString("title", "")
			body := req.GetString("body", "")
			noteType := req.GetString("type", "")
			authorType := req.GetString("author_type", "")
			authorID := req.GetString("author_id", "")

			if title == "" || strings.TrimSpace(title) == "" {
				return mcp.NewToolResultText("error: title is required"), nil
			}
			if !utf8.ValidString(title) || strings.ContainsRune(title, '\x00') {
				return mcp.NewToolResultText("error: title contains invalid characters"), nil
			}
			if utf8.RuneCountInString(title) > maxNoteTitleLen {
				return mcp.NewToolResultText("error: title too long"), nil
			}
			if !utf8.ValidString(body) || strings.ContainsRune(body, '\x00') {
				return mcp.NewToolResultText("error: body contains invalid characters"), nil
			}
			if noteType != "" {
				if !utf8.ValidString(noteType) || strings.ContainsRune(noteType, '\x00') {
					return mcp.NewToolResultText("error: type contains invalid characters"), nil
				}
				if utf8.RuneCountInString(noteType) > maxNoteTypeLen {
					return mcp.NewToolResultText("error: type too long"), nil
				}
			}

			var fm map[string]any
			if raw, ok := req.GetArguments()["frontmatter"].(map[string]any); ok {
				fm = raw
			}

			// Empty author_id is the documented sentinel for SQL NULL — mirror
			// the HTTP path (notes.go createNote) so both entry points produce
			// the same in-memory NoteInput shape (nil == NULL).
			var authorIDPtr *string
			if authorID != "" {
				aid := authorID
				authorIDPtr = &aid
			}
			// Author validation parity with the HTTP path (sauce-pvqv T3): NUL,
			// invalid UTF-8, U+FFFD, rune-cap, whitespace-only-author_type all
			// rejected via the shared transport-agnostic validateAuthorFields.
			if _, msg := validateAuthorFields(authorType, authorIDPtr); msg != "" {
				return mcp.NewToolResultText("error: " + msg), nil
			}

			in := NoteInput{
				ProjectID:   projectID,
				Type:        noteType,
				Title:       title,
				Body:        body,
				Frontmatter: fm,
				AuthorType:  authorType,
				AuthorID:    authorIDPtr,
			}
			n, err := notes.Create(ctx, tenant, in)
			if err != nil {
				if errors.Is(err, ErrNoteNotFound) {
					// Create returns ErrNoteNotFound when the project doesn't exist
					// or is cross-tenant (the note itself doesn't exist yet).
					return mcp.NewToolResultText("error: project not found"), nil
				}
				return nil, err
			}
			normalizeNote(&n)
			b, _ := json.Marshal(n)
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	// --- get_note ---
	getNoteTool := mcp.NewTool("get_note",
		mcp.WithDescription("Retrieve a single note by ID."),
		mcp.WithString("note_id", mcp.Required(), mcp.Description("UUID of the note")),
	)
	srv.AddTool(getNoteTool, wrapWithCallLog(callLog, projectID, MCPServerIDAdmin, "get_note", principal, false,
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

	// --- list_notes ---
	listNotesTool := mcp.NewTool("list_notes",
		mcp.WithDescription("List notes in the project."),
		mcp.WithString("type", mcp.Description("Optional type filter")),
		mcp.WithNumber("limit", mcp.Description("Max results (default 50, max 200)")),
		mcp.WithNumber("cursor", mcp.Description("Offset for pagination (0..10000)")),
	)
	srv.AddTool(listNotesTool, wrapWithCallLog(callLog, projectID, MCPServerIDAdmin, "list_notes", principal, false,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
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

			out, err := notes.ListByProject(ctx, tenant, projectID, NoteFilter{
				Type:   typeFilter,
				Limit:  limit,
				Offset: offset,
			})
			if err != nil {
				if errors.Is(err, ErrNoteNotFound) {
					return mcp.NewToolResultText("error: note not found"), nil
				}
				return nil, err
			}
			if out == nil {
				out = []Note{}
			}
			for i := range out {
				normalizeNote(&out[i])
			}
			b, _ := json.Marshal(out)
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	// --- delete_note ---
	deleteNoteTool := mcp.NewTool("delete_note",
		mcp.WithDescription("Delete a note from the project."),
		mcp.WithString("note_id", mcp.Required(), mcp.Description("UUID of the note to delete")),
	)
	srv.AddTool(deleteNoteTool, wrapWithCallLog(callLog, projectID, MCPServerIDAdmin, "delete_note", principal, true,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			raw := req.GetString("note_id", "")
			nid, err := uuid.Parse(raw)
			if err != nil || nid == uuid.Nil {
				return mcp.NewToolResultText("error: invalid note_id"), nil
			}
			if err := notes.DeleteInProject(ctx, tenant, projectID, nid); err != nil {
				if errors.Is(err, ErrNoteNotFound) {
					return mcp.NewToolResultText("error: note not found"), nil
				}
				return nil, err
			}
			b, _ := json.Marshal(map[string]any{"deleted": true, "note_id": nid})
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	// --- link_notes ---
	linkNotesTool := mcp.NewTool("link_notes",
		mcp.WithDescription("Create an edge between two notes in the project."),
		mcp.WithString("from_id", mcp.Required(), mcp.Description("Source note UUID")),
		mcp.WithString("to_id", mcp.Required(), mcp.Description("Target note UUID")),
		mcp.WithString("rel_type", mcp.Description("Relationship type (default ce:references)")),
	)
	srv.AddTool(linkNotesTool, wrapWithCallLog(callLog, projectID, MCPServerIDAdmin, "link_notes", principal, true,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			fromRaw := req.GetString("from_id", "")
			toRaw := req.GetString("to_id", "")
			fromID, err := uuid.Parse(fromRaw)
			if err != nil || fromID == uuid.Nil {
				return mcp.NewToolResultText("error: invalid from_id"), nil
			}
			toID, err := uuid.Parse(toRaw)
			if err != nil || toID == uuid.Nil {
				return mcp.NewToolResultText("error: invalid to_id"), nil
			}
			relType := strings.TrimSpace(req.GetString("rel_type", ""))
			if relType == "" {
				relType = defaultEdgeRelType
			}
			if !utf8.ValidString(relType) || strings.ContainsRune(relType, '\x00') {
				return mcp.NewToolResultText("error: rel_type contains invalid characters"), nil
			}
			if utf8.RuneCountInString(relType) > maxNoteTypeLen {
				return mcp.NewToolResultText("error: rel_type too long"), nil
			}
			edge, err := notes.LinkInProject(ctx, tenant, projectID, fromID, toID, relType)
			if err != nil {
				if errors.Is(err, ErrNoteSelfLink) {
					return mcp.NewToolResultText("error: cannot link a note to itself"), nil
				}
				if errors.Is(err, ErrNoteNotFound) {
					return mcp.NewToolResultText("error: note not found"), nil
				}
				if errors.Is(err, ErrEdgeAlreadyExists) {
					return mcp.NewToolResultText("error: edge already exists"), nil
				}
				return nil, err
			}
			b, _ := json.Marshal(edge)
			return mcp.NewToolResultText(string(b)), nil
		},
	))

	// --- search_notes ---
	searchTool := mcp.NewTool("search_notes",
		mcp.WithDescription("Full-text search of notes within the project. Returns: array of {note_id, title, snippet, ...} (bare array, NOT wrapped in {\"results\":...})."),
		mcp.WithString("q", mcp.Required(), mcp.Description("Search query (max 1024 runes)")),
		mcp.WithString("type", mcp.Description("Optional note type filter")),
		mcp.WithNumber("limit", mcp.Description("Max results (default 50, max 200)")),
		mcp.WithNumber("cursor", mcp.Description("Offset for pagination (0..10000)")),
	)
	srv.AddTool(searchTool, wrapWithCallLog(callLog, projectID, MCPServerIDAdmin, "search_notes", principal, false,
		func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			q := strings.TrimSpace(req.GetString("q", ""))
			if q == "" {
				return mcp.NewToolResultText("error: q is required"), nil
			}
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

	return srv
}
