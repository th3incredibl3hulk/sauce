package api

// mcp_admin_author_test.go — RED-phase tests for /critique 75 cluster T1
// (sauce-pvqv): the Admin MCP `add_note` tool must accept and forward optional
// author_type / author_id arguments, with the same opaque-string treatment as
// the HTTP path (notes.go createNoteRequest). These tests fail until GREEN
// adds:
//   - mcp.WithString("author_type", ...) and mcp.WithString("author_id", ...)
//     on the add_note tool schema in mcp_admin.go.
//   - Forwarding of req.GetString("author_type", "") into in.AuthorType and
//     req.GetString("author_id", "") into in.AuthorID (with the empty-string
//     -> nil sentinel, mirroring notes.go lines 540-548).
//
// Out of scope here:
//   - HTTP path tests — covered by notes_author_test.go.
//   - Vocabulary validation (ce:HumanAuthor allow-list) — opaque-string
//     treatment is intentional for now.
//   - Length / NUL byte validation for author fields — cluster T2 follow-up.

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// MCP-specific author constants. We re-declare locally (instead of reusing the
// notes_author_test.go consts) so this file is self-contained — that makes it
// easy to delete the whole file when cluster T1 lands and graduates to a
// GREEN-side regression test.
const (
	mcpAuthorTypeAgent   = "ce:AgentAuthor"
	mcpAuthorTypeHuman   = "ce:HumanAuthor"
	mcpAuthorIDExtractor = "finch-extractor:claude-haiku-4-5:1.0.0"
)

// TestAdminMCP_AddNote_ForwardsAuthorType pins that the tool ACCEPTS an
// `author_type` argument (must not be rejected as an unknown argument by the
// MCP schema) and FORWARDS it verbatim into NoteInput.AuthorType. Asserting
// via the captured fake-store input is the strongest signal — it proves the
// argument flowed all the way from JSON-RPC -> tool handler -> NoteStore.
func TestAdminMCP_AddNote_ForwardsAuthorType(t *testing.T) {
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
			"title":       "agent-authored",
			"body":        "extracted by an agent",
			"author_type": mcpAuthorTypeAgent,
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("add_note (author_type): got %d, want 200", resp.StatusCode)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1 (author_type must not block create)", len(notes.createInputs))
	}
	if notes.createInputs[0].AuthorType != mcpAuthorTypeAgent {
		t.Errorf("forwarded AuthorType: got %q, want %q",
			notes.createInputs[0].AuthorType, mcpAuthorTypeAgent)
	}
}

// TestAdminMCP_AddNote_ForwardsAuthorID pins that the tool ACCEPTS an
// `author_id` argument and forwards it as a non-nil *string. Empty string is
// the documented sentinel for SQL NULL (handled separately).
func TestAdminMCP_AddNote_ForwardsAuthorID(t *testing.T) {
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
			"title":       "agent-authored",
			"body":        "extracted",
			"author_type": mcpAuthorTypeAgent,
			"author_id":   mcpAuthorIDExtractor,
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("add_note (author_id): got %d, want 200", resp.StatusCode)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	gotAID := notes.createInputs[0].AuthorID
	if gotAID == nil {
		t.Fatalf("forwarded AuthorID: got nil, want non-nil pointer to %q", mcpAuthorIDExtractor)
	}
	if *gotAID != mcpAuthorIDExtractor {
		t.Errorf("forwarded AuthorID: got %q, want %q", *gotAID, mcpAuthorIDExtractor)
	}
}

// TestAdminMCP_AddNote_OmittedAuthorFields_AppliesDefaults pins the
// "no author args" path: the handler must NOT populate in.AuthorType (leave
// empty so the SQL default `ce:HumanAuthor` applies) and must leave
// in.AuthorID nil (SQL NULL). The fake store mirrors this defaulting in its
// Create method, so the response Note must echo `ce:HumanAuthor` and the
// captured input must show empty AuthorType + nil AuthorID.
func TestAdminMCP_AddNote_OmittedAuthorFields_AppliesDefaults(t *testing.T) {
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
			"title": "human note",
			"body":  "no author fields",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("add_note (omitted): got %d, want 200, body=%s", resp.StatusCode, rawBody)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	if notes.createInputs[0].AuthorType != "" {
		t.Errorf("AuthorType when omitted: got %q, want \"\" (let SQL default apply)",
			notes.createInputs[0].AuthorType)
	}
	if notes.createInputs[0].AuthorID != nil {
		t.Errorf("AuthorID when omitted: got %v, want nil (SQL NULL)",
			*notes.createInputs[0].AuthorID)
	}
	// Response Note must echo the schema-default author_type. The MCP transport
	// embeds the tool result as an escaped JSON string inside result.content[].text,
	// so we look for the escaped key/value sequence.
	rawStr := string(rawBody)
	if !strings.Contains(rawStr, `\"author_type\":\"`+mcpAuthorTypeHuman+`\"`) {
		t.Errorf("response did not echo default author_type=%q; body=%s",
			mcpAuthorTypeHuman, rawStr)
	}
}

// TestAdminMCP_AddNote_EmptyAuthorType_AppliesDefault pins the empty-string
// sentinel — passing `author_type: ""` must behave identically to omitting it
// (mirrors the HTTP path where COALESCE(NULLIF($N, ”), 'ce:HumanAuthor')
// applies). The handler must NOT fail and must NOT forward "" as a literal
// override; the fake store applies the default when AuthorType is empty.
func TestAdminMCP_AddNote_EmptyAuthorType_AppliesDefault(t *testing.T) {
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
			"title":       "human note",
			"body":        "explicit empty author_type",
			"author_type": "",
		}))
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("add_note (empty author_type): got %d, want 200, body=%s", resp.StatusCode, rawBody)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	// Either the handler passes "" through (and the SQL default applies) or it
	// normalizes to "" — both are acceptable. What we forbid is forwarding any
	// non-empty value. The strongest assertion is that the response echoes the
	// human default, which is what end-users observe.
	if notes.createInputs[0].AuthorType != "" {
		t.Errorf("empty author_type: got %q forwarded, want \"\" (let SQL default apply)",
			notes.createInputs[0].AuthorType)
	}
	rawStr := string(rawBody)
	if !strings.Contains(rawStr, `\"author_type\":\"`+mcpAuthorTypeHuman+`\"`) {
		t.Errorf("response did not echo default author_type=%q for empty input; body=%s",
			mcpAuthorTypeHuman, rawStr)
	}
}

// TestAdminMCP_AddNote_EmptyAuthorID_StoresNULL pins that an empty-string
// author_id is treated as the NULL sentinel — the HTTP handler does this
// translation before calling the store (notes.go lines 545-548), and the MCP
// tool must mirror that behaviour so callers see consistent semantics across
// both entry points.
func TestAdminMCP_AddNote_EmptyAuthorID_StoresNULL(t *testing.T) {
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
			"title":       "agent note",
			"body":        "no author id",
			"author_type": mcpAuthorTypeAgent,
			"author_id":   "",
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("add_note (empty author_id): got %d, want 200", resp.StatusCode)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	if got := notes.createInputs[0].AuthorID; got != nil {
		t.Errorf("empty author_id: got *string=%q forwarded, want nil (SQL NULL sentinel)", *got)
	}
}

// TestAdminMCP_AddNote_PreservesAuthorWhitespace pins MCP/HTTP parity: the
// HTTP path (notes.go) forwards req.AuthorType / req.AuthorID verbatim — no
// TrimSpace. A refactor that adds strings.TrimSpace to either field on the
// MCP path would silently mutate caller-supplied values and diverge from the
// HTTP contract. We pad both fields with whitespace and require the captured
// store input to keep the padding intact.
func TestAdminMCP_AddNote_PreservesAuthorWhitespace(t *testing.T) {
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

	paddedType := "  " + mcpAuthorTypeAgent + "  "
	paddedID := " " + mcpAuthorIDExtractor + " "
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42",
		mcpToolCallBody("add_note", map[string]any{
			"title":       "padded author fields",
			"body":        "verbatim forward",
			"author_type": paddedType,
			"author_id":   paddedID,
		}))
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("add_note (padded): got %d, want 200", resp.StatusCode)
	}
	if len(notes.createInputs) != 1 {
		t.Fatalf("Create calls: got %d, want 1", len(notes.createInputs))
	}
	if got := notes.createInputs[0].AuthorType; got != paddedType {
		t.Errorf("AuthorType: got %q, want %q (no TrimSpace — match HTTP path)", got, paddedType)
	}
	gotAID := notes.createInputs[0].AuthorID
	if gotAID == nil {
		t.Fatalf("AuthorID: got nil, want non-nil pointer to %q", paddedID)
	}
	if *gotAID != paddedID {
		t.Errorf("AuthorID: got %q, want %q (no TrimSpace — match HTTP path)", *gotAID, paddedID)
	}
}

// TestAdminMCP_AddNote_SnakeCaseArgNames is the schema-pin test: a future
// refactor that switches to camelCase argument names (`authorType`,
// `authorId`) must FAIL this test. We assert by inspecting the tools/list
// JSON-RPC response — it includes the per-tool inputSchema with property
// names, which is the canonical wire-level contract for MCP clients.
func TestAdminMCP_AddNote_SnakeCaseArgNames(t *testing.T) {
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

	// tools/list returns every tool's input schema; we just need the raw JSON.
	body, _ := json.Marshal(map[string]any{
		"jsonrpc": "2.0",
		"id":      1,
		"method":  "tools/list",
	})
	resp := doAdminMCPPost(t, srv.URL, "/mcp/admin/"+pid.String(), tenant, "user:42", body)
	defer resp.Body.Close()
	rawBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("tools/list: got %d, want 200, body=%s", resp.StatusCode, rawBody)
	}
	rawStr := string(rawBody)
	// Must declare snake_case argument names in the tool input schema.
	if !strings.Contains(rawStr, `"author_type"`) {
		t.Errorf("tools/list missing snake_case property \"author_type\"; body=%s", rawStr)
	}
	if !strings.Contains(rawStr, `"author_id"`) {
		t.Errorf("tools/list missing snake_case property \"author_id\"; body=%s", rawStr)
	}
	// Must NOT use the camelCase variants — pin against accidental refactors.
	if strings.Contains(rawStr, `"authorType"`) {
		t.Errorf("tools/list leaked camelCase property \"authorType\"; body=%s", rawStr)
	}
	if strings.Contains(rawStr, `"authorId"`) {
		t.Errorf("tools/list leaked camelCase property \"authorId\"; body=%s", rawStr)
	}
}
