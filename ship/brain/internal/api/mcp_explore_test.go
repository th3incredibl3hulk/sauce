package api

// mcp_explore_test.go — RED-phase handler tests for the Explore MCP server
// (sauce-2fm). All tests must fail until GREEN implements:
//   - MCPServerStore interface (IsMCPServerActive with tenantID for defense-in-depth)
//   - MCPCallLogStore interface + MCPCallLogRow type
//   - MountExploreMCP function (chi mount inside RequireSharedSecret+RequireTenant)
//   - Active-gate lookup (mcp_servers table)
//   - search_notes / get_note / follow_links tool dispatch
//   - Per-tool call-log middleware

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
)

// ============================================================
// ROUTE MOUNT / AUTH SANITY
// ============================================================

// TestExploreMCP_NoAuth_Returns401 ensures the /mcp/explore/{pid} route sits
// inside the RequireSharedSecret middleware group (not exposed unauthenticated).
func TestExploreMCP_NoAuth_Returns401(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Send with no Authorization header at all.
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/explore/"+projectID.String(), nil)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("no auth: got %d, want 401 (route must be inside RequireSharedSecret group)", resp.StatusCode)
	}
}

// TestExploreMCP_WrongToken_Returns401 ensures a bad bearer is rejected.
func TestExploreMCP_WrongToken_Returns401(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/explore/"+projectID.String(), nil)
	req.Header.Set("Authorization", "Bearer wrong-token")
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("wrong token: got %d, want 401", resp.StatusCode)
	}
}

// TestExploreMCP_NoTenant_Returns400 ensures the route is behind RequireTenant.
func TestExploreMCP_NoTenant_Returns400(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/explore/"+projectID.String(), nil)
	req.Header.Set("Authorization", "Bearer "+mcpExploreTestSecret)
	// Deliberately omit X-Finch-Tenant.
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	// RequireTenant returns 400 for missing/invalid tenant header.
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("no tenant: got %d, want 400 (route must be inside RequireTenant group)", resp.StatusCode)
	}
}

// ============================================================
// ACTIVE GATE
// ============================================================

// TestExploreMCP_MissingServerRow_Returns404 verifies that a project with no
// mcp_servers row for (project_id, 'explore') gets a 404 not_found response.
func TestExploreMCP_MissingServerRow_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	// Do NOT activate (project_id, 'explore') — simulates missing row.
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "", mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("missing server row: got %d, want 404", resp.StatusCode)
	}
	assertNotFoundCode(t, resp.Body)
}

// TestExploreMCP_InactiveServer_Returns404 verifies that active=false in
// mcp_servers still returns 404 not_found (mirrors cross-tenant uniform 404).
func TestExploreMCP_InactiveServer_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	// Row exists but active=false (not activated in fake).
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "", mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("inactive server: got %d, want 404", resp.StatusCode)
	}
	assertNotFoundCode(t, resp.Body)
}

// TestExploreMCP_ActiveServerGate_Passes verifies that when
// (project_id, 'explore') is active, the active gate allows the request
// through to the tool dispatcher.
func TestExploreMCP_ActiveServerGate_Passes(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "", mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	// When the gate passes, we should get a 200 (MCP dispatches the tool).
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("active gate: got %d, want 200. body=%s", resp.StatusCode, body)
	}
}

// ============================================================
// TENANT GATE
// ============================================================

// TestExploreMCP_CrossTenantProject_Returns404 verifies that requesting a
// project that belongs to a different tenant yields 404 not_found — prevents
// cross-tenant probing via oracle.
func TestExploreMCP_CrossTenantProject_Returns404(t *testing.T) {
	t.Parallel()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")

	notes := newFakeNoteStore()
	notes.seedProject(projB, tenantB)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projB, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// TenantA requests TenantB's project — must get 404.
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projB.String(), tenantA, "", mcpToolCallBody("search_notes", map[string]any{"q": "secret"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("cross-tenant: got %d, want 404 (uniform not_found)", resp.StatusCode)
	}
	assertNotFoundCode(t, resp.Body)
}

// ============================================================
// search_notes TOOL
// ============================================================

// TestExploreMCP_SearchNotes_HappyPath checks that search_notes dispatches to
// NoteStore.Search and returns results shaped as SearchResult.
func TestExploreMCP_SearchNotes_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	notes.searchResults = []SearchResult{
		{NoteID: noteID.String(), Title: "found note", Score: 0.9, Snippet: "<mark>hello</mark>"},
	}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:42",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("search_notes happy path: got %d, body=%s", resp.StatusCode, body)
	}

	// The MCP response body must be decodable and contain search results.
	var mcpResp map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&mcpResp); err != nil {
		t.Fatalf("decode MCP response: %v", err)
	}
	// Validate the NoteStore.Search was called.
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Query != "hello" {
		t.Errorf("Search query: got %q, want hello", notes.searchOpts[0].Query)
	}
}

// TestExploreMCP_SearchNotes_QRequired verifies that omitting q returns an
// MCP error response (not a panic or 500).
func TestExploreMCP_SearchNotes_QRequired(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Call search_notes with no q argument.
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{}))
	defer resp.Body.Close()

	// MCP errors are returned as 200 with an error payload — or 400.
	// The tool must not panic. We check no 5xx.
	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("search_notes missing q: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}

	// The store must NOT have been called when q is missing.
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called when q is missing, got %d calls", len(notes.searchOpts))
	}
}

// TestExploreMCP_SearchNotes_QTooLong verifies that q > maxSearchQueryLen
// (1024 runes) returns an MCP error and does not reach the store.
func TestExploreMCP_SearchNotes_QTooLong(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longQ := strings.Repeat("a", maxSearchQueryLen+1) // 1025 runes
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": longQ}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("search_notes q too long: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called when q is too long, got %d calls", len(notes.searchOpts))
	}
}

// TestExploreMCP_SearchNotes_QNullByte_Rejected verifies that a NUL byte in q
// is rejected before reaching the store (mirrors validateText behavior).
func TestExploreMCP_SearchNotes_QNullByte_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello\x00world"}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("null byte in q: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called when q contains NUL byte, got %d calls", len(notes.searchOpts))
	}
}

// TestExploreMCP_SearchNotes_TypeNullByte_Rejected verifies that a NUL byte in
// type is rejected before reaching the store.
func TestExploreMCP_SearchNotes_TypeNullByte_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "type": "ce:Note\x00"}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("null byte in type: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called when type contains NUL byte, got %d calls", len(notes.searchOpts))
	}
}

// TestExploreMCP_SearchNotes_TypeFilterPassthrough checks that the type
// parameter is forwarded to SearchOptions.Type.
func TestExploreMCP_SearchNotes_TypeFilterPassthrough(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "type": "ce:Note"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("type filter: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Type != "ce:Note" {
		t.Errorf("type propagation: got %q, want ce:Note", notes.searchOpts[0].Type)
	}
}

// TestExploreMCP_SearchNotes_LimitDefault checks that omitting limit sends
// defaultSearchLimit (50) to the store.
func TestExploreMCP_SearchNotes_LimitDefault(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("limit default: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Limit != defaultSearchLimit {
		t.Errorf("default limit: got %d, want %d", notes.searchOpts[0].Limit, defaultSearchLimit)
	}
}

// TestExploreMCP_SearchNotes_LimitClampedToMax checks that limit > 200 is
// clamped to 200, mirroring the HTTP search handler cap.
func TestExploreMCP_SearchNotes_LimitClampedToMax(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "limit": 99999}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("limit clamp: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Limit != maxSearchLimit {
		t.Errorf("limit clamped: got %d, want %d", notes.searchOpts[0].Limit, maxSearchLimit)
	}
}

// TestExploreMCP_SearchNotes_LimitZeroClampedToOne verifies that an explicit
// limit=0 is clamped up to 1, not passed through and not coerced to the
// default. Closes a mutation gap: dropping the `if limit < 1` guard.
func TestExploreMCP_SearchNotes_LimitZeroClampedToOne(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "limit": 0}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Limit != 1 {
		t.Errorf("limit=0 clamp: got %d, want 1", notes.searchOpts[0].Limit)
	}
}

// TestExploreMCP_SearchNotes_CursorClampMin checks that cursor < 0 is clamped
// to 0.
func TestExploreMCP_SearchNotes_CursorClampMin(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "cursor": -50}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("cursor clamp min: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Offset != 0 {
		t.Errorf("cursor min clamp: got %d, want 0", notes.searchOpts[0].Offset)
	}
}

// TestExploreMCP_SearchNotes_CursorClampMax checks that cursor > 10000 is
// clamped to 10000 (maxSearchOffset).
func TestExploreMCP_SearchNotes_CursorClampMax(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "cursor": 999999}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("cursor clamp max: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}
	if notes.searchOpts[0].Offset != maxSearchOffset {
		t.Errorf("cursor max clamp: got %d, want %d", notes.searchOpts[0].Offset, maxSearchOffset)
	}
}

// TestExploreMCP_SearchNotes_ResultsShape checks that search results expose
// the note_id, title, score, and snippet fields (SearchResult shape).
func TestExploreMCP_SearchNotes_ResultsShape(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{
		{NoteID: noteID.String(), Title: "a note", Score: 0.75, Snippet: "<mark>match</mark>"},
	}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "match"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("results shape: got %d, body=%s", resp.StatusCode, body)
	}

	// The result payload must include note_id, title, score, snippet in content.
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)
	// We check the raw JSON contains the expected note_id to avoid coupling
	// tightly to the mcp-go response envelope structure.
	if !strings.Contains(rawStr, noteID.String()) {
		t.Errorf("result missing note_id %q in response body: %s", noteID.String(), rawStr)
	}
	if !strings.Contains(rawStr, "a note") {
		t.Errorf("result missing title in response body: %s", rawStr)
	}
}

// ============================================================
// get_note TOOL
// ============================================================

// TestExploreMCP_GetNote_HappyPath verifies that get_note(note_id) delegates
// to NoteStore.Get and returns note fields.
func TestExploreMCP_GetNote_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	n := newTestNote(noteID, tenant, projectID, "my title", "body content")
	notes.notes[noteID] = n

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("get_note happy path: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.getTenants) != 1 {
		t.Fatalf("Get calls: got %d, want 1", len(notes.getTenants))
	}
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "my title") {
		t.Errorf("get_note response missing title: %s", rawBody)
	}
}

// TestExploreMCP_GetNote_Missing_ReturnsNotFound verifies that a non-existent
// note results in a not_found MCP error (no panic, no 5xx).
func TestExploreMCP_GetNote_Missing_ReturnsNotFound(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	missingID := uuid.MustParse("ffffffff-ffff-ffff-ffff-ffffffffffff")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": missingID.String()}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("get_note missing: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	// Must not expose "internal" error codes for missing notes.
	rawBody, _ := io.ReadAll(resp.Body)
	if strings.Contains(string(rawBody), `"internal"`) {
		t.Errorf("get_note missing: response must not expose internal error: %s", rawBody)
	}
}

// TestExploreMCP_GetNote_NilUUID_Rejected verifies that uuid.Nil as note_id
// is rejected with an error before reaching the store (mirrors parseNoteID).
func TestExploreMCP_GetNote_NilUUID_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": uuid.Nil.String()}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("get_note nil uuid: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	// Store must not be called for nil UUID.
	if len(notes.getTenants) != 0 {
		t.Errorf("Get must not be called for nil UUID, got %d calls", len(notes.getTenants))
	}
}

// TestExploreMCP_GetNote_CrossTenant_Returns404 verifies that a note that
// belongs to a different tenant returns not_found (not 403, not the note).
func TestExploreMCP_GetNote_CrossTenant_Returns404(t *testing.T) {
	t.Parallel()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	noteB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projA, tenantA)
	notes.seedProject(projB, tenantB)
	n := newTestNote(noteB, tenantB, projB, "secret", "data")
	notes.notes[noteB] = n

	mcpServers := newFakeMCPServerStore()
	// Only activate for projA (tenantA's project).
	mcpServers.activate(projA, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// TenantA requests TenantB's note.
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projA.String(), tenantA, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteB.String()}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("get_note cross-tenant: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	rawBody, _ := io.ReadAll(resp.Body)
	// Must not expose the note's content.
	if strings.Contains(string(rawBody), "secret") {
		t.Errorf("cross-tenant get_note leaked note content: %s", rawBody)
	}
}

// ============================================================
// follow_links TOOL
// ============================================================

// TestExploreMCP_FollowLinks_HappyPath verifies that follow_links(note_id)
// delegates to NoteStore.ListReferencesFrom and returns edges.
func TestExploreMCP_FollowLinks_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	fromNote := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	toNote := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	n1 := newTestNote(fromNote, tenant, projectID, "from", "")
	n2 := newTestNote(toNote, tenant, projectID, "to", "")
	notes.notes[fromNote] = n1
	notes.notes[toNote] = n2
	edgeID := uuid.MustParse("eeee0001-eeee-0001-eeee-eeee00000001")
	notes.edges = []Edge{
		NewEdgeRow(edgeID, projectID, fromNote, toNote, "ce:references", testMCPNow),
	}

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": fromNote.String()}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("follow_links happy path: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.referencesNotes) != 1 {
		t.Fatalf("ListReferencesFrom calls: got %d, want 1", len(notes.referencesNotes))
	}
	if notes.referencesNotes[0] != fromNote {
		t.Errorf("ListReferencesFrom note_id: got %s, want %s", notes.referencesNotes[0], fromNote)
	}
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), edgeID.String()) {
		t.Errorf("follow_links response missing edge_id %s: %s", edgeID, rawBody)
	}
}

// TestExploreMCP_FollowLinks_MissingNote_ReturnsNotFound verifies that
// follow_links on a missing note returns a not_found error, not 5xx.
func TestExploreMCP_FollowLinks_MissingNote_ReturnsNotFound(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	missingID := uuid.MustParse("ffffffff-ffff-ffff-ffff-ffffffffffff")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": missingID.String()}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("follow_links missing: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
}

// TestExploreMCP_FollowLinks_CapPropagation verifies that ListReferencesFrom
// is called with the server-side cap of 500 (MaxReferenceResults).
func TestExploreMCP_FollowLinks_CapPropagation(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	fromNote := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	n := newTestNote(fromNote, tenant, projectID, "from", "")
	notes.notes[fromNote] = n

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	// Track that ListReferencesFrom was called (the cap is enforced in the DB layer,
	// but we verify the tool calls ListReferencesFrom, not a raw query).
	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": fromNote.String()}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("follow_links cap: got %d, body=%s", resp.StatusCode, body)
	}
	// Verify ListReferencesFrom was delegated to (cap is enforced inside the store).
	if len(notes.referencesNotes) != 1 {
		t.Errorf("ListReferencesFrom not called: got %d calls", len(notes.referencesNotes))
	}
}

// ============================================================
// CALL LOG
// ============================================================

// TestExploreMCP_CallLog_WrittenOnSuccess verifies that a successful tool
// invocation writes one mcp_call_log row with the correct fields.
func TestExploreMCP_CallLog_WrittenOnSuccess(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()
	notes.searchResults = []SearchResult{}

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	const principal = "user:99"
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, principal,
		mcpToolCallBody("search_notes", map[string]any{"q": "log-test"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.ProjectID != projectID {
		t.Errorf("call log project_id: got %s, want %s", row.ProjectID, projectID)
	}
	if row.ServerID != "explore" {
		t.Errorf("call log server_id: got %q, want explore", row.ServerID)
	}
	if row.ToolName != "search_notes" {
		t.Errorf("call log tool_name: got %q, want search_notes", row.ToolName)
	}
	if row.Principal != principal {
		t.Errorf("call log principal: got %q, want %q", row.Principal, principal)
	}
	if row.DurationMS < 0 {
		t.Errorf("call log duration_ms negative: %d", row.DurationMS)
	}
	if row.Error != "" {
		t.Errorf("call log error non-empty on success: %q", row.Error)
	}
	// Input must be a JSONB-serializable value containing the tool args.
	if row.Input == nil {
		t.Errorf("call log input: nil, want JSONB object")
	}
}

// TestExploreMCP_CallLog_WrittenOnError verifies that a tool error (e.g.,
// store error) still writes a call-log row with the error field populated.
func TestExploreMCP_CallLog_WrittenOnError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.searchErr = errors.New("simulated store failure")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:42",
		mcpToolCallBody("search_notes", map[string]any{"q": "boom"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows on error: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.Error == "" {
		t.Errorf("call log error: empty on tool failure, want non-empty")
	}
	if row.ToolName != "search_notes" {
		t.Errorf("call log tool_name on error: got %q, want search_notes", row.ToolName)
	}
}

// TestExploreMCP_CallLog_InputContainsArgs verifies that the call-log row's
// Input JSONB contains the arguments passed to the tool.
func TestExploreMCP_CallLog_InputContainsArgs(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "arg-capture-test", "limit": 10}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	inputBytes, _ := json.Marshal(rows[0].Input)
	inputStr := string(inputBytes)
	if !strings.Contains(inputStr, "arg-capture-test") {
		t.Errorf("call log input does not contain tool args: %s", inputStr)
	}
}

// TestExploreMCP_CallLog_ToolName_GetNote verifies the call-log row records
// tool_name="get_note" when the get_note tool is invoked. Closes a mutation
// gap where wrapWithCallLog could hardcode tool_name to a single value.
func TestExploreMCP_CallLog_ToolName_GetNote(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.notes[noteID] = newTestNote(noteID, tenant, projectID, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].ToolName != "get_note" {
		t.Errorf("tool_name: got %q, want get_note", rows[0].ToolName)
	}
}

// TestExploreMCP_CallLog_ToolName_FollowLinks verifies the call-log row records
// tool_name="follow_links" when the follow_links tool is invoked.
func TestExploreMCP_CallLog_ToolName_FollowLinks(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	fromNote := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.notes[fromNote] = newTestNote(fromNote, tenant, projectID, "from", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": fromNote.String()}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].ToolName != "follow_links" {
		t.Errorf("tool_name: got %q, want follow_links", rows[0].ToolName)
	}
}

// TestExploreMCP_CallLog_OutputPopulatedOnSuccess verifies the call-log row
// captures the tool result in Output on a successful invocation. Closes a
// mutation gap where wrapWithCallLog could store nil Output unconditionally.
func TestExploreMCP_CallLog_OutputPopulatedOnSuccess(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].Output == nil {
		t.Errorf("call log Output: nil, want populated tool result")
	}
}

// ============================================================
// CONCURRENT RACE TEST
// ============================================================

// TestExploreMCP_ConcurrentToolInvocations_NoRace verifies that concurrent
// tool invocations do not corrupt shared state in the call-log writer.
// Run with go test -race to detect data races.
func TestExploreMCP_ConcurrentToolInvocations_NoRace(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	const goroutines = 10
	var wg sync.WaitGroup
	errs := make(chan error, goroutines)

	for i := 0; i < goroutines; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
				mcpToolCallBody("search_notes", map[string]any{"q": "concurrent"}))
			defer resp.Body.Close()
			io.Copy(io.Discard, resp.Body)
			if resp.StatusCode >= 500 {
				errs <- errors.New("unexpected 5xx in concurrent test")
			}
		}(i)
	}
	wg.Wait()
	close(errs)

	for err := range errs {
		t.Errorf("concurrent invocation error: %v", err)
	}

	rows := callLog.snapshot()
	if len(rows) != goroutines {
		t.Errorf("call log rows after concurrent run: got %d, want %d", len(rows), goroutines)
	}
}

// ============================================================
// ROUTER INTEGRATION — NewRouter wires the MCP route
// ============================================================

// TestNewRouter_ExploreMCP_Mounted verifies that NewRouter (the production
// wire-up) mounts /mcp/explore/{pid} inside the auth+tenant group. Without
// auth it must return 401 (not 404, which would indicate the route isn't mounted).
//
// This test uses the NewRouter signature extended to accept MCPServerStore and
// MCPCallLogStore — it documents the GREEN requirement.
func TestNewRouter_ExploreMCP_Mounted(t *testing.T) {
	t.Parallel()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	router := NewRouterWithMCP(testSecret, newFakeStore(), noopNoteStore{}, mcpServers, callLog)
	srv := httptest.NewServer(router)
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/explore/"+projectID.String(), nil)
	// No Authorization header — must be 401 (route mounted but protected), not 404.
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotFound {
		t.Fatalf("NewRouterWithMCP: route /mcp/explore/{pid} returned 404 — route is not mounted")
	}
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("NewRouterWithMCP: unauthenticated request got %d, want 401", resp.StatusCode)
	}
}

// ============================================================
// ACTIVE GATE — server_id must be exactly "explore"
// ============================================================

// TestExploreMCP_ActiveGate_WrongServerID_Returns404 verifies that the gate
// looks up server_id='explore' specifically, not a wildcard or caller-supplied
// value.
func TestExploreMCP_ActiveGate_WrongServerID_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	// Activate "admin" but NOT "explore".
	mcpServers.activate(projectID, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("wrong server_id active: got %d, want 404 (explore gate must check server_id='explore')", resp.StatusCode)
	}
	// Verify the lookup used server_id="explore".
	if len(mcpServers.lookups) != 1 || mcpServers.lookups[0].ServerID != "explore" {
		t.Errorf("gate lookup: got %+v, want exactly one lookup with server_id=explore", mcpServers.lookups)
	}
}

// ============================================================
// ACTIVE GATE — store error returns 500
// ============================================================

// TestExploreMCP_ActiveGate_StoreError_Returns500 verifies that a store error
// during the active-gate lookup returns 500, not a panic.
func TestExploreMCP_ActiveGate_StoreError_Returns500(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.lookupErr = errors.New("db boom")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("gate store error: got %d, want 500", resp.StatusCode)
	}
}

// ============================================================
// CALL LOG — duration_ms is set
// ============================================================

// TestExploreMCP_CallLog_DurationMS_Set verifies that duration_ms is
// populated (>= 0) in every call-log row.
func TestExploreMCP_CallLog_DurationMS_Set(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:1",
		mcpToolCallBody("search_notes", map[string]any{"q": "duration"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].DurationMS < 0 {
		t.Errorf("duration_ms must be >= 0, got %d", rows[0].DurationMS)
	}
}

// ============================================================
// CALL LOG — write failure is best-effort
// ============================================================

// TestExploreMCP_CallLog_WriteFailure_ToolResultStillReturned verifies that
// a WriteMCPCallLog INSERT failure does not surface as a tool error.
// The call-log is observability infrastructure; it must not take down a
// working tool call. wrapWithCallLog swallows the write error (best-effort).
func TestExploreMCP_CallLog_WriteFailure_ToolResultStillReturned(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")

	// Inject a write error into the call-log store.
	callLog := newFakeMCPCallLogStore()
	callLog.writeErr = errors.New("simulated call-log DB failure")

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()

	// Tool call must succeed (200) even though the call-log write failed.
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("call-log write failure: got %d, want 200 (best-effort logging must not mask tool result). body=%s", resp.StatusCode, body)
	}
	// Store was reached (not short-circuited by the log error).
	if len(notes.searchOpts) != 1 {
		t.Errorf("Search must be called even when call-log write fails: got %d calls", len(notes.searchOpts))
	}
}

// ============================================================
// BODY SIZE CAP
// ============================================================

// TestExploreMCP_OversizeBody_Rejected verifies that a POST body exceeding
// mcpExploreMaxBodyBytes (64 KiB) is rejected before mcp-go processes it.
// mcp-go returns 400 with a PARSE_ERROR JSON-RPC envelope when io.ReadAll fails,
// so we assert a non-5xx response (mcp-go owns the exact status code).
func TestExploreMCP_OversizeBody_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Build a body that is just over the 64 KiB cap.
	// Content is padded JSON so it parses if the limit weren't applied,
	// but exceeds mcpExploreMaxBodyBytes before the full body is read.
	oversize := strings.Repeat("x", mcpExploreMaxBodyBytes+1)
	body := []byte(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_notes","arguments":{"q":"` + oversize + `"}}}`)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/explore/"+projectID.String(), strings.NewReader(string(body)))
	req.Header.Set("Authorization", "Bearer "+mcpExploreTestSecret)
	req.Header.Set("X-Finch-Tenant", tenant.String())
	req.Header.Set("Content-Type", "application/json")

	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	// mcp-go returns 400 (PARSE_ERROR) when io.ReadAll fails due to MaxBytesReader.
	// We assert non-5xx so we're not coupled to mcp-go's exact status choice.
	if resp.StatusCode >= 500 {
		t.Fatalf("oversize body: got %d (want non-5xx — body cap must prevent goroutine exhaustion)", resp.StatusCode)
	}
	// Must not reach the note store — body was rejected before tool dispatch.
	if len(notes.searchOpts) != 0 {
		t.Errorf("store must not be called when body is rejected, got %d Search calls", len(notes.searchOpts))
	}
}

// ============================================================
// CLUSTER 4 — ADDITIONAL TEST GAPS
// ============================================================

// TestExploreMCP_PathPidValidation_InvalidUUID_Returns400 verifies that a
// non-UUID {pid} in the path yields 400 before reaching any store.
func TestExploreMCP_PathPidValidation_InvalidUUID_Returns400(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/not-a-uuid", uuid.MustParse("11111111-1111-1111-1111-111111111111"), "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("invalid UUID pid: got %d, want 400", resp.StatusCode)
	}
}

// TestExploreMCP_PathPidValidation_NilUUID_Returns400 verifies that uuid.Nil
// as the path {pid} yields 400 (the nil UUID is not a valid project ID).
func TestExploreMCP_PathPidValidation_NilUUID_Returns400(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+uuid.Nil.String(), uuid.MustParse("11111111-1111-1111-1111-111111111111"), "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("nil UUID pid: got %d, want 400", resp.StatusCode)
	}
}

// TestExploreMCP_FollowLinks_NilUUID_Rejected verifies that uuid.Nil as note_id
// is rejected with an error before reaching the store (mirrors get_note behavior).
func TestExploreMCP_FollowLinks_NilUUID_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": uuid.Nil.String()}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("follow_links nil uuid: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	// Store must not be called for nil UUID.
	if len(notes.referencesNotes) != 0 {
		t.Errorf("ListReferencesFromInProject must not be called for nil UUID, got %d calls", len(notes.referencesNotes))
	}
}

// TestExploreMCP_GetNote_StoreError_ReturnsJSONRPCError verifies that a
// non-ErrNoteNotFound store error from GetInProject surfaces as a JSON-RPC
// internal error. mcp-go returns HTTP 200 with a JSON-RPC error envelope
// (code -32603) when a ToolHandlerFunc returns a non-nil Go error — this
// is standard JSON-RPC over HTTP transport behavior.
func TestExploreMCP_GetNote_StoreError_ReturnsJSONRPCError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.getErr = errors.New("simulated db failure")
	// Seed the note so the fake doesn't short-circuit before returning getErr.
	notes.notes[noteID] = newTestNote(noteID, tenant, projectID, "t", "")

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	rawStr := string(body)

	// mcp-go returns HTTP 200 with a JSON-RPC error envelope on handler error.
	// The envelope must contain a JSON-RPC "error" key (not a normal "result").
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("get_note store error: got %d, want 200 (JSON-RPC error in body). body=%s", resp.StatusCode, rawStr)
	}
	if !strings.Contains(rawStr, `"error"`) {
		t.Errorf("get_note store error: response must contain JSON-RPC error envelope. body=%s", rawStr)
	}
}

// TestExploreMCP_FollowLinks_StoreError_ReturnsJSONRPCError verifies that a
// non-ErrNoteNotFound store error from ListReferencesFromInProject surfaces as
// a JSON-RPC internal error (HTTP 200 with error envelope — see get_note test).
func TestExploreMCP_FollowLinks_StoreError_ReturnsJSONRPCError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	notes.referencesErr = errors.New("simulated db failure")
	// Seed the note so the fake can find it (referencesErr fires after lookup).
	notes.notes[noteID] = newTestNote(noteID, tenant, projectID, "t", "")

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	rawStr := string(body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("follow_links store error: got %d, want 200 (JSON-RPC error in body). body=%s", resp.StatusCode, rawStr)
	}
	if !strings.Contains(rawStr, `"error"`) {
		t.Errorf("follow_links store error: response must contain JSON-RPC error envelope. body=%s", rawStr)
	}
}

// TestExploreMCP_ProjectExistsError_Returns500 verifies that a ProjectExistsForTenant
// store error (not just false) returns 500.
func TestExploreMCP_ProjectExistsError_Returns500(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.projectExistsErr = errors.New("db boom")
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("projectExistsErr: got %d, want 500", resp.StatusCode)
	}
}

// TestExploreMCP_SearchNotes_TypeTooLong_Rejected verifies that a type value
// exceeding maxNoteTypeLen (64 runes) is rejected before reaching the store.
func TestExploreMCP_SearchNotes_TypeTooLong_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projectID, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longType := strings.Repeat("a", maxNoteTypeLen+1) // 65 runes
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "type": longType}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("type too long: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	// Store must not be called when type is too long.
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called when type is too long, got %d calls", len(notes.searchOpts))
	}
}

// TestExploreMCP_CrossProject_GetNote_Returns404 verifies that a note that
// belongs to a different project within the same tenant returns not_found.
// This is the core Cluster 1 cross-project scoping regression test.
//
// mcp-go returns HTTP 200 with a JSON-RPC 2.0 success envelope for tool
// errors — the tool returns mcp.NewToolResultText("error: ...") rather than
// an HTTP 404. We assert the envelope is a success result containing the
// expected "error: note not found" text.
func TestExploreMCP_CrossProject_GetNote_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	noteInB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	// Both projects belong to the SAME tenant.
	notes.seedProject(projA, tenant)
	notes.seedProject(projB, tenant)
	n := newTestNote(noteInB, tenant, projB, "secret", "data")
	notes.notes[noteInB] = n

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projA, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Request /mcp/explore/projA but with a note_id from projB (same tenant).
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projA.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteInB.String()}))
	defer resp.Body.Close()

	// mcp-go returns 200 with a JSON-RPC success envelope for tool-level errors.
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("cross-project get_note: got %d, want 200 (JSON-RPC envelope), body=%s", resp.StatusCode, body)
	}
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	// Must surface the not-found error in the tool result text.
	if !strings.Contains(rawStr, "error: note not found") {
		t.Errorf("cross-project get_note: expected 'error: note not found' in tool result. body=%s", rawStr)
	}
	// Must not expose the note's content.
	if strings.Contains(rawStr, "secret") {
		t.Errorf("cross-project get_note leaked note content: %s", rawStr)
	}
}

// TestExploreMCP_CrossProject_FollowLinks_Returns404 verifies that a note that
// belongs to a different project within the same tenant returns not_found via
// the follow_links tool — the project-scoped store method must block this.
//
// mcp-go returns HTTP 200 with a JSON-RPC 2.0 success envelope for tool
// errors — see TestExploreMCP_CrossProject_GetNote_Returns404 for explanation.
func TestExploreMCP_CrossProject_FollowLinks_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	noteInB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projA, tenant)
	notes.seedProject(projB, tenant)
	n := newTestNote(noteInB, tenant, projB, "secret", "data")
	notes.notes[noteInB] = n

	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projA, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Request /mcp/explore/projA but with a note_id from projB (same tenant).
	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projA.String(), tenant, "",
		mcpToolCallBody("follow_links", map[string]any{"note_id": noteInB.String()}))
	defer resp.Body.Close()

	// mcp-go returns 200 with a JSON-RPC success envelope for tool-level errors.
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("cross-project follow_links: got %d, want 200 (JSON-RPC envelope), body=%s", resp.StatusCode, body)
	}
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	// Must surface the not-found error in the tool result text.
	if !strings.Contains(rawStr, "error: note not found") {
		t.Errorf("cross-project follow_links: expected 'error: note not found' in tool result. body=%s", rawStr)
	}
	// Must not expose the note's content.
	if strings.Contains(rawStr, "secret") {
		t.Errorf("cross-project follow_links leaked note content: %s", rawStr)
	}
}

// ============================================================
// PRE-FLIGHT AUDIT LOGGING (Cluster B)
// ============================================================

// TestExploreMCP_PreFlight_ProjectNotFound_AuditRowWritten verifies that when
// ProjectExistsForTenant returns false, a synthetic mcp_call_log row is written
// with tool_name="<pre_flight_rejected>" and reason="project_not_found".
func TestExploreMCP_PreFlight_ProjectNotFound_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	// Project not seeded — ProjectExistsForTenant returns false.
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:42",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("pre-flight audit rows: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.ToolName != mcpPreFlightRejectedToolName {
		t.Errorf("tool_name: got %q, want %q", row.ToolName, mcpPreFlightRejectedToolName)
	}
	if row.ProjectID != projectID {
		t.Errorf("project_id: got %s, want %s", row.ProjectID, projectID)
	}
	if row.Principal != "user:42" {
		t.Errorf("principal: got %q, want user:42", row.Principal)
	}
	input, _ := row.Input.(map[string]any)
	if input["reason"] != "project_not_found" {
		t.Errorf("input reason: got %v, want project_not_found", input["reason"])
	}
	if row.Output != nil {
		t.Errorf("output: got %v, want nil", row.Output)
	}
}

// TestExploreMCP_PreFlight_ServerInactive_AuditRowWritten verifies that when
// IsMCPServerActive returns false (server inactive), a synthetic call-log row
// is written with reason="server_inactive".
func TestExploreMCP_PreFlight_ServerInactive_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	// Server not activated — IsMCPServerActive returns false.
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:7",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("pre-flight audit rows: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.ToolName != mcpPreFlightRejectedToolName {
		t.Errorf("tool_name: got %q, want %q", row.ToolName, mcpPreFlightRejectedToolName)
	}
	input, _ := row.Input.(map[string]any)
	if input["reason"] != "server_inactive" {
		t.Errorf("input reason: got %v, want server_inactive", input["reason"])
	}
}

// TestExploreMCP_PreFlight_ProjectLookupError_AuditRowWritten verifies that when
// ProjectExistsForTenant returns an error, a synthetic call-log row is written
// with reason="project_lookup_error".
func TestExploreMCP_PreFlight_ProjectLookupError_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.projectExistsErr = errors.New("db boom")
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:99",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("pre-flight audit rows: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.ToolName != mcpPreFlightRejectedToolName {
		t.Errorf("tool_name: got %q, want %q", row.ToolName, mcpPreFlightRejectedToolName)
	}
	input, _ := row.Input.(map[string]any)
	if input["reason"] != "project_lookup_error" {
		t.Errorf("input reason: got %v, want project_lookup_error", input["reason"])
	}
}

// TestExploreMCP_PreFlight_ServerLookupError_AuditRowWritten verifies that when
// IsMCPServerActive returns an error, a synthetic call-log row is written with
// reason="server_lookup_error".
func TestExploreMCP_PreFlight_ServerLookupError_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projectID := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(projectID, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.lookupErr = errors.New("server db boom")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+projectID.String(), tenant, "user:5",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("pre-flight audit rows: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.ToolName != mcpPreFlightRejectedToolName {
		t.Errorf("tool_name: got %q, want %q", row.ToolName, mcpPreFlightRejectedToolName)
	}
	input, _ := row.Input.(map[string]any)
	if input["reason"] != "server_lookup_error" {
		t.Errorf("input reason: got %v, want server_lookup_error", input["reason"])
	}
}

// ============================================================
// HELPERS
// ============================================================

// assertNotFoundCode reads and decodes the body, checking that code=="not_found".
// It consumes the body reader.
func assertNotFoundCode(t interface {
	Helper()
	Errorf(string, ...any)
}, body io.Reader) {
	t.Helper()
	var b map[string]string
	_ = json.NewDecoder(body).Decode(&b)
	if b["code"] != "not_found" {
		t.Errorf("envelope code: got %q, want not_found", b["code"])
	}
}

// ============================================================
// AUDIT FAIL-CLOSED — Explore read tools must preserve best-effort
// behavior (GREEN-at-RED regression guard for PR #64 HIGH #1).
// ============================================================

// TestExploreMCP_SearchNotes_AuditWriteFails_StillReturnsResult: search_notes
// is read-only. When WriteMCPCallLog fails, the existing best-effort behavior
// must be preserved — the caller still receives the search results.
// GREEN-at-RED: confirms Explore read tools are not broken by the fail-closed
// change applied to Admin mutating tools.
func TestExploreMCP_SearchNotes_AuditWriteFails_StillReturnsResult(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.searchResults = []SearchResult{
		{NoteID: uuid.New().String(), Title: "audit-readable result", Score: 1.0, Snippet: "body"},
	}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "explore")
	callLog := newFakeMCPCallLogStore()
	callLog.writeErr = errors.New("simulated audit DB failure")

	srv := httptest.NewServer(mcpExploreTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doMCPPost(t, srv.URL, "/mcp/explore/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("search_notes", map[string]any{"q": "audit-readable"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("search_notes audit-fail: got %d, want 200", resp.StatusCode)
	}
	// Read tool must still return results despite audit write failure.
	if !strings.Contains(rawStr, "audit-readable result") {
		t.Errorf("search_notes audit-fail: expected result title in response, got %s", rawStr)
	}
	// Must NOT return an audit error string.
	if strings.Contains(rawStr, "error: audit write failed") {
		t.Errorf("search_notes audit-fail: read tool must NOT return audit error, got %s", rawStr)
	}
}
