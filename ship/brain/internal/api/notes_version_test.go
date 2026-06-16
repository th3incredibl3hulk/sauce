package api

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// doNotesWithHeaders sends an authenticated, tenanted request with optional
// extra headers and returns the response. Used by the version/ETag tests to
// inject If-Match without polluting doNotes.
func doNotesWithHeaders(
	t *testing.T,
	srv *httptest.Server,
	method, path string,
	tenant uuid.UUID,
	body []byte,
	extraHeaders map[string]string,
) *http.Response {
	t.Helper()
	var req *http.Request
	var err error
	if body != nil {
		req, err = http.NewRequest(method, srv.URL+path, bytes.NewReader(body))
	} else {
		req, err = http.NewRequest(method, srv.URL+path, nil)
	}
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+notesTestSecret)
	if tenant != uuid.Nil {
		req.Header.Set("X-Finch-Tenant", tenant.String())
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	for k, v := range extraHeaders {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do %s %s: %v", method, path, err)
	}
	return resp
}

// seedVersionNote creates a project + note and returns the note. Helper shared
// across the version tests.
func seedVersionNote(t *testing.T, store *fakeNoteStore, tenant, project uuid.UUID, title string) Note {
	t.Helper()
	store.seedProject(project, tenant)
	n, err := store.Create(context.Background(), tenant, NoteInput{
		ProjectID: project,
		Title:     title,
		Body:      "body",
	})
	if err != nil {
		t.Fatalf("seed note: %v", err)
	}
	return n
}

// standardPutBody returns a minimal valid PUT request body.
func standardPutBody(t *testing.T) []byte {
	t.Helper()
	b, err := json.Marshal(map[string]any{
		"title": "updated title",
		"body":  "updated body",
		"type":  "ce:Note",
	})
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	return b
}

// ---------- If-Match: backward-compatible (no header) ----------

// TestNotes_Update_NoIfMatch_BackwardCompat verifies that a PUT with no
// If-Match header still succeeds with 200. This is the pre-version-check
// backward-compatible path: in.Version == 0 means no check.
func TestNotes_Update_NoIfMatch_BackwardCompat(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000001-aa00-0001-aa00-aa0000000001")
	project := uuid.MustParse("bb000001-bb00-0001-bb00-bb0000000001")
	n := seedVersionNote(t, store, tenant, project, "original")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenant, standardPutBody(t))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("no If-Match: status got %d, want 200 (backward-compatible)", resp.StatusCode)
	}
}

// ---------- If-Match: matching version ----------

// TestNotes_Update_IfMatch_Matching verifies that PUT with If-Match: "1" on a
// note at version 1 returns 200, the response body contains "version": 2, and
// the ETag response header is set to "2".
func TestNotes_Update_IfMatch_Matching(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000002-aa00-0002-aa00-aa0000000002")
	project := uuid.MustParse("bb000002-bb00-0002-bb00-bb0000000002")
	n := seedVersionNote(t, store, tenant, project, "original")
	// Freshly created note must be at version 1.
	if n.Version != 1 {
		t.Fatalf("seed note version: got %d, want 1", n.Version)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": `"1"`},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("If-Match matching: status got %d, want 200", resp.StatusCode)
	}

	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode response body: %v", err)
	}
	// Response body must carry the incremented version.
	versionRaw, ok := got["version"]
	if !ok {
		t.Fatal("response body missing 'version' field")
	}
	// JSON numbers decode as float64.
	if versionRaw.(float64) != 2 {
		t.Errorf("response body version: got %v, want 2", versionRaw)
	}

	// ETag response header must reflect the new version as a quoted integer.
	etag := resp.Header.Get("ETag")
	if etag != `"2"` {
		t.Errorf("ETag header: got %q, want \"2\"", etag)
	}
}

// ---------- If-Match: stale version → 412 ----------

// TestNotes_Update_IfMatch_Stale verifies that PUT with If-Match: "1" on a
// note already at version 2 (fakeNoteStore returns ErrVersionConflict) returns
// 412 with error code "version_conflict".
func TestNotes_Update_IfMatch_Stale(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000003-aa00-0003-aa00-aa0000000003")
	project := uuid.MustParse("bb000003-bb00-0003-bb00-bb0000000003")
	n := seedVersionNote(t, store, tenant, project, "original")

	// Advance the stored note to version 2 by performing an unchecked update
	// directly on the fake store.
	updated, err := store.Update(context.Background(), tenant, n.ID, NoteInput{
		ProjectID: project,
		Title:     "first update",
		Body:      "body",
		Type:      "ce:Note",
	})
	if err != nil {
		t.Fatalf("advance version: %v", err)
	}
	if updated.Version != 2 {
		t.Fatalf("version after advance: got %d, want 2", updated.Version)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Client sends If-Match: "1" but stored version is now 2 — must get 412.
	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": `"1"`},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusPreconditionFailed {
		t.Fatalf("stale If-Match: status got %d, want 412", resp.StatusCode)
	}

	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode 412 body: %v", err)
	}
	if got["code"] != "version_conflict" {
		t.Errorf("412 code: got %v, want version_conflict", got["code"])
	}
}

// ---------- If-Match: malformed (no quotes) → 400 ----------

// TestNotes_Update_IfMatch_MalformedNoQuotes verifies that If-Match: 1 (no
// surrounding double-quotes, which violates the HTTP ETags grammar) returns
// 400 invalid_request. Strict parsing is required to avoid silent version
// bypass via malformed input.
func TestNotes_Update_IfMatch_MalformedNoQuotes(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000004-aa00-0004-aa00-aa0000000004")
	project := uuid.MustParse("bb000004-bb00-0004-bb00-bb0000000004")
	n := seedVersionNote(t, store, tenant, project, "original")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": "1"},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("malformed If-Match (no quotes): status got %d, want 400", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode 400 body: %v", err)
	}
	if got["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", got["code"])
	}
}

// ---------- If-Match: wildcard → version bypass (treat as 0) ----------

// TestNotes_Update_IfMatch_Wildcard verifies that If-Match: * is treated as
// a version-0 bypass (no version check). The rationale: * means "any current
// entity" and maps naturally to the unchecked path used by MCP/admin callers.
// The update must succeed with 200.
func TestNotes_Update_IfMatch_Wildcard(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000005-aa00-0005-aa00-aa0000000005")
	project := uuid.MustParse("bb000005-bb00-0005-bb00-bb0000000005")
	n := seedVersionNote(t, store, tenant, project, "original")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": "*"},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("If-Match wildcard: status got %d, want 200 (wildcard = version bypass)", resp.StatusCode)
	}
}

// ---------- If-Match + note not found → 404 (not 412) ----------

// TestNotes_Update_IfMatch_NoteNotFound verifies that when the note doesn't
// exist at all (store returns ErrNoteNotFound, not ErrVersionConflict) the
// response is 404, not 412. The error-disambiguation contract: missing note →
// 404; version mismatch on existing note → 412.
func TestNotes_Update_IfMatch_NoteNotFound(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000006-aa00-0006-aa00-aa0000000006")
	project := uuid.MustParse("bb000006-bb00-0006-bb00-bb0000000006")
	store.seedProject(project, tenant)
	// Do NOT create a note — store returns ErrNoteNotFound.
	missingID := uuid.New()

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+missingID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": `"1"`},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("If-Match + not found: status got %d, want 404 (not 412)", resp.StatusCode)
	}
}

// ---------- If-Match: "0" → 400 (TC-IfMatchHardening F11) ----------

// TestNotes_Update_IfMatch_ZeroVersion verifies that PUT with If-Match: "0"
// returns 400. Version 0 is the in-process sentinel for "no version check"
// (used by the absent-header backward-compatible path and by the wildcard
// alias). A client that explicitly sends If-Match: "0" is either confused or
// attempting to bypass the version check by exploiting the sentinel — either
// way, it must not silently succeed. The handler must reject v == 0 with 400
// "If-Match version must be positive" (or similar) before invoking the store.
func TestNotes_Update_IfMatch_ZeroVersion(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa00000a-aa00-000a-aa00-aa000000000a")
	project := uuid.MustParse("bb00000a-bb00-000a-bb00-bb000000000a")
	n := seedVersionNote(t, store, tenant, project, "zero-version")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": `"0"`},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("If-Match \"0\": status got %d, want 400 (zero version is not a valid precondition)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode 400 body: %v", err)
	}
	if got["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", got["code"])
	}
	// The error message should indicate that the version must be positive
	// (or non-zero). Match a substring rather than an exact string so the
	// implementation has room to phrase it naturally.
	msg, _ := got["error"].(string)
	if msg == "" {
		// Some error responses use "message" instead of "error" — accept either.
		msg, _ = got["message"].(string)
	}
	if !strings.Contains(strings.ToLower(msg), "positive") &&
		!strings.Contains(strings.ToLower(msg), "must not be zero") &&
		!strings.Contains(strings.ToLower(msg), "non-zero") {
		t.Errorf("400 message: got %q, want substring indicating version must be positive", msg)
	}
}

// ---------- If-Match: "" (present, empty) → 400 (TC-IfMatchHardening F36) ----------

// TestNotes_Update_IfMatch_PresentEmpty verifies that PUT with an If-Match
// header that is present but has an empty value returns 400. The handler must
// use r.Header.Values to distinguish absent (empty slice) from present-but-empty
// ([""]) and reject the latter — Header.Get cannot distinguish the two and
// would yield a silent version bypass.
//
// http.Header.Set("If-Match", "") preserves the canonical key with an empty
// string in the value slice ([""]), which is exactly the present-but-empty
// shape we want to assert on.
func TestNotes_Update_IfMatch_PresentEmpty(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa00000b-aa00-000b-aa00-aa000000000b")
	project := uuid.MustParse("bb00000b-bb00-000b-bb00-bb000000000b")
	n := seedVersionNote(t, store, tenant, project, "present-empty")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": ""},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("If-Match present-but-empty: status got %d, want 400 (empty value must not bypass version check)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode 400 body: %v", err)
	}
	if got["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", got["code"])
	}
	// Pin the error message to the empty-header branch — this prevents a
	// regression where present-empty falls through to "must be a quoted string"
	// (the parse-error message), which would still be a 400 but for the wrong
	// reason and would obscure the real failure mode for clients.
	msg, _ := got["error"].(string)
	if msg == "" {
		msg, _ = got["message"].(string)
	}
	if !strings.Contains(strings.ToLower(msg), "empty") {
		t.Errorf("400 message: got %q, want substring \"empty\" (must identify the empty-header failure mode)", msg)
	}
}

// ---------- If-Match: non-numeric inner string → 400 ----------

// TestNotes_Update_IfMatch_NonNumericInner verifies that a syntactically
// well-formed If-Match header whose inner value is not an integer (e.g. "abc")
// is rejected with 400 invalid_request. parseIfMatch passes the strict-grammar
// quote checks but fails strconv.ParseInt, which must surface as a client
// error — never as a silent version bypass. Coverage gap: existing tests
// cover absent/empty/bare-int/wildcard/zero, but the parse-error branch
// (well-quoted, garbage inside) was untested.
func TestNotes_Update_IfMatch_NonNumericInner(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa00000c-aa00-000c-aa00-aa000000000c")
	project := uuid.MustParse("bb00000c-bb00-000c-bb00-bb000000000c")
	n := seedVersionNote(t, store, tenant, project, "non-numeric-inner")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotesWithHeaders(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(),
		tenant, standardPutBody(t),
		map[string]string{"If-Match": `"abc"`},
	)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("If-Match \"abc\": status got %d, want 400 (non-numeric inner must be rejected)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode 400 body: %v", err)
	}
	if got["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", got["code"])
	}
}

// ---------- ETag on GET ----------

// TestNotes_Get_ETagHeader verifies that GET /v1/notes/{id} includes an ETag
// response header set to the quoted version integer of the note.
func TestNotes_Get_ETagHeader(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000007-aa00-0007-aa00-aa0000000007")
	project := uuid.MustParse("bb000007-bb00-0007-bb00-bb0000000007")
	n := seedVersionNote(t, store, tenant, project, "etag-get")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+n.ID.String(), tenant, nil)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET status: got %d, want 200", resp.StatusCode)
	}
	etag := resp.Header.Get("ETag")
	if etag != `"1"` {
		t.Errorf("GET ETag: got %q, want \"1\" (fresh note is version 1)", etag)
	}
}

// ---------- ETag on successful PUT ----------

// TestNotes_Update_ETagHeader verifies that a successful PUT response includes
// an ETag header reflecting the post-update version (2 for a first edit).
func TestNotes_Update_ETagHeader(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000008-aa00-0008-aa00-aa0000000008")
	project := uuid.MustParse("bb000008-bb00-0008-bb00-bb0000000008")
	n := seedVersionNote(t, store, tenant, project, "etag-put")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenant, standardPutBody(t))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("PUT status: got %d, want 200", resp.StatusCode)
	}
	etag := resp.Header.Get("ETag")
	if etag != `"2"` {
		t.Errorf("PUT ETag: got %q, want \"2\" (first edit increments from 1 to 2)", etag)
	}
}

// ---------- version field in GET response body ----------

// TestNotes_Get_VersionFieldInBody verifies that the JSON response body of
// GET /v1/notes/{id} includes the "version" field. A fresh note must return
// version 1.
func TestNotes_Get_VersionFieldInBody(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aa000009-aa00-0009-aa00-aa0000000009")
	project := uuid.MustParse("bb000009-bb00-0009-bb00-bb0000000009")
	n := seedVersionNote(t, store, tenant, project, "version-in-body")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+n.ID.String(), tenant, nil)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET status: got %d, want 200", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	versionRaw, ok := got["version"]
	if !ok {
		t.Fatal("GET response missing 'version' field")
	}
	if versionRaw.(float64) != 1 {
		t.Errorf("GET version: got %v, want 1", versionRaw)
	}
}
