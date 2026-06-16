package api

// mcp_logs_test.go — handler tests for the MCP call-log read endpoints:
//
//   GET /v1/projects/{id}/mcp-logs              — paginated reverse-chron list
//   GET /v1/projects/{id}/mcp-logs/{log_id}     — single-row detail
//
// Auth + tenant middleware identical to every other route. Cross-tenant
// project ids -> 404 (never 403). Error envelopes use the package-wide
// RespondError shape: {error, code}.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
)

// doMCPLogs sends an authenticated, tenanted GET to the mcp-logs harness.
// Returns the raw response — caller is responsible for closing the body.
func doMCPLogs(t *testing.T, srv *httptest.Server, path string, tenant uuid.UUID) *http.Response {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, srv.URL+path, nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+mcpLogsTestSecret)
	if tenant != uuid.Nil {
		req.Header.Set("X-Finch-Tenant", tenant.String())
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do GET %s: %v", path, err)
	}
	return resp
}

// readJSON drains the body and decodes it as JSON for assertion. Reports
// the raw body on decode failure so debugging a 500 / 501 doesn't require
// a second test run.
func readJSON(t *testing.T, resp *http.Response, dst any) {
	t.Helper()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read body: %v", err)
	}
	resp.Body.Close()
	if err := json.NewDecoder(bytes.NewReader(body)).Decode(dst); err != nil {
		t.Fatalf("decode body: %v\nraw: %s", err, string(body))
	}
}

// -----------------------------------------------------------------------
// List 200 + envelope shape for project with 3 rows.
// -----------------------------------------------------------------------

func TestMCPLogs_List_HappyPath_200(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-2222-3333-4444-555555555550")
	pid := uuid.MustParse("11111111-2222-3333-4444-555555555551")

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	principal := "alice"
	dur := 42
	createdAt := time.Date(2026, 5, 1, 14, 23, 45, 123456789, time.UTC)

	// 3 rows in reverse-chron — newest first.
	row := func(idHex string, ts time.Time) MCPCallLogEntry {
		return MCPCallLogEntry{
			ID:         uuid.MustParse(idHex),
			ProjectID:  pid,
			ServerID:   "explore",
			ToolName:   "search_notes",
			Principal:  &principal,
			DurationMS: &dur,
			Input:      json.RawMessage(`{"q":"hello"}`),
			OutputSize: 1234,
			HasError:   false,
			CreatedAt:  ts,
		}
	}
	reader.listRows = []MCPCallLogEntry{
		row("aaaaaaaa-1111-1111-1111-111111111101", createdAt),
		row("aaaaaaaa-1111-1111-1111-111111111102", createdAt.Add(-1*time.Second)),
		row("aaaaaaaa-1111-1111-1111-111111111103", createdAt.Add(-2*time.Second)),
	}
	reader.listCursor = nil // last page

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if got := resp.Header.Get("Content-Type"); got == "" || !strings.HasPrefix(got, "application/json") {
		t.Errorf("Content-Type: got %q, want application/json...", got)
	}

	var body struct {
		Logs       []map[string]any `json:"logs"`
		NextCursor *string          `json:"next_cursor"`
	}
	readJSON(t, resp, &body)
	if len(body.Logs) != 3 {
		t.Fatalf("logs: got %d rows, want 3", len(body.Logs))
	}
	if body.NextCursor != nil {
		t.Errorf("next_cursor: got %q, want null on last page", *body.NextCursor)
	}
	first := body.Logs[0]
	for _, k := range []string{"id", "project_id", "server_id", "tool_name", "principal", "duration_ms", "input", "output_size", "has_error", "created_at"} {
		if _, present := first[k]; !present {
			t.Errorf("logs[0] missing key %q (full row: %v)", k, first)
		}
	}
	// `output` must NOT be present on list rows — only on detail. The list
	// row type is MCPCallLogEntry (no Output field); a missing key is the
	// contract, not a JSON null.
	for i, row := range body.Logs {
		if _, present := row["output"]; present {
			t.Errorf("logs[%d] must NOT include `output` key (full row: %v)", i, row)
		}
	}
	if first["server_id"] != "explore" {
		t.Errorf("server_id: got %v, want explore", first["server_id"])
	}
	if first["tool_name"] != "search_notes" {
		t.Errorf("tool_name: got %v, want search_notes", first["tool_name"])
	}
	if v, _ := first["output_size"].(float64); int(v) != 1234 {
		t.Errorf("output_size: got %v, want 1234", first["output_size"])
	}
	if first["has_error"] != false {
		t.Errorf("has_error: got %v, want false", first["has_error"])
	}
	// created_at must be RFC3339Nano with trailing Z.
	cs, _ := first["created_at"].(string)
	if cs == "" || cs[len(cs)-1] != 'Z' {
		t.Errorf("created_at: got %q, want trailing Z (RFC3339Nano UTC)", cs)
	}
	if _, err := time.Parse(time.RFC3339Nano, cs); err != nil {
		t.Errorf("created_at: not RFC3339Nano: %v (%q)", err, cs)
	}
	// Tenant + project args were threaded through.
	if got := reader.listTenants[0]; got != tenant {
		t.Errorf("List tenant arg: got %s, want %s", got, tenant)
	}
	if got := reader.listProjects[0]; got != pid {
		t.Errorf("List project arg: got %s, want %s", got, pid)
	}
}

// -----------------------------------------------------------------------
// Empty first page -> {logs: [], next_cursor: null} 200, NOT 404.
// -----------------------------------------------------------------------

func TestMCPLogs_List_EmptyFirstPage_Returns200WithEmptyArray(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("11111111-2222-3333-4444-555555555560")
	pid := uuid.MustParse("11111111-2222-3333-4444-555555555561")
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	reader.listRows = []MCPCallLogEntry{}
	reader.listCursor = nil

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (empty list must not 404)", resp.StatusCode)
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	// "logs":[] required; null is not acceptable.
	if !bytes.Contains(body, []byte(`"logs":[]`)) {
		t.Errorf("body must contain `\"logs\":[]`; got %s", string(body))
	}
	if !bytes.Contains(body, []byte(`"next_cursor":null`)) {
		t.Errorf("body must contain `\"next_cursor\":null`; got %s", string(body))
	}
}

// -----------------------------------------------------------------------
// limit parameter handling: default, honoured, clamped, rejected.
// -----------------------------------------------------------------------

func TestMCPLogs_List_LimitDefaultIs50(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if len(reader.listOpts) != 1 {
		t.Fatalf("listOpts: got %d calls, want 1", len(reader.listOpts))
	}
	if got := reader.listOpts[0].Limit; got != 50 {
		t.Errorf("default limit: got %d, want 50", got)
	}
}

func TestMCPLogs_List_LimitHonouredAndClamped(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()

	cases := []struct {
		name      string
		query     string
		wantLimit int
	}{
		{"explicit 10", "limit=10", 10},
		{"max 100", "limit=100", 100},
		{"clamped from 101", "limit=101", 100},
		{"clamped from 999999", "limit=999999", 100},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			reader := newFakeMCPLogReader()
			reader.authorise(pid, tenant)
			srv := httptest.NewServer(mcpLogsTestRouter(reader))
			t.Cleanup(srv.Close)

			resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs?"+tc.query, tenant)
			resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("status: got %d, want 200", resp.StatusCode)
			}
			if len(reader.listOpts) != 1 {
				t.Fatalf("listOpts: got %d, want 1", len(reader.listOpts))
			}
			if got := reader.listOpts[0].Limit; got != tc.wantLimit {
				t.Errorf("limit arg: got %d, want %d", got, tc.wantLimit)
			}
		})
	}
}

func TestMCPLogs_List_BadLimitReturns400(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()

	cases := []struct{ name, query string }{
		{"zero", "limit=0"},
		{"negative", "limit=-1"},
		{"non-integer", "limit=abc"},
		{"empty", "limit="},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			reader := newFakeMCPLogReader()
			reader.authorise(pid, tenant)
			srv := httptest.NewServer(mcpLogsTestRouter(reader))
			t.Cleanup(srv.Close)

			resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs?"+tc.query, tenant)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("status for %q: got %d, want 400", tc.query, resp.StatusCode)
			}
			var body map[string]string
			readJSON(t, resp, &body)
			if body["code"] != "invalid_limit" {
				t.Errorf("code: got %q, want invalid_limit", body["code"])
			}
			if body["error"] != "invalid limit" {
				t.Errorf("error: got %q, want %q", body["error"], "invalid limit")
			}
			if len(reader.listOpts) != 0 {
				t.Errorf("store called with bad limit: %v", reader.listOpts)
			}
		})
	}
}

// -----------------------------------------------------------------------
// before cursor round-trips (page 1 -> next_cursor -> page 2).
// -----------------------------------------------------------------------

func TestMCPLogs_List_BeforeCursorRoundtrips(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	cursorID := uuid.MustParse("ccccccc1-cccc-cccc-cccc-cccccccccccc")
	reader.listCursor = &cursorID
	reader.listRows = []MCPCallLogEntry{}

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	// Page 1 — no before; response should report next_cursor=cursorID.
	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("page 1 status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Logs       []map[string]any `json:"logs"`
		NextCursor *string          `json:"next_cursor"`
	}
	readJSON(t, resp, &body)
	if body.NextCursor == nil {
		t.Fatal("page 1 next_cursor: got null, want cursor uuid")
	}
	if *body.NextCursor != cursorID.String() {
		t.Errorf("page 1 next_cursor: got %q, want %q", *body.NextCursor, cursorID)
	}

	// Page 2 — pass the cursor back via ?before=. Store must observe it.
	if len(reader.listOpts) != 1 {
		t.Fatalf("page 1 listOpts: got %d, want 1", len(reader.listOpts))
	}
	if reader.listOpts[0].Before != nil {
		t.Errorf("page 1 Before: got %v, want nil", reader.listOpts[0].Before)
	}

	resp2 := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs?before="+cursorID.String(), tenant)
	resp2.Body.Close()
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("page 2 status: got %d, want 200", resp2.StatusCode)
	}
	if len(reader.listOpts) != 2 {
		t.Fatalf("page 2 listOpts: got %d, want 2", len(reader.listOpts))
	}
	got := reader.listOpts[1].Before
	if got == nil {
		t.Fatal("page 2 Before: got nil, want cursorID")
	}
	if *got != cursorID {
		t.Errorf("page 2 Before: got %s, want %s", got, cursorID)
	}
}

// -----------------------------------------------------------------------
// Malformed before cursor -> 400 invalid_cursor.
// -----------------------------------------------------------------------

func TestMCPLogs_List_MalformedBeforeReturns400(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs?before=not-a-uuid", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "invalid_cursor" {
		t.Errorf("code: got %q, want invalid_cursor", body["code"])
	}
	if body["error"] != "invalid cursor" {
		t.Errorf("error: got %q, want %q", body["error"], "invalid cursor")
	}
	if len(reader.listOpts) != 0 {
		t.Errorf("store called with malformed before: %v", reader.listOpts)
	}
}

// -----------------------------------------------------------------------
// Unknown project -> 404 not_found.
// -----------------------------------------------------------------------

func TestMCPLogs_List_UnknownProjectReturns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New() // not authorised — store returns ErrMCPLogNotFound

	reader := newFakeMCPLogReader()
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
	if body["error"] != "project not found" {
		t.Errorf("error: got %q, want %q", body["error"], "project not found")
	}
}

// -----------------------------------------------------------------------
// Cross-tenant project -> 404, never 403.
// -----------------------------------------------------------------------

func TestMCPLogs_List_CrossTenantReturns404(t *testing.T) {
	t.Parallel()
	tenantA := uuid.New()
	tenantB := uuid.New()
	pid := uuid.New()

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenantA) // owned by A
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	// Tenant B asks for A's project.
	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenantB)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (must not leak existence as 403)", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
}

// -----------------------------------------------------------------------
// Malformed project UUID -> 400. Consistent with parseProjectID.
// -----------------------------------------------------------------------

func TestMCPLogs_List_MalformedProjectIDReturns400(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	reader := newFakeMCPLogReader()
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/not-a-uuid/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	if len(reader.listOpts) != 0 {
		t.Errorf("store called with malformed project id: %v", reader.listOpts)
	}
}

// -----------------------------------------------------------------------
// Detail 200 — full row including output and error.
// -----------------------------------------------------------------------

func TestMCPLogs_Detail_HappyPath_200(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	logID := uuid.MustParse("dddddddd-1111-1111-1111-111111111111")

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	principal := "alice"
	dur := 42
	errMsg := "something went wrong"
	ts := time.Date(2026, 5, 1, 14, 23, 45, 123456789, time.UTC)
	reader.detail = MCPCallLogDetail{
		MCPCallLogEntry: MCPCallLogEntry{
			ID:         logID,
			ProjectID:  pid,
			ServerID:   "explore",
			ToolName:   "search_notes",
			Principal:  &principal,
			DurationMS: &dur,
			Input:      json.RawMessage(`{"q":"hi"}`),
			OutputSize: 1234,
			HasError:   true,
			CreatedAt:  ts,
		},
		Output: json.RawMessage(`{"results":[1,2,3]}`),
		Error:  &errMsg,
	}
	reader.detailSet = true

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs/"+logID.String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if got := resp.Header.Get("Content-Type"); got == "" || !strings.HasPrefix(got, "application/json") {
		t.Errorf("Content-Type: got %q, want application/json...", got)
	}
	var got map[string]any
	readJSON(t, resp, &got)
	for _, k := range []string{"id", "project_id", "server_id", "tool_name", "principal", "duration_ms", "input", "output", "error", "has_error", "created_at"} {
		if _, present := got[k]; !present {
			t.Errorf("detail missing key %q (full: %v)", k, got)
		}
	}
	if got["id"] != logID.String() {
		t.Errorf("id: got %v, want %s", got["id"], logID)
	}
	if got["server_id"] != "explore" {
		t.Errorf("server_id: got %v, want explore", got["server_id"])
	}
	if got["error"] != errMsg {
		t.Errorf("error: got %v, want %q", got["error"], errMsg)
	}
	if got["has_error"] != true {
		t.Errorf("has_error: got %v, want true", got["has_error"])
	}
	if got["principal"] != principal {
		t.Errorf("principal: got %v, want %q", got["principal"], principal)
	}
	cs, _ := got["created_at"].(string)
	if cs == "" || cs[len(cs)-1] != 'Z' {
		t.Errorf("created_at: got %q, want trailing Z", cs)
	}

	// Reader saw matching args.
	if len(reader.getIDs) != 1 || reader.getIDs[0] != logID {
		t.Errorf("getIDs: %v, want [%s]", reader.getIDs, logID)
	}
	if len(reader.getProjects) != 1 || reader.getProjects[0] != pid {
		t.Errorf("getProjects: %v, want [%s]", reader.getProjects, pid)
	}
	if len(reader.getTenants) != 1 || reader.getTenants[0] != tenant {
		t.Errorf("getTenants: %v, want [%s]", reader.getTenants, tenant)
	}
}

// -----------------------------------------------------------------------
// Detail unknown log_id -> 404 not_found.
// -----------------------------------------------------------------------

func TestMCPLogs_Detail_UnknownLogIDReturns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	// detailSet=false -> reader returns ErrMCPLogNotFound

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs/"+uuid.New().String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
	if body["error"] != "mcp log not found" {
		t.Errorf("error: got %q, want %q", body["error"], "mcp log not found")
	}
}

// -----------------------------------------------------------------------
// Detail log_id belonging to a different project -> 404.
// -----------------------------------------------------------------------

func TestMCPLogs_Detail_DifferentProjectReturns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	otherPID := uuid.New()
	logID := uuid.MustParse("eeeeeeee-2222-2222-2222-222222222222")

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	// Detail row exists but its ProjectID is the OTHER project.
	reader.detail = MCPCallLogDetail{
		MCPCallLogEntry: MCPCallLogEntry{
			ID:        logID,
			ProjectID: otherPID, // wrong project
			ServerID:  "explore",
			ToolName:  "search_notes",
			Input:     json.RawMessage(`{}`),
			CreatedAt: time.Now(),
		},
	}
	reader.detailSet = true
	// The fake's GetMCPCallLog checks that detail.ProjectID == pid; since it doesn't
	// match, it returns ErrMCPLogNotFound — exactly what the strengthened real store
	// would do for a cross-project lookup. This exercises the actual gate.

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs/"+logID.String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-project must not leak)", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
}

// -----------------------------------------------------------------------
// Detail malformed log_id -> 400.
// -----------------------------------------------------------------------

func TestMCPLogs_Detail_MalformedLogIDReturns400(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs/not-a-uuid", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	if len(reader.getIDs) != 0 {
		t.Errorf("store called with malformed log id: %v", reader.getIDs)
	}
}

// -----------------------------------------------------------------------
// Detail malformed project id -> 400 too (mirrors list).
// -----------------------------------------------------------------------

func TestMCPLogs_Detail_MalformedProjectIDReturns400(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	reader := newFakeMCPLogReader()
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/not-a-uuid/mcp-logs/"+uuid.New().String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
}

// -----------------------------------------------------------------------
// Content-Type application/json on all success responses.
// (Already partially asserted above; this case covers list explicitly.)
// -----------------------------------------------------------------------

func TestMCPLogs_List_SuccessContentTypeIsJSON(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	ct := resp.Header.Get("Content-Type")
	if ct == "" || !strings.HasPrefix(ct, "application/json") {
		t.Errorf("Content-Type: got %q, want application/json...", ct)
	}
}

// -----------------------------------------------------------------------
// Limit boundary: limit=1 (smallest valid) is honoured, not rejected.
// Pure-boundary regression catch — the brief documents <1 as 400 and
// limit=1 as the smallest valid integer.
// -----------------------------------------------------------------------

func TestMCPLogs_List_LimitOneIsAccepted(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs?limit=1", tenant)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (limit=1 is the smallest valid)", resp.StatusCode)
	}
	if len(reader.listOpts) != 1 || reader.listOpts[0].Limit != 1 {
		t.Errorf("Limit: got %v, want 1", reader.listOpts)
	}
}

// -----------------------------------------------------------------------
// Whitebox: a limit value that fits in a 64-bit int but exceeds the max
// must be parsed and clamped (not rejected). Guards against accidentally
// switching to strconv.ParseInt(_, _, 32) or similar narrowing.
// -----------------------------------------------------------------------

func TestMCPLogs_List_LimitVeryLargeIsClamped(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs?limit=9999999999", tenant)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (must clamp, not reject)", resp.StatusCode)
	}
	if len(reader.listOpts) != 1 || reader.listOpts[0].Limit != 100 {
		t.Errorf("Limit: got %v, want clamped to 100", reader.listOpts)
	}
}

// -----------------------------------------------------------------------
// Store-error 500 paths, ErrProjectNotFound branch on the list endpoint,
// and cross-project detail enforcement.
// -----------------------------------------------------------------------

// TestMCPLogs_List_StoreError_Returns500 covers the generic-error branch
// of listMCPLogs: any non-sentinel error from the reader must bubble up as
// 500 internal with code "internal" — NEVER swallowed and NEVER mapped to
// 200 with empty rows.
func TestMCPLogs_List_StoreError_Returns500(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	reader.listErr = errors.New("db explosion")

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "internal" {
		t.Errorf("code: got %q, want internal", body["code"])
	}
	if body["error"] != "list failed" {
		t.Errorf("error: got %q, want %q", body["error"], "list failed")
	}
}

// TestMCPLogs_Detail_StoreError_Returns500 mirrors the above for the
// detail endpoint — non-sentinel reader errors must surface as 500
// "get failed" / "internal".
func TestMCPLogs_Detail_StoreError_Returns500(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	logID := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	reader.getErr = errors.New("db explosion")

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs/"+logID.String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "internal" {
		t.Errorf("code: got %q, want internal", body["code"])
	}
	if body["error"] != "get failed" {
		t.Errorf("error: got %q, want %q", body["error"], "get failed")
	}
}

// TestMCPLogs_List_ProjectNotFound_Returns404 pins the ErrProjectNotFound
// branch in listMCPLogs. The handler maps both ErrProjectNotFound and
// ErrMCPLogNotFound to 404 — TestMCPLogs_List_UnknownProjectReturns404
// already covers the latter via the fake's authorise gate, but the
// ErrProjectNotFound branch was untested.
func TestMCPLogs_List_ProjectNotFound_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	// Force the handler to receive ErrProjectNotFound directly. Authorise
	// the pair so we are sure the 404 comes from the error branch, not
	// from the fake's auth gate.
	reader.listErr = ErrProjectNotFound

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
	if body["error"] != "project not found" {
		t.Errorf("error: got %q, want %q", body["error"], "project not found")
	}
}

// TestMCPLogs_Detail_CrossProjectReturns404 exercises the strengthened
// fake: a log row is stored under projectA + tenant, but the request hits
// projectB's path (also authorised under the same tenant so the auth
// gate passes). The fake's ProjectID check then rejects the read with
// ErrMCPLogNotFound, and the handler maps that to 404 — never leaking
// existence across projects.
func TestMCPLogs_Detail_CrossProjectReturns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	projA := uuid.New()
	projB := uuid.New()
	logID := uuid.MustParse("ffffffff-3333-3333-3333-333333333333")

	reader := newFakeMCPLogReader()
	// Both projects are visible to this tenant — only the row's ownership
	// of projA is what should hide it from projB's lookup.
	reader.authorise(projA, tenant)
	reader.authorise(projB, tenant)
	reader.detail = MCPCallLogDetail{
		MCPCallLogEntry: MCPCallLogEntry{
			ID:        logID,
			ProjectID: projA, // belongs to A
			ServerID:  "explore",
			ToolName:  "search_notes",
			Input:     json.RawMessage(`{}`),
			CreatedAt: time.Now(),
		},
	}
	reader.detailSet = true

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	// Look the row up via projB's path — must 404 even though id and
	// tenant are otherwise valid.
	resp := doMCPLogs(t, srv, "/v1/projects/"+projB.String()+"/mcp-logs/"+logID.String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-project must not leak)", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
	if body["error"] != "mcp log not found" {
		t.Errorf("error: got %q, want %q", body["error"], "mcp log not found")
	}
}

// -----------------------------------------------------------------------
// Auth middleware + router mount coverage.
//
// Auth middleware coverage: every route family has explicit
// NoAuth_Returns401 / WrongToken_Returns401 tests. The mcp-logs handlers
// rely on the same RequireSharedSecret + RequireTenant gate; pin that
// here so an accidental drop of the middleware is caught before review.
//
// RequireTenant emits 400 when X-Finch-Tenant is absent / malformed.
// doMCPLogs already omits the header when tenant == uuid.Nil.
//
// NewRouterWithSchemaChecker mounts MountMCPLogs only when the callLog
// argument satisfies MCPLogReader (a runtime type assertion). Verify the
// assertion fires for a value that satisfies both interfaces, by issuing
// a request and asserting NOT 404.
// -----------------------------------------------------------------------

// TestMCPLogs_List_NoAuth_Returns401 ensures the list endpoint sits inside
// the RequireSharedSecret middleware group.
func TestMCPLogs_List_NoAuth_Returns401(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	// Send with no Authorization header at all.
	req, err := http.NewRequest(http.MethodGet, srv.URL+"/v1/projects/"+pid.String()+"/mcp-logs", nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("X-Finch-Tenant", tenant.String())
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("no auth: got %d, want 401 (route must be inside RequireSharedSecret group)", resp.StatusCode)
	}
	if len(reader.listOpts) != 0 {
		t.Errorf("store called with no auth: %v", reader.listOpts)
	}
}

// TestMCPLogs_List_WrongToken_Returns401 ensures a bad bearer is rejected.
func TestMCPLogs_List_WrongToken_Returns401(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	req, err := http.NewRequest(http.MethodGet, srv.URL+"/v1/projects/"+pid.String()+"/mcp-logs", nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer wrong-token")
	req.Header.Set("X-Finch-Tenant", tenant.String())
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("wrong token: got %d, want 401", resp.StatusCode)
	}
	if len(reader.listOpts) != 0 {
		t.Errorf("store called with wrong token: %v", reader.listOpts)
	}
}

// TestMCPLogs_Detail_NoAuth_Returns401 ensures the detail endpoint also
// sits inside the RequireSharedSecret middleware group.
func TestMCPLogs_Detail_NoAuth_Returns401(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()
	logID := uuid.New()
	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	req, err := http.NewRequest(http.MethodGet, srv.URL+"/v1/projects/"+pid.String()+"/mcp-logs/"+logID.String(), nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("X-Finch-Tenant", tenant.String())
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("no auth: got %d, want 401 (detail route must be inside RequireSharedSecret group)", resp.StatusCode)
	}
	if len(reader.getIDs) != 0 {
		t.Errorf("store called with no auth: %v", reader.getIDs)
	}
}

// TestMCPLogs_List_NoTenant_Returns400 ensures the list route is behind
// RequireTenant. doMCPLogs omits the X-Finch-Tenant header when the
// tenant uuid is uuid.Nil.
func TestMCPLogs_List_NoTenant_Returns400(t *testing.T) {
	t.Parallel()
	pid := uuid.New()
	reader := newFakeMCPLogReader()
	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", uuid.Nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("no tenant: got %d, want 400 (route must be inside RequireTenant group)", resp.StatusCode)
	}
	if len(reader.listOpts) != 0 {
		t.Errorf("store called with no tenant: %v", reader.listOpts)
	}
}

// fakeMCPCallLogReadWriteStore satisfies BOTH MCPCallLogStore (write side)
// AND MCPLogReader (read side). Modelled after the production
// *db.MCPCallLogStore which implements both interfaces. Used to exercise
// the runtime type-assertion mount inside NewRouterWithSchemaChecker.
type fakeMCPCallLogReadWriteStore struct {
	*fakeMCPCallLogStore
	reader *fakeMCPLogReader
}

func (f *fakeMCPCallLogReadWriteStore) ListMCPCallLog(ctx context.Context, projectID, tenantID uuid.UUID, opts MCPLogListOpts) ([]MCPCallLogEntry, *uuid.UUID, error) {
	return f.reader.ListMCPCallLog(ctx, projectID, tenantID, opts)
}

func (f *fakeMCPCallLogReadWriteStore) GetMCPCallLog(ctx context.Context, id, projectID, tenantID uuid.UUID) (MCPCallLogDetail, error) {
	return f.reader.GetMCPCallLog(ctx, id, projectID, tenantID)
}

// Compile-time assertions: the fake must satisfy both halves so the
// type-assertion-based mount in NewRouterWithSchemaChecker fires.
var (
	_ MCPCallLogStore = (*fakeMCPCallLogReadWriteStore)(nil)
	_ MCPLogReader    = (*fakeMCPCallLogReadWriteStore)(nil)
)

// -----------------------------------------------------------------------
// PROJECT-EXISTS-PRE-FLIGHT.
//
// listMCPLogs must call NoteStore.ProjectExistsForTenant before hitting
// the MCP-log reader. The production *db.MCPCallLogStore.ListMCPCallLog
// returns (empty slice, nil cursor, nil error) for an unknown or
// cross-tenant projectID — the JOIN through projects produces zero rows.
// Without a pre-flight, the handler emits 200 {"logs":[]} for projects
// that do not belong to this tenant, contradicting the documented 404
// contract. These tests pin the pre-flight: the handler must short-circuit
// with 404 / 500 before consulting the reader, and proceed only when the
// project genuinely exists for the caller's tenant.
//
// MountMCPLogs takes a third argument — NoteStore — so the handler can
// call ProjectExistsForTenant (mirrors MountExploreMCP at mcp_explore.go).
// Tests that exercise the pre-flight use mcpLogsTestRouterWithNotes with
// fakeProjectChecker.
// -----------------------------------------------------------------------

// TestMCPLogs_List_UnknownProject_ProjectExistsFalse_Returns404 fakes a
// pre-flight result of (false, nil) for the project — the handler must
// 404 with code "not_found" / error "project not found" without ever
// consulting the MCP-log reader.
func TestMCPLogs_List_UnknownProject_ProjectExistsFalse_Returns404(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New() // pre-flight will return (false, nil) — unknown.

	reader := newFakeMCPLogReader()
	// Reader is "happy" for this pair — if the handler skips the pre-flight
	// it would go straight to the reader and 200 with empty rows. The test
	// is wired so a missing pre-flight produces a clearly wrong result.
	reader.authorise(pid, tenant)
	checker := newFakeProjectChecker()
	// Intentionally do NOT call markExists — pre-flight returns false.

	srv := httptest.NewServer(mcpLogsTestRouterWithNotes(reader, checker))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (pre-flight ProjectExistsForTenant=false must short-circuit)", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
	if body["error"] != "project not found" {
		t.Errorf("error: got %q, want %q", body["error"], "project not found")
	}
	// Pre-flight ran exactly once with the expected (tenant, projectID).
	if len(checker.tenantArgs) != 1 {
		t.Fatalf("ProjectExistsForTenant calls: got %d, want 1", len(checker.tenantArgs))
	}
	if checker.tenantArgs[0] != tenant {
		t.Errorf("pre-flight tenant: got %s, want %s", checker.tenantArgs[0], tenant)
	}
	if checker.projectArgs[0] != pid {
		t.Errorf("pre-flight project: got %s, want %s", checker.projectArgs[0], pid)
	}
	// Reader must NOT be consulted when the pre-flight already 404'd —
	// otherwise the empty-list 200 path is reachable for unknown projects.
	if len(reader.listOpts) != 0 {
		t.Errorf("reader called after pre-flight returned false: %v", reader.listOpts)
	}
}

// TestMCPLogs_List_CrossTenantProject_ProjectExistsFalse_Returns404 covers
// the cross-tenant variant of the pre-flight: ProjectExistsForTenant
// returns false for tenantB even though the project is owned by tenantA.
// Mirrors the existing TestMCPLogs_List_CrossTenantReturns404, but the
// 404 must come from the pre-flight — never the reader.
func TestMCPLogs_List_CrossTenantProject_ProjectExistsFalse_Returns404(t *testing.T) {
	t.Parallel()
	tenantA := uuid.New()
	tenantB := uuid.New()
	pid := uuid.New()

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenantA) // owned by A
	reader.authorise(pid, tenantB) // even if reader were lenient...
	checker := newFakeProjectChecker()
	checker.markExists(tenantA, pid)
	// tenantB does NOT have the project — pre-flight returns false.

	srv := httptest.NewServer(mcpLogsTestRouterWithNotes(reader, checker))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenantB)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant project must 404, never 403/200)", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", body["code"])
	}
	if body["error"] != "project not found" {
		t.Errorf("error: got %q, want %q", body["error"], "project not found")
	}
	// Pre-flight saw tenantB (the requester), not tenantA (the owner).
	if len(checker.tenantArgs) != 1 {
		t.Fatalf("ProjectExistsForTenant calls: got %d, want 1", len(checker.tenantArgs))
	}
	if checker.tenantArgs[0] != tenantB {
		t.Errorf("pre-flight tenant: got %s, want %s (the requester, not the owner)",
			checker.tenantArgs[0], tenantB)
	}
	// Reader must not be consulted on a cross-tenant 404.
	if len(reader.listOpts) != 0 {
		t.Errorf("reader called for cross-tenant project: %v", reader.listOpts)
	}
}

// TestMCPLogs_List_ProjectExistsError_Returns500 covers the pre-flight
// error branch: a DB hiccup during ProjectExistsForTenant must surface as
// 500 internal — not a 200 with empty rows and not a 404.
func TestMCPLogs_List_ProjectExistsError_Returns500(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	checker := newFakeProjectChecker()
	checker.existsErr = errors.New("db hiccup during pre-flight")

	srv := httptest.NewServer(mcpLogsTestRouterWithNotes(reader, checker))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500 (pre-flight error must not be swallowed)", resp.StatusCode)
	}
	var body map[string]string
	readJSON(t, resp, &body)
	if body["code"] != "internal" {
		t.Errorf("code: got %q, want internal", body["code"])
	}
	// The reader must not run when the pre-flight itself errored.
	if len(reader.listOpts) != 0 {
		t.Errorf("reader called after pre-flight error: %v", reader.listOpts)
	}
}

// TestMCPLogs_List_ProjectExists_ProceedsToStore is the happy-path
// regression: when ProjectExistsForTenant returns (true, nil), the
// handler must continue to the reader and return its rows. The
// pre-flight must not short-circuit the success path.
func TestMCPLogs_List_ProjectExists_ProceedsToStore(t *testing.T) {
	t.Parallel()
	tenant := uuid.New()
	pid := uuid.New()

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	rowID := uuid.MustParse("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
	principal := "alice"
	dur := 7
	reader.listRows = []MCPCallLogEntry{{
		ID:         rowID,
		ProjectID:  pid,
		ServerID:   "explore",
		ToolName:   "search_notes",
		Principal:  &principal,
		DurationMS: &dur,
		Input:      json.RawMessage(`{}`),
		OutputSize: 4,
		HasError:   false,
		CreatedAt:  time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC),
	}}
	reader.listCursor = nil

	checker := newFakeProjectChecker()
	checker.markExists(tenant, pid) // pre-flight returns (true, nil)

	srv := httptest.NewServer(mcpLogsTestRouterWithNotes(reader, checker))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (pre-flight true must not short-circuit)", resp.StatusCode)
	}
	var body struct {
		Logs       []map[string]any `json:"logs"`
		NextCursor *string          `json:"next_cursor"`
	}
	readJSON(t, resp, &body)
	if len(body.Logs) != 1 {
		t.Fatalf("logs: got %d rows, want 1 (reader must be consulted after pre-flight true)", len(body.Logs))
	}
	if body.Logs[0]["id"] != rowID.String() {
		t.Errorf("logs[0].id: got %v, want %s", body.Logs[0]["id"], rowID)
	}
	// Both pre-flight and reader saw the request, in that order.
	if len(checker.tenantArgs) != 1 {
		t.Fatalf("pre-flight calls: got %d, want 1", len(checker.tenantArgs))
	}
	if len(reader.listOpts) != 1 {
		t.Fatalf("reader calls: got %d, want 1 (reader must run after pre-flight true)", len(reader.listOpts))
	}
	if reader.listProjects[0] != pid {
		t.Errorf("reader project: got %s, want %s", reader.listProjects[0], pid)
	}
	if reader.listTenants[0] != tenant {
		t.Errorf("reader tenant: got %s, want %s", reader.listTenants[0], tenant)
	}
}

// TestNewRouter_MCPLogs_Mounted verifies that NewRouterWithMCP wires
// /v1/projects/{id}/mcp-logs when the supplied callLog satisfies both
// MCPCallLogStore and MCPLogReader. Without auth the response must be
// 401 (route mounted but protected) — never 404 (route absent).
//
// This pins the runtime type-assertion mount in
// NewRouterWithSchemaChecker. Pattern mirrors
// TestNewRouter_AdminMCP_Mounted / TestNewRouter_ExploreMCP_Mounted.
func TestNewRouter_MCPLogs_Mounted(t *testing.T) {
	t.Parallel()
	mcpServers := newFakeMCPServerStore()
	reader := newFakeMCPLogReader()
	callLog := &fakeMCPCallLogReadWriteStore{
		fakeMCPCallLogStore: newFakeMCPCallLogStore(),
		reader:              reader,
	}
	pid := uuid.MustParse("22222222-2222-2222-2222-222222222222")

	router := NewRouterWithMCP(testSecret, newFakeStore(), noopNoteStore{}, mcpServers, callLog)
	srv := httptest.NewServer(router)
	t.Cleanup(srv.Close)

	// List endpoint: unauthenticated request must be 401, not 404.
	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/projects/"+pid.String()+"/mcp-logs", nil)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotFound {
		t.Fatalf("NewRouterWithMCP: /v1/projects/{id}/mcp-logs returned 404 — route is not mounted (type assertion to MCPLogReader did not fire)")
	}
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /v1/projects/{id}/mcp-logs: got %d, want 401", resp.StatusCode)
	}

	// Detail endpoint: same shape — 401, not 404.
	logID := uuid.New()
	req2, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/projects/"+pid.String()+"/mcp-logs/"+logID.String(), nil)
	resp2, err := http.DefaultClient.Do(req2)
	if err != nil {
		t.Fatalf("do detail: %v", err)
	}
	defer resp2.Body.Close()
	if resp2.StatusCode == http.StatusNotFound {
		t.Fatalf("NewRouterWithMCP: /v1/projects/{id}/mcp-logs/{log_id} returned 404 — detail route is not mounted")
	}
	if resp2.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated detail: got %d, want 401", resp2.StatusCode)
	}
}

// -----------------------------------------------------------------------
// tenant_id wire export — sauce-lsly Phase 3b/McpLog chain D1 revised.
//
// Bird's mcp_logs_controller.rb:39 reads log["tenant_id"] off the
// Brain JSON and passes it to BrainResource::McpLog.new for policy
// authorisation. Today the field is absent; Bird sees nil → 404. The
// design memo (docs/sauce-lsly-design.md §D1) adds
//   TenantID uuid.UUID `json:"tenant_id"`
// to MCPCallLogEntry ONLY. MCPCallLogDetail embeds MCPCallLogEntry, so
// the field inherits via embedding; duplicating the field on Detail
// would create a Go ambiguous-selector trap.
//
// These tests pin both halves of the wire contract: list rows carry
// `tenant_id`, and detail responses carry `tenant_id` via embedding.
// -----------------------------------------------------------------------

// TestMCPLogs_List_JSONContainsTenantID asserts that every entry in the
// `logs` array of the list response includes a non-empty `tenant_id`
// field matching the request's X-Finch-Tenant header. Without the new
// `TenantID json:"tenant_id"` field on MCPCallLogEntry the key is absent
// from the JSON entirely — this is the RED-phase failure mode.
func TestMCPLogs_List_JSONContainsTenantID(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("aaaa1111-2222-3333-4444-555555555555")
	pid := uuid.MustParse("bbbb1111-2222-3333-4444-555555555555")

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)

	// Three rows so we verify EVERY entry has tenant_id (a regression
	// that only stamped the first row would slip past single-row tests).
	row := func(idHex string) MCPCallLogEntry {
		return MCPCallLogEntry{
			ID:        uuid.MustParse(idHex),
			ProjectID: pid,
			TenantID:  tenant,
			ServerID:  "explore",
			ToolName:  "search_notes",
			Input:     json.RawMessage(`{}`),
			CreatedAt: time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC),
		}
	}
	reader.listRows = []MCPCallLogEntry{
		row("11111111-1111-1111-1111-111111111101"),
		row("11111111-1111-1111-1111-111111111102"),
		row("11111111-1111-1111-1111-111111111103"),
	}

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs", tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}

	var body struct {
		Logs []map[string]any `json:"logs"`
	}
	readJSON(t, resp, &body)
	if len(body.Logs) != 3 {
		t.Fatalf("logs: got %d rows, want 3", len(body.Logs))
	}
	for i, row := range body.Logs {
		v, present := row["tenant_id"]
		if !present {
			t.Errorf("logs[%d] missing key `tenant_id` (full row: %v)", i, row)
			continue
		}
		s, ok := v.(string)
		if !ok {
			t.Errorf("logs[%d].tenant_id: got %T (%v), want string", i, v, v)
			continue
		}
		if s != tenant.String() {
			t.Errorf("logs[%d].tenant_id: got %q, want %q", i, s, tenant)
		}
	}
}

// TestMCPLogs_Detail_JSONContainsTenantID asserts the detail response
// carries `tenant_id` matching the request's X-Finch-Tenant header.
// This proves Go struct-embedding correctly serialises the inherited
// TenantID field through MCPCallLogDetail's embedded MCPCallLogEntry —
// the test would also fail if GREEN accidentally added a duplicate
// TenantID field directly on MCPCallLogDetail (Go ambiguous-selector
// would either fail to compile or shadow the embedded value).
func TestMCPLogs_Detail_JSONContainsTenantID(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("cccc1111-2222-3333-4444-555555555555")
	pid := uuid.MustParse("dddd1111-2222-3333-4444-555555555555")
	logID := uuid.MustParse("eeee1111-2222-3333-4444-555555555555")

	reader := newFakeMCPLogReader()
	reader.authorise(pid, tenant)
	reader.detail = MCPCallLogDetail{
		MCPCallLogEntry: MCPCallLogEntry{
			ID:        logID,
			ProjectID: pid,
			TenantID:  tenant,
			ServerID:  "explore",
			ToolName:  "search_notes",
			Input:     json.RawMessage(`{}`),
			CreatedAt: time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC),
		},
		Output: json.RawMessage(`{}`),
	}
	reader.detailSet = true

	srv := httptest.NewServer(mcpLogsTestRouter(reader))
	t.Cleanup(srv.Close)

	resp := doMCPLogs(t, srv, "/v1/projects/"+pid.String()+"/mcp-logs/"+logID.String(), tenant)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}

	var got map[string]any
	readJSON(t, resp, &got)
	v, present := got["tenant_id"]
	if !present {
		t.Fatalf("detail missing key `tenant_id` (full: %v) — MCPCallLogEntry.TenantID not exported on wire, or embedding broken on MCPCallLogDetail", got)
	}
	s, ok := v.(string)
	if !ok {
		t.Fatalf("detail.tenant_id: got %T (%v), want string", v, v)
	}
	if s != tenant.String() {
		t.Errorf("detail.tenant_id: got %q, want %q", s, tenant)
	}
}
