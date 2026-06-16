package api

// mcp_explore_harness_test.go — fake stores and test harness for the Explore
// MCP handler tests. Mirrors the pattern from notes_harness_test.go.

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/google/uuid"
)

// -----------------------------------------------------------------------
// fakeMCPServerStore
// -----------------------------------------------------------------------

// fakeMCPServerStore implements MCPServerStore for handler tests.
// IsActive returns false for any (projectID, serverID) pair that has not
// been explicitly activated via activate().
type fakeMCPServerStore struct {
	mu      sync.Mutex
	active  map[string]bool // key: projectID.String()+":"+serverID
	lookups []mcpServerLookup

	// Programmable error — when non-nil, IsActive returns this error.
	lookupErr error
}

type mcpServerLookup struct {
	ProjectID uuid.UUID
	ServerID  string
}

func newFakeMCPServerStore() *fakeMCPServerStore {
	return &fakeMCPServerStore{active: map[string]bool{}}
}

func (s *fakeMCPServerStore) activate(projectID uuid.UUID, serverID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.active[projectID.String()+":"+serverID] = true
}

func (s *fakeMCPServerStore) IsMCPServerActive(_ context.Context, projectID uuid.UUID, serverID string, _ uuid.UUID) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.lookups = append(s.lookups, mcpServerLookup{ProjectID: projectID, ServerID: serverID})
	if s.lookupErr != nil {
		return false, s.lookupErr
	}
	return s.active[projectID.String()+":"+serverID], nil
}

// ListMCPServers and UpdateMCPServer are stub implementations required by
// MCPServerStore interface; Explore handler tests do not invoke these methods.
func (s *fakeMCPServerStore) ListMCPServers(_ context.Context, _, _ uuid.UUID) ([]MCPServerEntry, error) {
	return nil, nil
}

func (s *fakeMCPServerStore) UpdateMCPServer(_ context.Context, _ uuid.UUID, _ string, _ uuid.UUID, _ MCPServerPatch) (MCPServerDetail, error) {
	return MCPServerDetail{}, nil
}

// -----------------------------------------------------------------------
// fakeMCPCallLogStore
// -----------------------------------------------------------------------

// fakeMCPCallLogStore implements MCPCallLogStore for handler tests.
type fakeMCPCallLogStore struct {
	mu   sync.Mutex
	rows []MCPCallLogRow

	// Programmable error.
	writeErr error
}

func newFakeMCPCallLogStore() *fakeMCPCallLogStore {
	return &fakeMCPCallLogStore{}
}

func (s *fakeMCPCallLogStore) WriteMCPCallLog(_ context.Context, row MCPCallLogRow) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.writeErr != nil {
		return s.writeErr
	}
	s.rows = append(s.rows, row)
	return nil
}

// snapshot returns a copy of all logged rows (safe from races).
func (s *fakeMCPCallLogStore) snapshot() []MCPCallLogRow {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]MCPCallLogRow, len(s.rows))
	copy(out, s.rows)
	return out
}

// -----------------------------------------------------------------------
// Test harness router
// -----------------------------------------------------------------------

const mcpExploreTestSecret = "mcp-explore-test-secret-with-enough-entropy-aaaa"

// newMCPExploreTestHarness builds a chi router that mirrors NewRouter wiring
// but includes MountExploreMCP inside the shared-secret + tenant group.
func newMCPExploreTestHarness(
	secret string,
	notes NoteStore,
	mcpServers MCPServerStore,
	callLog MCPCallLogStore,
) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(RequestIDHeader)
	r.Use(middleware.Recoverer)

	r.Get("/healthz", Healthz)

	r.Group(func(r chi.Router) {
		r.Use(RequireSharedSecret(secret))
		r.Use(RequireTenant)
		MountExploreMCP(r, notes, mcpServers, callLog)
	})

	return r
}

func mcpExploreTestRouter(notes NoteStore, mcpServers MCPServerStore, callLog MCPCallLogStore) http.Handler {
	return newMCPExploreTestHarness(mcpExploreTestSecret, notes, mcpServers, callLog)
}

// -----------------------------------------------------------------------
// HTTP request helper
// -----------------------------------------------------------------------

// doMCPPost sends an authenticated, tenanted POST to the MCP streamable-HTTP
// endpoint with an optional JSON body and an optional X-Finch-Principal.
// Returns the raw *http.Response (caller must close body).
func doMCPPost(
	t interface {
		Helper()
		Fatalf(string, ...any)
	},
	baseURL string,
	path string,
	tenant uuid.UUID,
	principal string,
	body []byte,
) *http.Response {
	t.Helper()

	var bodyReader io.Reader
	if len(body) > 0 {
		bodyReader = bytes.NewReader(body)
	}

	req, err := http.NewRequest(http.MethodPost, baseURL+path, bodyReader)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+mcpExploreTestSecret)
	if tenant != uuid.Nil {
		req.Header.Set("X-Finch-Tenant", tenant.String())
	}
	if principal != "" {
		req.Header.Set("X-Finch-Principal", principal)
	}
	if len(body) > 0 {
		req.Header.Set("Content-Type", "application/json")
	}

	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do POST %s: %v", path, err)
	}
	return resp
}

// mcpToolCallBody encodes a minimal MCP JSON-RPC tool-call request body.
func mcpToolCallBody(toolName string, args map[string]any) []byte {
	params := map[string]any{
		"name":      toolName,
		"arguments": args,
	}
	b, _ := json.Marshal(map[string]any{
		"jsonrpc": "2.0",
		"id":      1,
		"method":  "tools/call",
		"params":  params,
	})
	return b
}

// testMCPNow is the canonical timestamp for MCP test fake store operations.
var testMCPNow = time.Date(2026, 4, 26, 12, 0, 0, 0, time.UTC)
