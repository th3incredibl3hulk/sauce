// Package api wires the chi router and HTTP handlers for the Brain.
package api

import (
	"log/slog"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
)

// NewRouter builds the chi router for the Brain.
func NewRouter(secret string, projects ProjectStore, notes NoteStore) chi.Router {
	return NewRouterWithMCP(secret, projects, notes, nil, nil)
}

// NewRouterWithMCP builds the chi router including the MCP Explore server.
func NewRouterWithMCP(secret string, projects ProjectStore, notes NoteStore, mcpServers MCPServerStore, callLog MCPCallLogStore) chi.Router {
	return NewRouterWithSchemaChecker(secret, projects, notes, mcpServers, callLog, nil)
}

// NewRouterWithSchemaChecker is the production constructor used by server.Run.
func NewRouterWithSchemaChecker(secret string, projects ProjectStore, notes NoteStore, mcpServers MCPServerStore, callLog MCPCallLogStore, schema SchemaChecker) chi.Router {
	r := chi.NewRouter()

	r.Use(middleware.RequestID)
	r.Use(RequestIDHeader)
	r.Use(middleware.Recoverer)
	r.Use(RequestLogger)

	r.Get("/healthz", Healthz)
	r.Get("/readyz", Readyz(schema))

	r.Group(func(r chi.Router) {
		r.Use(RequireSharedSecret(secret))
		r.Use(RequireTenant)
		r.Use(TenantHeader)
		MountProjects(r, projects)
		MountNotes(r, notes)
		MountOntologies(r)
		if mcpServers != nil {
			MountMCPServers(r, mcpServers, notes)
		}
		if mcpServers != nil && callLog != nil {
			MountExploreMCP(r, notes, mcpServers, callLog)
			MountAdminMCP(r, notes, mcpServers, callLog)
			// Mount the MCP call-log read endpoints when the callLog store also
			// implements the read-side contract (the production *MCPCallLogStore
			// does; nil / write-only fakes do not).
			if reader, ok := callLog.(MCPLogReader); ok {
				MountMCPLogs(r, reader, notes)
			} else {
				// callLog is non-nil but does not implement MCPLogReader. In
				// production the real store implements both interfaces — reaching
				// this branch means a test double or future store type is missing
				// the read-side methods. Log at startup so the omission is visible.
				slog.Warn("mcp-logs routes not mounted: callLog does not implement MCPLogReader")
			}
		}
	})

	return r
}

// Healthz responds 200 OK with {"status":"ok"}. No DB dependency at this
// stage — the Brain must report healthy as soon as the listener is up.
func Healthz(w http.ResponseWriter, _ *http.Request) {
	RespondJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}
