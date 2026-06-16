package api

// mcp_admin_validation_test.go - RED-phase tests for /critique 75 cluster T3
// (sauce-pvqv): the Admin MCP `add_note` tool must enforce the SAME author-
// field validation rules as the HTTP path (notes.go validateNoteInput). T1
// plumbed `author_type` / `author_id` through the tool handler but writes
// directly to NoteInput without running validateNoteInput, so over-length /
// NUL / invalid-UTF-8 / U+FFFD / whitespace-only author_type values reach
// the store. T2 fixed the HTTP path. T3 closes the parity gap on the auth-
// gated MCP path - exactly where sauce-uhvo's agents will write.
//
// Conventions match mcp_admin_test.go:
//   - Tool errors arrive as HTTP 200 with body content `error: <reason>` (the
//     handler returns mcp.NewToolResultText("error: ...") - see comment at
//     mcp_admin.go lines 67-70). We assert the literal "error: " prefix
//     substring AND that NoteStore.Create was not invoked.
//   - The whitespace-only author_id case is the asymmetric pin: validation
//     must NOT trim or reject author_id whitespace (opaque-from-Bird). It
//     should pass on the first RED run since neither T1 nor T2 added an
//     author_id whitespace check.
//
// Out of scope (per brief):
//   - HTTP path - already covered by notes_author_test.go.
//   - Vocabulary allow-list (ce:HumanAuthor / ce:AgentAuthor) - opaque.
//   - Author-fields plumbing existence - covered by T1 mcp_admin_author_test.go.

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// validationAuthorTypeAgent is a locally-scoped constant so this file is
// self-contained and easy to delete once T3 graduates to a regression guard.
const validationAuthorTypeAgent = "ce:AgentAuthor"

// TestAdminMCP_AddNote_RejectsAuthorTypeOverLength: 65 runes is one past the
// maxAuthorTypeLen (64) cap. HTTP path returns 400 invalid_request; MCP path
// must return a tool error with no Create call. Today T1's handler forwards
// the over-long string straight into NoteInput.AuthorType.
func TestAdminMCP_AddNote_RejectsAuthorTypeOverLength(t *testing.T) {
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

	overLong := strings.Repeat("a", maxAuthorTypeLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("add_note", map[string]any{
			"title":       "t",
			"body":        "b",
			"author_type": overLong,
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("author_type over length: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("author_type over length: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for over-long author_type, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsAuthorIDOverLength: 257 runes is one past the
// maxAuthorIDLen (256) cap. HTTP path returns 400; MCP must return a tool
// error and skip Create.
func TestAdminMCP_AddNote_RejectsAuthorIDOverLength(t *testing.T) {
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

	overLong := strings.Repeat("a", maxAuthorIDLen+1)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("add_note", map[string]any{
			"title":       "t",
			"body":        "b",
			"author_type": validationAuthorTypeAgent,
			"author_id":   overLong,
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("author_id over length: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("author_id over length: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for over-long author_id, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsAuthorTypeNULByte: NUL inside author_type must
// be rejected. validateText catches this on the HTTP path; the MCP handler
// currently passes the NUL straight through.
func TestAdminMCP_AddNote_RejectsAuthorTypeNULByte(t *testing.T) {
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
			"title":       "t",
			"body":        "b",
			"author_type": "ce:Human\x00Author",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("NUL author_type: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("NUL author_type: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for NUL author_type, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsAuthorIDNULByte: NUL inside author_id must be
// rejected (validateText invariant on the HTTP path).
func TestAdminMCP_AddNote_RejectsAuthorIDNULByte(t *testing.T) {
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
			"title":       "t",
			"body":        "b",
			"author_type": validationAuthorTypeAgent,
			"author_id":   "agent\x00id",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("NUL author_id: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("NUL author_id: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for NUL author_id, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsAuthorTypeInvalidUTF8: hand-crafted JSON-RPC
// body containing a raw 0xFF byte inside the author_type literal. Two
// possible outcomes are acceptable:
//  1. The JSON-RPC decoder rejects the body outright (parse error response,
//     non-5xx; nothing reaches the handler), OR
//  2. The decoder substitutes 0xFF -> U+FFFD and the handler must reject it
//     via the U+FFFD guard (mirrors notes.go lines 306-313).
//
// In either path Create must not be called. T1 has no such check; today the
// substituted U+FFFD value flows straight into the store.
func TestAdminMCP_AddNote_RejectsAuthorTypeInvalidUTF8(t *testing.T) {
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

	// Hand-build the JSON-RPC envelope so we can smuggle a raw 0xFF byte into
	// the author_type literal - json.Marshal would reject it. The mcp-go
	// streamable-HTTP transport decodes this with encoding/json, which
	// silently substitutes U+FFFD on invalid bytes. Either the request fails
	// to parse (decoder error) or the U+FFFD guard fires; both leave Create
	// uncalled.
	body := []byte(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_note","arguments":{"title":"t","body":"b","author_type":"ce:Bad` + "\xff" + `Author"}}}`)
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42", body)
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("invalid UTF-8 author_type: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for invalid-UTF-8 author_type, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsAuthorTypeReplacementChar: the U+FFFD escape
// (literal "�") is valid UTF-8 and slips past utf8.ValidString. The HTTP
// path adds a dedicated strings.ContainsRune('�') guard for author_type
// (notes.go lines 310-313); the MCP path must mirror it.
func TestAdminMCP_AddNote_RejectsAuthorTypeReplacementChar(t *testing.T) {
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
			"title":       "t",
			"body":        "b",
			"author_type": "ce:Bad�Author",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("U+FFFD author_type: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("U+FFFD author_type: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for U+FFFD author_type, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsAuthorIDReplacementChar: same U+FFFD guard
// extended to author_id. The HTTP path's validateNoteInput today only checks
// author_type for U+FFFD; cluster T2's parity work added the same guard for
// author_id where it applies on the MCP side. (If the GREEN impl chooses to
// only apply the U+FFFD guard to author_type, this test will need to be
// relaxed - flag in the report.)
func TestAdminMCP_AddNote_RejectsAuthorIDReplacementChar(t *testing.T) {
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
			"title":       "t",
			"body":        "b",
			"author_type": validationAuthorTypeAgent,
			"author_id":   "bad�id",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("U+FFFD author_id: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("U+FFFD author_id: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for U+FFFD author_id, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_RejectsWhitespaceOnlyAuthorType: HTTP path explicitly
// rejects "   " for author_type because it is meaningless and short-circuits
// the COALESCE-default in the store (notes.go lines 302-305). MCP path must
// mirror.
func TestAdminMCP_AddNote_RejectsWhitespaceOnlyAuthorType(t *testing.T) {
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
			"title":       "t",
			"body":        "b",
			"author_type": "   ",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		t.Fatalf("whitespace author_type: got %d (want non-5xx), body=%s", resp.StatusCode, rawBody)
	}
	if !strings.Contains(string(rawBody), "error: ") {
		t.Errorf("whitespace author_type: expected 'error: ' tool result, got %s", rawBody)
	}
	if len(notes.createInputs) != 0 {
		t.Errorf("Create must not be called for whitespace-only author_type, got %d calls", len(notes.createInputs))
	}
}

// TestAdminMCP_AddNote_AllowsWhitespaceOnlyAuthorID is the asymmetric pin:
// author_id is opaque-from-Bird, so a whitespace-only value MUST flow through
// (mirrors notes_author_test.go TestNotes_Create_AuthorIDAllowsWhitespaceOnly).
// A future GREEN that adds TrimSpace+empty-check to author_id would silently
// break callers using identity schemes that legitimately contain whitespace.
// This test should pass on the first RED run since neither T1 nor the GREEN
// impl needs a new whitespace check on author_id.
func TestAdminMCP_AddNote_AllowsWhitespaceOnlyAuthorID(t *testing.T) {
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
			"title":       "t",
			"body":        "b",
			"author_type": validationAuthorTypeAgent,
			"author_id":   "   ",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("whitespace author_id: got %d, want 200 (opaque - must be allowed), body=%s", resp.StatusCode, rawBody)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1 (whitespace-only author_id must reach the store verbatim)", len(notes.createInputs))
	}
	got := notes.createInputs[0].AuthorID
	if got == nil {
		t.Fatalf("AuthorID: got nil, want non-nil pointer to %q (must not be trimmed to empty -> NULL)", "   ")
	}
	if *got != "   " {
		t.Errorf("AuthorID: got %q, want %q (must echo verbatim, not trim)", *got, "   ")
	}
}
