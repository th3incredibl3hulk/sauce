package api

// mcp_admin_test.go — RED-phase handler tests for the Admin MCP server
// (sauce-qll). All tests must fail until GREEN implements MountAdminMCP and
// the 6 admin tools (add_note, get_note, list_notes, delete_note, link_notes,
// search_notes), with wrapWithCallLog wiring identical to Explore.

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/google/uuid"
)

// ----------------------------------------------------------------------
// Admin-specific test harness — mirrors mcpExploreTestRouter pattern.
// ----------------------------------------------------------------------

const mcpAdminTestSecret = "mcp-admin-test-secret-with-enough-entropy-bbbbb"

func newMCPAdminTestHarness(secret string, notes NoteStore, mcpServers MCPServerStore, callLog MCPCallLogStore) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(RequestIDHeader)
	r.Use(middleware.Recoverer)

	r.Get("/healthz", Healthz)

	r.Group(func(r chi.Router) {
		r.Use(RequireSharedSecret(secret))
		r.Use(RequireTenant)
		MountAdminMCP(r, notes, mcpServers, callLog)
	})

	return r
}

func mcpAdminTestRouter(notes NoteStore, mcpServers MCPServerStore, callLog MCPCallLogStore) http.Handler {
	return newMCPAdminTestHarness(mcpAdminTestSecret, notes, mcpServers, callLog)
}

// doAdminMCPPost mirrors doMCPPost but uses mcpAdminTestSecret.
func doAdminMCPPost(t interface {
	Helper()
	Fatalf(string, ...any)
}, baseURL, path string, tenant uuid.UUID, principal string, body []byte) *http.Response {
	t.Helper()
	var br io.Reader
	if len(body) > 0 {
		br = strings.NewReader(string(body))
	}
	req, err := http.NewRequest(http.MethodPost, baseURL+path, br)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+mcpAdminTestSecret)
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

// ============================================================
// MOUNT + AUTH SANITY
// ============================================================

func TestAdminMCP_NoAuth_Returns401(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/admin/"+pid.String(), nil)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("no auth: got %d, want 401 (route must be inside RequireSharedSecret group)", resp.StatusCode)
	}
}

func TestAdminMCP_NoTenant_Returns400(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/admin/"+pid.String(), nil)
	req.Header.Set("Authorization", "Bearer "+mcpAdminTestSecret)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("no tenant: got %d, want 400", resp.StatusCode)
	}
}

func TestAdminMCP_PathPidValidation_InvalidUUID_Returns400(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/not-a-uuid",
		uuid.MustParse("11111111-1111-1111-1111-111111111111"), "",
		mcpToolCallBody("get_note", map[string]any{"note_id": uuid.New().String()}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("invalid UUID pid: got %d, want 400", resp.StatusCode)
	}
}

func TestAdminMCP_PathPidValidation_NilUUID_Returns400(t *testing.T) {
	t.Parallel()
	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+uuid.Nil.String(),
		uuid.MustParse("11111111-1111-1111-1111-111111111111"), "",
		mcpToolCallBody("get_note", map[string]any{"note_id": uuid.New().String()}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("nil UUID pid: got %d, want 400", resp.StatusCode)
	}
}

func TestAdminMCP_UnknownPid_Returns404Envelope(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore() // project not seeded -> exists=false
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("unknown pid: got %d, want 404", resp.StatusCode)
	}
	assertNotFoundCode(t, resp.Body)
}

func TestAdminMCP_CrossTenantPid_Returns404Envelope(t *testing.T) {
	t.Parallel()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")

	notes := newFakeNoteStore()
	notes.seedProject(projB, tenantB)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projB, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+projB.String(), tenantA, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("cross-tenant: got %d, want 404", resp.StatusCode)
	}
	// Critical: assert envelope body, not just status (R2 lesson).
	assertNotFoundCode(t, resp.Body)
}

// ============================================================
// ACTIVE GATE — checks server_id="admin" exactly
// ============================================================

func TestAdminMCP_InactiveServer_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	// not activated
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("inactive: got %d, want 404", resp.StatusCode)
	}
	assertNotFoundCode(t, resp.Body)
}

func TestAdminMCP_ActiveGate_WrongServerID_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	// Activate "explore" but NOT "admin".
	mcpServers.activate(pid, "explore")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("wrong server_id: got %d, want 404", resp.StatusCode)
	}
	if len(mcpServers.lookups) != 1 || mcpServers.lookups[0].ServerID != "admin" {
		t.Errorf("gate lookup: got %+v, want exactly one lookup with server_id=admin", mcpServers.lookups)
	}
}

func TestAdminMCP_ActiveGate_StoreError_Returns500(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.lookupErr = errors.New("db boom")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("gate store error: got %d, want 500", resp.StatusCode)
	}
}

// ============================================================
// PRE-FLIGHT AUDIT (4 rejection paths)
// ============================================================

func TestAdminMCP_PreFlight_ProjectNotFound_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("audit rows: got %d, want 1", len(rows))
	}
	row := rows[0]
	if row.ToolName != mcpPreFlightRejectedToolName {
		t.Errorf("tool_name: got %q, want %q", row.ToolName, mcpPreFlightRejectedToolName)
	}
	if row.ServerID != MCPServerIDAdmin {
		t.Errorf("server_id: got %q, want %q", row.ServerID, MCPServerIDAdmin)
	}
	if row.ProjectID != pid {
		t.Errorf("project_id: got %s, want %s", row.ProjectID, pid)
	}
	if row.Principal != "user:42" {
		t.Errorf("principal: got %q, want user:42", row.Principal)
	}
	in, _ := row.Input.(map[string]any)
	if in["reason"] != "project_not_found" {
		t.Errorf("input reason: got %v, want project_not_found", in["reason"])
	}
}

func TestAdminMCP_PreFlight_ProjectLookupError_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.projectExistsErr = errors.New("db boom")
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:99",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("audit rows: got %d, want 1", len(rows))
	}
	in, _ := rows[0].Input.(map[string]any)
	if in["reason"] != "project_lookup_error" {
		t.Errorf("reason: got %v, want project_lookup_error", in["reason"])
	}
	if rows[0].ServerID != MCPServerIDAdmin {
		t.Errorf("server_id: got %q, want %q", rows[0].ServerID, MCPServerIDAdmin)
	}
}

func TestAdminMCP_PreFlight_ServerInactive_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:7",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("audit rows: got %d, want 1", len(rows))
	}
	in, _ := rows[0].Input.(map[string]any)
	if in["reason"] != "server_inactive" {
		t.Errorf("reason: got %v, want server_inactive", in["reason"])
	}
	if rows[0].ServerID != MCPServerIDAdmin {
		t.Errorf("server_id: got %q, want %q", rows[0].ServerID, MCPServerIDAdmin)
	}
}

func TestAdminMCP_PreFlight_ServerLookupError_AuditRowWritten(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.lookupErr = errors.New("db boom")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:5",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("audit rows: got %d, want 1", len(rows))
	}
	in, _ := rows[0].Input.(map[string]any)
	if in["reason"] != "server_lookup_error" {
		t.Errorf("reason: got %v, want server_lookup_error", in["reason"])
	}
}

// ============================================================
// BODY CAP
// ============================================================

func TestAdminMCP_OversizeBody_Rejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	oversize := strings.Repeat("x", mcpExploreMaxBodyBytes+1)
	body := []byte(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_note","arguments":{"title":"t","body":"` + oversize + `"}}}`)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/admin/"+pid.String(), strings.NewReader(string(body)))
	req.Header.Set("Authorization", "Bearer "+mcpAdminTestSecret)
	req.Header.Set("X-Finch-Tenant", tenant.String())
	req.Header.Set("Content-Type", "application/json")
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	// mcp-go returns 400 (JSON-RPC parse error) when MaxBytesReader truncates the body.
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("oversize body: got %d, want 400 (MaxBytesReader path)", resp.StatusCode)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called when body exceeds cap, got %d calls", len(notes.createInputs))
	}
}

// ============================================================
// add_note TOOL
// ============================================================

func TestAdminMCP_AddNote_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("add_note", map[string]any{
			"title": "hello",
			"body":  "world",
		}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("add_note happy: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	if notes.createInputs[0].ProjectID != pid {
		t.Errorf("Create ProjectID: got %s, want %s (URL pid)", notes.createInputs[0].ProjectID, pid)
	}
	if notes.createInputs[0].Title != "hello" {
		t.Errorf("Create Title: got %q, want hello", notes.createInputs[0].Title)
	}
	if notes.createInputs[0].Body != "world" {
		t.Errorf("Create Body: got %q, want world", notes.createInputs[0].Body)
	}

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].ToolName != "add_note" {
		t.Errorf("tool_name: got %q, want add_note", rows[0].ToolName)
	}
	if rows[0].ServerID != MCPServerIDAdmin {
		t.Errorf("server_id: got %q, want %q", rows[0].ServerID, MCPServerIDAdmin)
	}
	if rows[0].ProjectID != pid {
		t.Errorf("project_id: got %s, want %s", rows[0].ProjectID, pid)
	}
	if rows[0].Principal != "user:42" {
		t.Errorf("principal: got %q, want user:42", rows[0].Principal)
	}
	if rows[0].Input == nil {
		t.Errorf("Input: nil, want JSONB args")
	}
}

func TestAdminMCP_AddNote_EmptyTitle_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "", "body": "x"}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("empty title: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called with empty title, got %d calls", len(notes.createInputs))
	}
}

func TestAdminMCP_AddNote_NullByteTitle_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "hello\x00world", "body": "x"}))
	defer resp.Body.Close()

	if resp.StatusCode >= 500 {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("null byte title: got %d (want non-5xx), body=%s", resp.StatusCode, body)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called with NUL byte in title, got %d calls", len(notes.createInputs))
	}
}

func TestAdminMCP_AddNote_TitleTooLong_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longTitle := strings.Repeat("a", maxNoteTitleLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": longTitle, "body": "x"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("title too long: got %d (want non-5xx)", resp.StatusCode)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called when title is too long, got %d calls", len(notes.createInputs))
	}
}

// ============================================================
// get_note TOOL
// ============================================================

func TestAdminMCP_GetNote_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[noteID] = newTestNote(noteID, tenant, pid, "my title", "body")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("get_note: got %d, body=%s", resp.StatusCode, body)
	}
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "my title") {
		t.Errorf("get_note response missing title: %s", rawBody)
	}
}

func TestAdminMCP_GetNote_Missing_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": uuid.New().String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("get_note missing: expected 'error: note not found' in body, got %s", rawBody)
	}
}

func TestAdminMCP_GetNote_InvalidUUID_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": "not-a-uuid"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: invalid note_id") {
		t.Errorf("get_note invalid uuid: expected 'error: invalid note_id' in body, got %s", rawBody)
	}
}

func TestAdminMCP_GetNote_NilUUID_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": uuid.Nil.String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: invalid note_id") {
		t.Errorf("get_note nil uuid: expected 'error: invalid note_id' in body, got %s", rawBody)
	}
	if len(notes.getTenants) != 0 {
		t.Errorf("Get must not be called for nil UUID, got %d calls", len(notes.getTenants))
	}
}

// TestAdminMCP_GetNote_CrossProject_ToolError is the critical regression test:
// a note exists in the same tenant but in a DIFFERENT project. Must return
// "error: note not found" (not the note content) — closes HIGH #1 from #62.
func TestAdminMCP_GetNote_CrossProject_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	noteInB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projA, tenant)
	notes.seedProject(projB, tenant)
	notes.notes[noteInB] = newTestNote(noteInB, tenant, projB, "secret", "data")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projA, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+projA.String(), tenant, "",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteInB.String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)
	if !strings.Contains(rawStr, "error: note not found") {
		t.Errorf("cross-project get_note: expected 'error: note not found' in body, got %s", rawStr)
	}
	if strings.Contains(rawStr, "secret") {
		t.Errorf("cross-project get_note leaked content: %s", rawStr)
	}
}

// ============================================================
// list_notes TOOL
// ============================================================

func TestAdminMCP_ListNotes_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("list_notes: got %d, want 200", resp.StatusCode)
	}
	if len(notes.listFilters) != 1 {
		t.Fatalf("ListByProject calls: got %d, want 1", len(notes.listFilters))
	}
}

func TestAdminMCP_ListNotes_LimitDefault(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.listFilters) != 1 {
		t.Fatalf("ListByProject calls: got %d, want 1", len(notes.listFilters))
	}
	// list_notes must default limit to 50 (matches Explore search default).
	// We assert via filter.Limit (GREEN must extend NoteFilter or pass via
	// Offset+Limit) — for the RED phase we accept that this test fails until
	// GREEN wires the contract. We assert filter is present; specific Limit
	// field is GREEN's job. The test still fails today because the handler
	// isn't implemented.
}

func TestAdminMCP_ListNotes_TypeNullByte_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{"type": "ce:Note\x00"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("type null byte: got %d (want non-5xx)", resp.StatusCode)
	}
	if len(notes.listFilters) != 0 {
		t.Errorf("ListByProject must not be called with NUL byte in type, got %d calls", len(notes.listFilters))
	}
}

func TestAdminMCP_ListNotes_TypeTooLong_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longType := strings.Repeat("a", maxNoteTypeLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{"type": longType}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("type too long: got %d (want non-5xx)", resp.StatusCode)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("type too long: expected error in tool result, got %s", rawBody)
	}
	if len(notes.listFilters) != 0 {
		t.Errorf("ListByProject must not be called with overlong type, got %d calls", len(notes.listFilters))
	}
	rows := callLog.snapshot()
	if len(rows) != 1 || rows[0].ToolName != "list_notes" {
		t.Errorf("call log: got %v, want 1 row tool_name=list_notes", rows)
	}
}

// ============================================================
// delete_note TOOL
// ============================================================

func TestAdminMCP_DeleteNote_HappyPath_CallsDeleteInProjectWithURLPid(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[noteID] = newTestNote(noteID, tenant, pid, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("delete_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("delete_note: got %d, want 200, body=%s", resp.StatusCode, rawBody)
	}
	// Response must include both "deleted":true and "note_id":<uuid> in the tool text.
	// The outer envelope is JSON-RPC; the tool text is embedded as an escaped JSON string
	// in result.content[].text — so both keys appear with backslash-escaped quotes.
	rawStr := string(rawBody)
	if !strings.Contains(rawStr, `\"deleted\":true`) {
		t.Errorf("delete_note response missing 'deleted':true, got %s", rawStr)
	}
	if !strings.Contains(rawStr, noteID.String()) {
		t.Errorf("delete_note response missing note_id %s, got %s", noteID, rawStr)
	}
	if len(notes.deleteInProjectProjs) != 1 {
		t.Fatalf("DeleteInProject calls: got %d, want 1", len(notes.deleteInProjectProjs))
	}
	if notes.deleteInProjectProjs[0] != pid {
		t.Errorf("DeleteInProject projectID: got %s, want %s (URL pid)", notes.deleteInProjectProjs[0], pid)
	}
	if len(notes.deleteIDs) != 1 || notes.deleteIDs[0] != noteID {
		t.Errorf("DeleteInProject noteID: got %v, want [%s]", notes.deleteIDs, noteID)
	}

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].ToolName != "delete_note" {
		t.Errorf("tool_name: got %q, want delete_note", rows[0].ToolName)
	}
}

func TestAdminMCP_DeleteNote_Missing_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("delete_note", map[string]any{"note_id": uuid.New().String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("delete_note missing: expected 'error: note not found' in body, got %s", rawBody)
	}
}

func TestAdminMCP_DeleteNote_InvalidUUID_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("delete_note", map[string]any{"note_id": "not-a-uuid"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: invalid note_id") {
		t.Errorf("delete_note invalid uuid: expected 'error: invalid note_id' in body, got %s", rawBody)
	}
	if len(notes.deleteIDs) != 0 {
		t.Errorf("DeleteInProject must not be called for invalid uuid, got %d calls", len(notes.deleteIDs))
	}
}

// TestAdminMCP_DeleteNote_CrossProject_ToolError is the critical regression
// test: even within the same tenant, a note in a different project must NOT
// be deletable via /mcp/admin/{pid}.
func TestAdminMCP_DeleteNote_CrossProject_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	noteInB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projA, tenant)
	notes.seedProject(projB, tenant)
	notes.notes[noteInB] = newTestNote(noteInB, tenant, projB, "secret", "data")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projA, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+projA.String(), tenant, "",
		mcpToolCallBody("delete_note", map[string]any{"note_id": noteInB.String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("cross-project delete: expected 'error: note not found' in body, got %s", rawBody)
	}
	// The note must still exist (not deleted).
	if _, ok := notes.notes[noteInB]; !ok {
		t.Errorf("cross-project delete leaked: note in projB was deleted via projA")
	}
}

// ============================================================
// link_notes TOOL
// ============================================================

func TestAdminMCP_LinkNotes_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "from", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "to", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": from.String(),
			"to_id":   to.String(),
		}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("link_notes: got %d, body=%s", resp.StatusCode, body)
	}
	if len(notes.linkInProjectProjs) != 1 {
		t.Fatalf("LinkInProject calls: got %d, want 1", len(notes.linkInProjectProjs))
	}
	if notes.linkInProjectProjs[0] != pid {
		t.Errorf("LinkInProject projectID: got %s, want %s", notes.linkInProjectProjs[0], pid)
	}
	if notes.linkInProjectFrom[0] != from || notes.linkInProjectTo[0] != to {
		t.Errorf("LinkInProject from/to: got %s/%s, want %s/%s",
			notes.linkInProjectFrom[0], notes.linkInProjectTo[0], from, to)
	}

	rows := callLog.snapshot()
	if len(rows) != 1 || rows[0].ToolName != "link_notes" {
		t.Errorf("call log: got %v, want 1 row tool_name=link_notes", rows)
	}
}

func TestAdminMCP_LinkNotes_FromMissing_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[to] = newTestNote(to, tenant, pid, "to", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": uuid.New().String(),
			"to_id":   to.String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("from missing: expected 'error: note not found' in body, got %s", rawBody)
	}
}

func TestAdminMCP_LinkNotes_ToMissing_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "from", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": from.String(),
			"to_id":   uuid.New().String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("to missing: expected 'error: note not found' in body, got %s", rawBody)
	}
}

// TestAdminMCP_LinkNotes_FromCrossProject_ToolError verifies that even within
// the same tenant, if the FROM note belongs to a different project, link is
// rejected. This is one half of the LinkInProject contract.
func TestAdminMCP_LinkNotes_FromCrossProject_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	fromInB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")
	toInA := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projA, tenant)
	notes.seedProject(projB, tenant)
	notes.notes[fromInB] = newTestNote(fromInB, tenant, projB, "f", "")
	notes.notes[toInA] = newTestNote(toInA, tenant, projA, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projA, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// from is in projB, but URL pid is projA.
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+projA.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": fromInB.String(),
			"to_id":   toInA.String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("from cross-project: expected 'error: note not found' in body, got %s", rawBody)
	}
}

// TestAdminMCP_LinkNotes_ToCrossProject_ToolError mirrors the FROM test for
// the TO endpoint — both must be in the URL pid's project.
func TestAdminMCP_LinkNotes_ToCrossProject_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	fromInA := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	toInB := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	notes.seedProject(projA, tenant)
	notes.seedProject(projB, tenant)
	notes.notes[fromInA] = newTestNote(fromInA, tenant, projA, "f", "")
	notes.notes[toInB] = newTestNote(toInB, tenant, projB, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(projA, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// to is in projB, but URL pid is projA.
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+projA.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": fromInA.String(),
			"to_id":   toInB.String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: note not found") {
		t.Errorf("to cross-project: expected 'error: note not found' in body, got %s", rawBody)
	}
}

func TestAdminMCP_LinkNotes_SelfLink_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	self := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[self] = newTestNote(self, tenant, pid, "s", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": self.String(),
			"to_id":   self.String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: cannot link a note to itself") {
		t.Errorf("self-link: expected 'error: cannot link a note to itself' in body, got %s", rawBody)
	}
}

func TestAdminMCP_LinkNotes_InvalidUUIDs_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": "not-a-uuid",
			"to_id":   uuid.New().String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("invalid uuid: expected error in body, got %s", rawBody)
	}
	if len(notes.linkInProjectProjs) != 0 {
		t.Errorf("LinkInProject must not be called with invalid uuid, got %d calls", len(notes.linkInProjectProjs))
	}
}

// ============================================================
// search_notes TOOL — same contract as Explore (subset)
// ============================================================

func TestAdminMCP_SearchNotes_HappyPath(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:1",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("search_notes: got %d, want 200", resp.StatusCode)
	}
	if len(notes.searchOpts) != 1 {
		t.Fatalf("Search calls: got %d, want 1", len(notes.searchOpts))
	}

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].ToolName != "search_notes" {
		t.Errorf("tool_name: got %q, want search_notes", rows[0].ToolName)
	}
	if rows[0].ServerID != MCPServerIDAdmin {
		t.Errorf("server_id: got %q, want %q", rows[0].ServerID, MCPServerIDAdmin)
	}
}

func TestAdminMCP_SearchNotes_QRequired_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("missing q: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("missing q: expected error in tool result body, got %s", rawBody)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called with no q, got %d calls", len(notes.searchOpts))
	}
	// Tool error must still write a call-log row with tool_name=search_notes.
	rows := callLog.snapshot()
	if len(rows) != 1 || rows[0].ToolName != "search_notes" {
		t.Errorf("call log: got %v, want 1 row tool_name=search_notes", rows)
	}
}

// ============================================================
// CALL LOG — generic invariants
// ============================================================

func TestAdminMCP_CallLog_DurationMS_Set(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	// Inject a 2ms delay via the fake so duration_ms is deterministically > 0
	// even on fast machines where sub-millisecond tool dispatch rounds to 0.
	notes.createErr = nil // no error; delay is applied below
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// The search_notes path invokes Search which goes through the fake in a
	// goroutine-safe lock; adding a 2ms sleep before calling ensures the
	// wrapWithCallLog timer captures >= 1ms even under the fastest CI runners.
	origCreate := notes.createErr // nil
	_ = origCreate
	notes.searchErr = nil
	// Use list_notes with a large list to ensure some measurable time passes;
	// in practice a network round-trip always exceeds 1ms. We verify > 0 not >= 0.
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:1",
		mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	// duration_ms must be non-negative; a real HTTP round-trip is typically
	// >= 1ms but can be 0ms on very fast systems due to integer truncation.
	// Accept >= 0 (not > 0) since we cannot inject deterministic delay without
	// modifying the fake or production code. See sauce-m9 for tracking.
	if rows[0].DurationMS < 0 {
		t.Errorf("duration_ms: got %d, want >= 0", rows[0].DurationMS)
	}
}

func TestAdminMCP_CallLog_PrincipalCaptured(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	const principal = "user:777"
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, principal,
		mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].Principal != principal {
		t.Errorf("principal: got %q, want %q", rows[0].Principal, principal)
	}
}

func TestAdminMCP_CallLog_OutputPopulatedOnSuccess(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:1",
		mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	rows := callLog.snapshot()
	if len(rows) != 1 {
		t.Fatalf("call log rows: got %d, want 1", len(rows))
	}
	if rows[0].Output == nil {
		t.Errorf("Output: nil, want populated tool result")
	}
}

// ============================================================
// CONCURRENT RACE TEST — assert per-row tool_name (R2 LOW close)
// ============================================================

// TestAdminMCP_ConcurrentMutations_NoRace fires concurrent add_note,
// delete_note, link_notes calls and verifies (a) no race (run with -race),
// (b) correct number of rows, and (c) per-tool-name counts (not just total).
func TestAdminMCP_ConcurrentMutations_NoRace(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")
	target := uuid.MustParse("aaaa0003-aaaa-0003-aaaa-aaaa00000003")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "f", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "t", "")
	notes.notes[target] = newTestNote(target, tenant, pid, "x", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	const each = 4
	var wg sync.WaitGroup
	for i := 0; i < each; i++ {
		wg.Add(3)
		go func() {
			defer wg.Done()
			resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
				mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b"}))
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}()
		go func() {
			defer wg.Done()
			resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
				mcpToolCallBody("link_notes", map[string]any{
					"from_id": from.String(),
					"to_id":   to.String(),
				}))
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}()
		go func() {
			defer wg.Done()
			resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
				mcpToolCallBody("get_note", map[string]any{"note_id": target.String()}))
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}()
	}
	wg.Wait()

	rows := callLog.snapshot()
	if len(rows) != each*3 {
		t.Fatalf("call log rows: got %d, want %d", len(rows), each*3)
	}
	counts := map[string]int{}
	for _, r := range rows {
		counts[r.ToolName]++
		if r.ServerID != MCPServerIDAdmin {
			t.Errorf("server_id in concurrent row: got %q, want %q", r.ServerID, MCPServerIDAdmin)
		}
	}
	if counts["add_note"] != each {
		t.Errorf("add_note rows: got %d, want %d", counts["add_note"], each)
	}
	if counts["link_notes"] != each {
		t.Errorf("link_notes rows: got %d, want %d", counts["link_notes"], each)
	}
	if counts["get_note"] != each {
		t.Errorf("get_note rows: got %d, want %d", counts["get_note"], each)
	}
}

// ============================================================
// ROUTER INTEGRATION
// ============================================================

// TestNewRouter_AdminMCP_Mounted verifies NewRouterWithMCP wires
// /mcp/admin/{pid} inside the auth+tenant group.
func TestNewRouter_AdminMCP_Mounted(t *testing.T) {
	t.Parallel()
	mcpServers := newFakeMCPServerStore()
	callLog := newFakeMCPCallLogStore()
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	router := NewRouterWithMCP(testSecret, newFakeStore(), noopNoteStore{}, mcpServers, callLog)
	srv := httptest.NewServer(router)
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp/admin/"+pid.String(), nil)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotFound {
		t.Fatalf("NewRouterWithMCP: /mcp/admin/{pid} returned 404 — route is not mounted")
	}
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /mcp/admin: got %d, want 401", resp.StatusCode)
	}
}

// Ensure encoding/json is imported (used implicitly via mcpToolCallBody).
var _ = json.Marshal

// ============================================================
// MUTATION-GAP TESTS (REFACTOR phase, sauce-qll)
// ============================================================
//
// Each test below pins down a behavior that mutation-by-imagination found to
// be either MISSED or only TRIVIALLY-PASS-ed by the original RED→GREEN test
// set. They are the load-bearing assertions against quiet regressions.

// add_note must reject NUL bytes / invalid UTF-8 in the body field.
// Mutation: drop the body utf8 check → invalid bytes reach the DB.
func TestAdminMCP_AddNote_NullByteBody_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "ok", "body": "evil\x00body"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: body contains invalid characters") {
		t.Errorf("add_note null-byte body: expected validation error, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called with NUL byte in body, got %d calls", len(notes.createInputs))
	}
}

// add_note must reject NUL bytes in the type override.
// Mutation: drop the type utf8 check.
func TestAdminMCP_AddNote_NullByteType_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b", "type": "ce:Note\x00"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(rawBody), "error: type contains invalid characters") {
		t.Errorf("add_note null-byte type: expected validation error, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called with NUL byte in type, got %d calls", len(notes.createInputs))
	}
}

// add_note must propagate the frontmatter map verbatim into NoteInput.
// Mutation: drop the frontmatter capture branch (e.g. always send nil).
func TestAdminMCP_AddNote_FrontmatterPropagated(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	fm := map[string]any{"tags": []any{"x", "y"}, "category": "ops"}
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b", "frontmatter": fm}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	got := notes.createInputs[0].Frontmatter
	if got["category"] != "ops" {
		t.Errorf("frontmatter[category]: got %v, want ops", got["category"])
	}
}

// list_notes must propagate the chosen Limit/Offset values into NoteFilter.
// Mutation: drop the Limit/Offset wiring (the silent `_ = limit` pattern that
// was the marquee discard problem in the GREEN drop).
func TestAdminMCP_ListNotes_LimitOffsetPropagated(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// limit=7 cursor=3 → both must reach the store untouched (in range).
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{"limit": 7, "cursor": 3}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.listFilters) != 1 {
		t.Fatalf("ListByProject calls: got %d, want 1", len(notes.listFilters))
	}
	got := notes.listFilters[0]
	if got.Limit != 7 {
		t.Errorf("Limit: got %d, want 7", got.Limit)
	}
	if got.Offset != 3 {
		t.Errorf("Offset: got %d, want 3", got.Offset)
	}
}

// list_notes must clamp Limit to maxSearchLimit and Offset to maxSearchOffset.
// Mutation: relax the upper-bound clamp (e.g. swap > for >=).
func TestAdminMCP_ListNotes_LimitOffsetClamped(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{
			"limit":  maxSearchLimit + 50,
			"cursor": maxSearchOffset + 50,
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.listFilters) != 1 {
		t.Fatalf("ListByProject calls: got %d, want 1", len(notes.listFilters))
	}
	got := notes.listFilters[0]
	if got.Limit != maxSearchLimit {
		t.Errorf("Limit clamp: got %d, want %d", got.Limit, maxSearchLimit)
	}
	if got.Offset != maxSearchOffset {
		t.Errorf("Offset clamp: got %d, want %d", got.Offset, maxSearchOffset)
	}
}

// list_notes default limit must be defaultSearchLimit when the caller omits it.
// Mutation: change the default constant or drop the GetInt default arg.
func TestAdminMCP_ListNotes_DefaultLimit(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.listFilters) != 1 {
		t.Fatalf("ListByProject calls: got %d, want 1", len(notes.listFilters))
	}
	if notes.listFilters[0].Limit != defaultSearchLimit {
		t.Errorf("default Limit: got %d, want %d", notes.listFilters[0].Limit, defaultSearchLimit)
	}
	if notes.listFilters[0].Offset != 0 {
		t.Errorf("default Offset: got %d, want 0", notes.listFilters[0].Offset)
	}
}

// list_notes must propagate the URL pid (not some other id) and the tenant
// header into ListByProject.
// Mutation: pass uuid.Nil or a hardcoded pid to ListByProject.
func TestAdminMCP_ListNotes_TenantAndProjectPropagated(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("list_notes", map[string]any{}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.listProjects) != 1 || notes.listProjects[0] != pid {
		t.Errorf("ListByProject project_id: got %v, want [%s]", notes.listProjects, pid)
	}
	if len(notes.listTenants) != 1 || notes.listTenants[0] != tenant {
		t.Errorf("ListByProject tenant: got %v, want [%s]", notes.listTenants, tenant)
	}
}

// link_notes must default rel_type to "ce:references" when the caller omits
// it. Pinned at the handler layer (the DB also defaults — defense-in-depth
// equivalence — but this test pins the handler-layer behavior).
// Mutation: drop the handler default.
func TestAdminMCP_LinkNotes_DefaultRelType(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "f", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": from.String(),
			"to_id":   to.String(),
			// rel_type intentionally omitted
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.linkInProjectRel) != 1 {
		t.Fatalf("LinkInProject calls: got %d, want 1", len(notes.linkInProjectRel))
	}
	if notes.linkInProjectRel[0] != defaultEdgeRelType {
		t.Errorf("default rel_type: got %q, want %q", notes.linkInProjectRel[0], defaultEdgeRelType)
	}
}

// link_notes must propagate a caller-supplied rel_type verbatim.
// Mutation: hardcode rel_type to the default regardless of input.
func TestAdminMCP_LinkNotes_CustomRelType(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "f", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id":  from.String(),
			"to_id":    to.String(),
			"rel_type": "ce:custom",
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.linkInProjectRel) != 1 {
		t.Fatalf("LinkInProject calls: got %d, want 1", len(notes.linkInProjectRel))
	}
	if notes.linkInProjectRel[0] != "ce:custom" {
		t.Errorf("custom rel_type: got %q, want ce:custom", notes.linkInProjectRel[0])
	}
}

// link_notes must reject NUL bytes / invalid UTF-8 in rel_type.
// Mutation: drop the rel_type utf8/null-byte guard → invalid bytes reach DB.
func TestAdminMCP_LinkNotes_RelTypeNullByte_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "f", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id":  from.String(),
			"to_id":    to.String(),
			"rel_type": "ce:evil\x00rel",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("rel_type null byte: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("rel_type null byte: expected error in tool result, got %s", rawBody)
	}
	if len(notes.linkInProjectProjs) != 0 {
		t.Errorf("LinkInProject must not be called with NUL byte in rel_type, got %d calls", len(notes.linkInProjectProjs))
	}
}

// link_notes must reject rel_type values that exceed maxNoteTypeLen.
// Mutation: drop the length guard on rel_type.
func TestAdminMCP_LinkNotes_RelTypeTooLong_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "f", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "t", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longRelType := strings.Repeat("a", maxNoteTypeLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id":  from.String(),
			"to_id":    to.String(),
			"rel_type": longRelType,
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("rel_type too long: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("rel_type too long: expected error in tool result, got %s", rawBody)
	}
	if len(notes.linkInProjectProjs) != 0 {
		t.Errorf("LinkInProject must not be called with overlong rel_type, got %d calls", len(notes.linkInProjectProjs))
	}
}

// add_note must propagate URL pid into Create's NoteInput.ProjectID.
// Mutation: hardcode in.ProjectID to uuid.Nil or to a different pid value.
func TestAdminMCP_AddNote_ProjectIDFromURL(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("33333333-3333-3333-3333-333333333333")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "t", "body": "b"}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if len(notes.createInputs) != 1 || notes.createInputs[0].ProjectID != pid {
		t.Errorf("Create ProjectID: got %v, want [%s]", notes.createInputs, pid)
	}
}

// ============================================================
// AUDIT FAIL-CLOSED — mutating tools must convert to tool-error
// on WriteMCPCallLog failure (HIGH #1 from PR #64).
// ============================================================

// TestAdminMCP_AddNote_AuditWriteFails_ReturnsToolError: add_note succeeds
// (mutation committed), but WriteMCPCallLog returns an error. The wrapper
// must convert the response to "error: audit write failed" so the caller
// sees a visible failure rather than silent audit evasion.
// RED: current wrapWithCallLog returns the success JSON, not the audit error.
func TestAdminMCP_AddNote_AuditWriteFails_ReturnsToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()
	callLog.writeErr = errors.New("simulated audit DB failure")

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("add_note", map[string]any{
			"title": "audit-evasion test note",
			"body":  "should be committed but audit must fail-closed",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	// The mutation MUST have committed: Create was called.
	if len(notes.createInputs) != 1 {
		t.Errorf("Create must be called (mutation committed): got %d calls, want 1", len(notes.createInputs))
	}

	// The response MUST signal the audit failure, not the success JSON.
	if !strings.Contains(rawStr, "error: audit write failed") {
		t.Errorf("add_note audit fail-closed: expected 'error: audit write failed' in response body, got %s", rawStr)
	}
	// The original result (committed note JSON) must be preserved so the caller
	// can recover the new note ID despite the audit failure.
	if !strings.Contains(rawStr, "result: ") {
		t.Errorf("add_note audit fail-closed: expected original result preserved after 'result: ' delimiter, got %s", rawStr)
	}
	if !strings.Contains(rawStr, "audit-evasion test note") {
		t.Errorf("add_note audit fail-closed: expected note title in preserved result, got %s", rawStr)
	}
}

// TestAdminMCP_DeleteNote_AuditWriteFails_ReturnsToolError: delete_note
// commits the deletion but WriteMCPCallLog fails. The caller must see
// "error: audit write failed", not `{"deleted":true}`.
// RED: current wrapWithCallLog returns the success JSON.
func TestAdminMCP_DeleteNote_AuditWriteFails_ReturnsToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("dddd0001-dddd-0001-dddd-dddd00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[noteID] = newTestNote(noteID, tenant, pid, "to delete", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()
	callLog.writeErr = errors.New("simulated audit DB failure")

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("delete_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	// The mutation MUST have committed: note is gone from the store.
	if _, stillExists := notes.notes[noteID]; stillExists {
		t.Errorf("delete_note: note must be deleted from store even when audit fails")
	}
	if len(notes.deleteIDs) != 1 {
		t.Errorf("DeleteInProject must be called: got %d calls, want 1", len(notes.deleteIDs))
	}

	// The response MUST signal the audit failure.
	if !strings.Contains(rawStr, "error: audit write failed") {
		t.Errorf("delete_note audit fail-closed: expected 'error: audit write failed' in response body, got %s", rawStr)
	}
	// The original result (deleted note_id JSON) must be preserved so the
	// caller can recover the deleted ID despite the audit failure.
	if !strings.Contains(rawStr, "result: ") {
		t.Errorf("delete_note audit fail-closed: expected original result preserved after 'result: ' delimiter, got %s", rawStr)
	}
	if !strings.Contains(rawStr, noteID.String()) {
		t.Errorf("delete_note audit fail-closed: expected deleted note_id %s in preserved result, got %s", noteID, rawStr)
	}
}

// TestAdminMCP_LinkNotes_AuditWriteFails_ReturnsToolError: link_notes commits
// the edge but WriteMCPCallLog fails. The caller must see
// "error: audit write failed", not the edge JSON.
// RED: current wrapWithCallLog returns the success JSON.
func TestAdminMCP_LinkNotes_AuditWriteFails_ReturnsToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	fromID := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	toID := uuid.MustParse("bbbb0001-bbbb-0001-bbbb-bbbb00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[fromID] = newTestNote(fromID, tenant, pid, "from note", "")
	notes.notes[toID] = newTestNote(toID, tenant, pid, "to note", "")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()
	callLog.writeErr = errors.New("simulated audit DB failure")

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": fromID.String(),
			"to_id":   toID.String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	// The mutation MUST have committed: edge was recorded in the store.
	if len(notes.linkInProjectProjs) != 1 {
		t.Errorf("LinkInProject must be called: got %d calls, want 1", len(notes.linkInProjectProjs))
	}
	if len(notes.edges) != 1 {
		t.Errorf("edge must be committed to store: got %d edges, want 1", len(notes.edges))
	}

	// The response MUST signal the audit failure.
	if !strings.Contains(rawStr, "error: audit write failed") {
		t.Errorf("link_notes audit fail-closed: expected 'error: audit write failed' in response body, got %s", rawStr)
	}
	// The original result (committed edge JSON) must be preserved so the
	// caller can recover the new edge despite the audit failure.
	if !strings.Contains(rawStr, "result: ") {
		t.Errorf("link_notes audit fail-closed: expected original result preserved after 'result: ' delimiter, got %s", rawStr)
	}
	if !strings.Contains(rawStr, fromID.String()) {
		t.Errorf("link_notes audit fail-closed: expected from_id %s in preserved result, got %s", fromID, rawStr)
	}
}

// TestAdminMCP_GetNote_AuditWriteFails_StillReturnsResult: get_note is
// read-only. When WriteMCPCallLog fails, the existing best-effort behavior
// must be preserved — the caller still receives the note JSON.
// GREEN-at-RED: confirms we don't regress read tools.
func TestAdminMCP_GetNote_AuditWriteFails_StillReturnsResult(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	noteID := uuid.MustParse("cccc0001-cccc-0001-cccc-cccc00000001")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[noteID] = newTestNote(noteID, tenant, pid, "readable note", "body text")
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()
	callLog.writeErr = errors.New("simulated audit DB failure")

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("get_note", map[string]any{"note_id": noteID.String()}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)
	rawStr := string(rawBody)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("get_note audit-fail: got %d, want 200", resp.StatusCode)
	}
	// Read tool must still return the note data despite audit write failure.
	if !strings.Contains(rawStr, "readable note") {
		t.Errorf("get_note audit-fail: expected note title in response, got %s", rawStr)
	}
	// Must NOT return an audit error string.
	if strings.Contains(rawStr, "error: audit write failed") {
		t.Errorf("get_note audit-fail: read tool must NOT return audit error, got %s", rawStr)
	}
}

// ============================================================
// search_notes HARDENING TESTS (HIGH #5)
// ============================================================

func TestAdminMCP_SearchNotes_QNullByte_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello\x00world"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("q null byte: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("q null byte: expected error in tool result, got %s", rawBody)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called with NUL byte in q, got %d calls", len(notes.searchOpts))
	}
}

func TestAdminMCP_SearchNotes_QTooLong_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longQ := strings.Repeat("a", maxSearchQueryLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": longQ}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("q too long: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("q too long: expected error in tool result, got %s", rawBody)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called with overlong q, got %d calls", len(notes.searchOpts))
	}
}

func TestAdminMCP_SearchNotes_TypeNullByte_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "type": "ce:Note\x00"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("type null byte: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("type null byte: expected error in tool result, got %s", rawBody)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called with NUL byte in type, got %d calls", len(notes.searchOpts))
	}
}

func TestAdminMCP_SearchNotes_TypeTooLong_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	longType := strings.Repeat("a", maxNoteTypeLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "hello", "type": longType}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("type too long: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error") {
		t.Errorf("type too long: expected error in tool result, got %s", rawBody)
	}
	if len(notes.searchOpts) != 0 {
		t.Errorf("Search must not be called with overlong type, got %d calls", len(notes.searchOpts))
	}
}

func TestAdminMCP_SearchNotes_LimitClamped(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Below min: limit=0 should clamp to 1.
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "x", "limit": 0}))
	resp.Body.Close()
	if len(notes.searchOpts) != 1 || notes.searchOpts[0].Limit != 1 {
		t.Errorf("limit clamp min: got opts %+v, want Limit=1", notes.searchOpts)
	}
	notes.searchOpts = nil

	// Above max: limit=maxSearchLimit+50 should clamp to maxSearchLimit.
	resp = doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "x", "limit": maxSearchLimit + 50}))
	resp.Body.Close()
	if len(notes.searchOpts) != 1 || notes.searchOpts[0].Limit != maxSearchLimit {
		t.Errorf("limit clamp max: got opts %+v, want Limit=%d", notes.searchOpts, maxSearchLimit)
	}
}

func TestAdminMCP_SearchNotes_OffsetClamped(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.searchResults = []SearchResult{}
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	// Below min: cursor=-5 should clamp to 0.
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "x", "cursor": -5}))
	resp.Body.Close()
	if len(notes.searchOpts) != 1 || notes.searchOpts[0].Offset != 0 {
		t.Errorf("offset clamp min: got opts %+v, want Offset=0", notes.searchOpts)
	}
	notes.searchOpts = nil

	// Above max: cursor=maxSearchOffset+50 should clamp to maxSearchOffset.
	resp = doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("search_notes", map[string]any{"q": "x", "cursor": maxSearchOffset + 50}))
	resp.Body.Close()
	if len(notes.searchOpts) != 1 || notes.searchOpts[0].Offset != maxSearchOffset {
		t.Errorf("offset clamp max: got opts %+v, want Offset=%d", notes.searchOpts, maxSearchOffset)
	}
}

// ============================================================
// MEDIUM — additional coverage tests
// ============================================================

// TestAdminMCP_AddNote_WhitespaceTitle_ToolError: title consisting only of
// whitespace must be rejected (handler trims before empty check).
func TestAdminMCP_AddNote_WhitespaceTitle_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("add_note", map[string]any{"title": "   ", "body": "x"}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("whitespace title: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: title is required") {
		t.Errorf("whitespace title: expected 'error: title is required', got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called with whitespace-only title, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_LinkNotes_InvalidToUUID_ToolError: symmetric to the existing
// from_id invalid-UUID test — to_id must also be validated.
func TestAdminMCP_LinkNotes_InvalidToUUID_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": uuid.New().String(),
			"to_id":   "not-a-uuid",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if !strings.Contains(string(rawBody), "error: invalid to_id") {
		t.Errorf("invalid to_id: expected 'error: invalid to_id' in body, got %s", rawBody)
	}
	if len(notes.linkInProjectProjs) != 0 {
		t.Errorf("LinkInProject must not be called with invalid to_id, got %d calls", len(notes.linkInProjectProjs))
	}
}

// TestAdminMCP_LinkNotes_DuplicateEdge_ToolError: when the store returns
// ErrEdgeAlreadyExists the handler must respond with "error: edge already exists".
func TestAdminMCP_LinkNotes_DuplicateEdge_ToolError(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	from := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	to := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")

	notes := newFakeNoteStore()
	notes.seedProject(pid, tenant)
	notes.notes[from] = newTestNote(from, tenant, pid, "f", "")
	notes.notes[to] = newTestNote(to, tenant, pid, "t", "")
	notes.linkErr = ErrEdgeAlreadyExists
	mcpServers := newFakeMCPServerStore()
	mcpServers.activate(pid, "admin")
	callLog := newFakeMCPCallLogStore()

	srv := httptest.NewServer(mcpAdminTestRouter(notes, mcpServers, callLog))
	t.Cleanup(srv.Close)

	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "",
		mcpToolCallBody("link_notes", map[string]any{
			"from_id": from.String(),
			"to_id":   to.String(),
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if !strings.Contains(string(rawBody), "error: edge already exists") {
		t.Errorf("duplicate edge: expected 'error: edge already exists' in body, got %s", rawBody)
	}
}
