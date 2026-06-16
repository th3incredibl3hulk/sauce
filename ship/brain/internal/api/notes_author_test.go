package api

// RED tests for sauce-pvqv: Brain accepts and persists author_type / author_id
// on POST /v1/projects/{pid}/notes, and round-trips them through Get and
// ListByProject. These tests are expected to FAIL until GREEN lands the
// implementation in internal/api/notes.go and internal/db/notes.go.
//
// Out of scope (deferred to follow-up beads):
//   - raw-shape ingestion path (rawNoteRequest)
//   - PUT /v1/notes/{id} (replace_note) — Bird does not pass author fields today
//   - MCP create_note tool args
//   - Brain-side validation of author_type vocabulary

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// Constant test values shared across the author tests so the wire literals
// are easy to grep and any future vocabulary changes land in one place.
const (
	testAuthorTypeAgent   = "ce:AgentAuthor"
	testAuthorTypeHuman   = "ce:HumanAuthor" // server default when author_type is absent or empty
	testAuthorIDExtractor = "finch-extractor:claude-haiku-4-5:1.0.0"
)

// TestNotes_Create_WithAuthorFields posts a body that includes both
// author_type and author_id. Today the handler decodes with
// DisallowUnknownFields, which rejects these as unknown fields and returns
// 400. Once GREEN wires them into createNoteRequest and the Note response,
// the call must succeed and the JSON response must echo both values.
func TestNotes_Create_WithAuthorFields(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("a1110000-aaaa-1111-aaaa-aaaa11110000")
	project := uuid.MustParse("a2220000-aaaa-2222-aaaa-aaaa22220000")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":       "agent note",
		"body":        "extracted",
		"author_type": testAuthorTypeAgent,
		"author_id":   testAuthorIDExtractor,
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 (author_type/author_id must not be unknown fields)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["author_type"] != testAuthorTypeAgent {
		t.Errorf("author_type: got %v, want %q", got["author_type"], testAuthorTypeAgent)
	}
	if got["author_id"] != testAuthorIDExtractor {
		t.Errorf("author_id: got %v, want %q", got["author_id"], testAuthorIDExtractor)
	}
}

// TestNotes_Create_WithoutAuthorFieldsAppliesDefaults posts a body that omits
// the author fields entirely. The server must apply the column-default
// author_type ("ce:HumanAuthor") and a null author_id, and emit them in the
// response so callers can verify what was persisted.
func TestNotes_Create_WithoutAuthorFieldsAppliesDefaults(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("a1110000-aaaa-1111-aaaa-aaaa11110001")
	project := uuid.MustParse("a2220000-aaaa-2222-aaaa-aaaa22220001")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title": "human note",
		"body":  "no author fields",
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	// Decode raw to distinguish "missing key" from "explicit null" — the
	// contract is that author_type defaults to ce:HumanAuthor (so the key
	// MUST be present with that value) while author_id is nullable.
	var raw map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode: %v", err)
	}
	rawAT, ok := raw["author_type"]
	if !ok {
		t.Fatal("author_type key missing from response; expected default ce:HumanAuthor")
	}
	var gotAT string
	if err := json.Unmarshal(rawAT, &gotAT); err != nil {
		t.Fatalf("author_type decode: %v", err)
	}
	if gotAT != testAuthorTypeHuman {
		t.Errorf("author_type default: got %q, want %q", gotAT, testAuthorTypeHuman)
	}
	rawAID, ok := raw["author_id"]
	if !ok {
		t.Fatal("author_id key missing from response; expected explicit null")
	}
	if string(rawAID) != "null" {
		t.Errorf("author_id default: got %s, want null", string(rawAID))
	}
}

// TestNotes_Create_PartialAuthorFields covers the two asymmetric cases:
// only author_type set (id should default to null) and only author_id set
// (type should default to ce:HumanAuthor). Both must succeed with 201.
func TestNotes_Create_PartialAuthorFields(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name      string
		body      map[string]any
		wantType  string
		wantIDRaw string // raw JSON; either "null" or a quoted string
	}{
		{
			name: "only author_type",
			body: map[string]any{
				"title":       "t",
				"body":        "b",
				"author_type": testAuthorTypeAgent,
			},
			wantType:  testAuthorTypeAgent,
			wantIDRaw: "null",
		},
		{
			name: "only author_id",
			body: map[string]any{
				"title":     "t",
				"body":      "b",
				"author_id": testAuthorIDExtractor,
			},
			wantType:  testAuthorTypeHuman,
			wantIDRaw: `"` + testAuthorIDExtractor + `"`,
		},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			tenant := uuid.New()
			project := uuid.New()
			store.seedProject(project, tenant)

			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			body, _ := json.Marshal(tc.body)
			resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusCreated {
				t.Fatalf("status: got %d, want 201", resp.StatusCode)
			}
			var raw map[string]json.RawMessage
			if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
				t.Fatalf("decode: %v", err)
			}
			var gotType string
			if err := json.Unmarshal(raw["author_type"], &gotType); err != nil {
				t.Fatalf("author_type decode: %v", err)
			}
			if gotType != tc.wantType {
				t.Errorf("author_type: got %q, want %q", gotType, tc.wantType)
			}
			if string(raw["author_id"]) != tc.wantIDRaw {
				t.Errorf("author_id raw: got %s, want %s", string(raw["author_id"]), tc.wantIDRaw)
			}
		})
	}
}

// TestNotes_Get_RoundTripsAuthorFields creates a note via the API with
// author fields set, then GETs it back and asserts the same values are
// present. Exercises the full handler -> store -> handler path so the
// scanNote/SELECT contract on Get is locked.
func TestNotes_Get_RoundTripsAuthorFields(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("a3330000-aaaa-3333-aaaa-aaaa33330000")
	project := uuid.MustParse("a4440000-aaaa-4444-aaaa-aaaa44440000")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	createBody, _ := json.Marshal(map[string]any{
		"title":       "round-trip",
		"body":        "via get",
		"author_type": testAuthorTypeAgent,
		"author_id":   testAuthorIDExtractor,
	})
	cr := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, createBody)
	if cr.StatusCode != http.StatusCreated {
		cr.Body.Close()
		t.Fatalf("create status: got %d, want 201 (author fields must be accepted)", cr.StatusCode)
	}
	var created struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(cr.Body).Decode(&created); err != nil {
		cr.Body.Close()
		t.Fatalf("decode create response: %v", err)
	}
	cr.Body.Close()

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+created.ID, tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("get status: got %d, want 200", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode get response: %v", err)
	}
	if got["author_type"] != testAuthorTypeAgent {
		t.Errorf("get author_type: got %v, want %q", got["author_type"], testAuthorTypeAgent)
	}
	if got["author_id"] != testAuthorIDExtractor {
		t.Errorf("get author_id: got %v, want %q", got["author_id"], testAuthorIDExtractor)
	}
}

// TestNotes_List_RoundTripsAuthorFields creates two notes (one with explicit
// author fields, one default) and then asserts both come back from the list
// endpoint with the right author_type/author_id populated. Locks the
// ListByProject SELECT and scanNote contract.
func TestNotes_List_RoundTripsAuthorFields(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("a5550000-aaaa-5555-aaaa-aaaa55550000")
	project := uuid.MustParse("a6660000-aaaa-6666-aaaa-aaaa66660000")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Note 1: explicit agent author.
	b1, _ := json.Marshal(map[string]any{
		"title":       "agent",
		"body":        "x",
		"author_type": testAuthorTypeAgent,
		"author_id":   testAuthorIDExtractor,
	})
	cr := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, b1)
	if cr.StatusCode != http.StatusCreated {
		cr.Body.Close()
		t.Fatalf("create#1 status: got %d, want 201", cr.StatusCode)
	}
	cr.Body.Close()

	// Note 2: defaults — no author fields in body.
	b2, _ := json.Marshal(map[string]any{"title": "human", "body": "y"})
	cr2 := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, b2)
	if cr2.StatusCode != http.StatusCreated {
		cr2.Body.Close()
		t.Fatalf("create#2 status: got %d, want 201", cr2.StatusCode)
	}
	cr2.Body.Close()

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+project.String()+"/notes", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("list status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Notes []map[string]json.RawMessage `json:"notes"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode list: %v", err)
	}
	if len(body.Notes) != 2 {
		t.Fatalf("notes: got %d, want 2", len(body.Notes))
	}
	// Index notes by title so the assertion does not depend on map-iteration
	// order (the fake store does not guarantee stable ordering and neither does
	// the prod query without an id-tiebreaker — see sauce-73q).
	byTitle := map[string]map[string]json.RawMessage{}
	for _, n := range body.Notes {
		var title string
		_ = json.Unmarshal(n["title"], &title)
		byTitle[title] = n
	}
	agent, ok := byTitle["agent"]
	if !ok {
		t.Fatal("agent note missing from list")
	}
	var agentType string
	_ = json.Unmarshal(agent["author_type"], &agentType)
	if agentType != testAuthorTypeAgent {
		t.Errorf("agent author_type: got %q, want %q", agentType, testAuthorTypeAgent)
	}
	var agentID string
	_ = json.Unmarshal(agent["author_id"], &agentID)
	if agentID != testAuthorIDExtractor {
		t.Errorf("agent author_id: got %q, want %q", agentID, testAuthorIDExtractor)
	}
	human, ok := byTitle["human"]
	if !ok {
		t.Fatal("human note missing from list")
	}
	var humanType string
	_ = json.Unmarshal(human["author_type"], &humanType)
	if humanType != testAuthorTypeHuman {
		t.Errorf("human author_type default: got %q, want %q", humanType, testAuthorTypeHuman)
	}
	if string(human["author_id"]) != "null" {
		t.Errorf("human author_id default raw: got %s, want null", string(human["author_id"]))
	}
}

// TestNotes_Create_WireFormatIsSnakeCase locks the JSON tag style: the
// request fields must be exactly "author_type" and "author_id". Because the
// handler uses DisallowUnknownFields, a camelCase key would 400, and a
// snake_case key must succeed. This test sends both shapes against the same
// route and asserts: snake_case -> 201, camelCase -> 400. Mutation guard
// for anyone who hand-rolls camelCase tags later.
func TestNotes_Create_WireFormatIsSnakeCase(t *testing.T) {
	t.Parallel()

	t.Run("snake_case accepted", func(t *testing.T) {
		t.Parallel()
		store := newFakeNoteStore()
		tenant := uuid.New()
		project := uuid.New()
		store.seedProject(project, tenant)
		srv := httptest.NewServer(notesTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{"title":"t","body":"b","author_type":"ce:AgentAuthor","author_id":"x"}`)
		resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusCreated {
			t.Fatalf("snake_case status: got %d, want 201", resp.StatusCode)
		}
	})

	t.Run("camelCase rejected as unknown field", func(t *testing.T) {
		t.Parallel()
		store := newFakeNoteStore()
		tenant := uuid.New()
		project := uuid.New()
		store.seedProject(project, tenant)
		srv := httptest.NewServer(notesTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{"title":"t","body":"b","authorType":"ce:AgentAuthor","authorId":"x"}`)
		resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("camelCase status: got %d, want 400 (DisallowUnknownFields must keep rejecting non-canonical keys)", resp.StatusCode)
		}
		if len(store.createInputs) != 0 {
			t.Errorf("store.Create called for camelCase keys: %v", store.createInputs)
		}
	})
}

// TestNotes_Create_EmptyAuthorTypeUsesDefault sends author_type:"" and
// expects the server to substitute the column default (ce:HumanAuthor),
// matching the existing pattern for "type" (COALESCE(NULLIF($N, ”), ...)).
// Sending author_id:"" similarly nulls the id.
func TestNotes_Create_EmptyAuthorTypeUsesDefault(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("a7770000-aaaa-7777-aaaa-aaaa77770000")
	project := uuid.MustParse("a8880000-aaaa-8888-aaaa-aaaa88880000")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": "",
		"author_id":   "",
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 (empty author_type/id must coerce to defaults, not 400)", resp.StatusCode)
	}
	var raw map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode: %v", err)
	}
	var gotType string
	if err := json.Unmarshal(raw["author_type"], &gotType); err != nil {
		t.Fatalf("author_type decode: %v", err)
	}
	if gotType != testAuthorTypeHuman {
		t.Errorf("author_type empty-string sentinel: got %q, want %q", gotType, testAuthorTypeHuman)
	}
	if string(raw["author_id"]) != "null" {
		t.Errorf("author_id empty-string sentinel raw: got %s, want null", string(raw["author_id"]))
	}
}

// TestNotes_Create_LongAuthorIDAccepted ensures author_id, which Brain
// treats as opaque, is not rejected for being long-but-reasonable. Bird's
// extractor identity strings are well under any sensible cap; we exercise
// a typical shape so the contract documents that there is no Brain-side
// length validation today (matches schema: author_id is plain TEXT).
func TestNotes_Create_LongAuthorIDAccepted(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("a9990000-aaaa-9999-aaaa-aaaa99990000")
	project := uuid.MustParse("aaaa0000-aaaa-0000-aaaa-aaaa00000000")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	authorID := "finch-extractor:" + strings.Repeat("x", 200) + ":1.0.0"
	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": testAuthorTypeAgent,
		"author_id":   authorID,
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 (author_id is opaque TEXT — no length cap)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["author_id"] != authorID {
		t.Errorf("author_id: got %v, want %q", got["author_id"], authorID)
	}
}

// ============================================================================
// T2a — validateNoteInput coverage of author_type / author_id (sauce-pvqv RED).
//
// Today author_type and author_id skip the validateText pipeline that title,
// body, type, and aliases all run through. These tests pin the per-field caps
// (maxAuthorTypeLen=64, maxAuthorIDLen=256), the NUL-byte / invalid-UTF-8
// rejection, and the asymmetric whitespace rule: whitespace-only author_type
// is rejected (matches title), but whitespace-only author_id is ALLOWED
// because Brain treats it as opaque-from-Bird (some identity schemes may
// legitimately have whitespace in their ids).
// ============================================================================

// TestNotes_Create_AuthorTypeMaxLength caps author_type at 64 runes — same
// budget as the existing maxNoteTypeLen. A 65-char value must 400.
func TestNotes_Create_AuthorTypeMaxLength(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	overLong := strings.Repeat("a", 65) // one past the 64-rune cap
	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": overLong,
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (author_type over 64 runes must be rejected)", resp.StatusCode)
	}
	var errResp map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&errResp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if errResp["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", errResp["code"])
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for over-long author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorIDMaxLength caps author_id at 256 runes. Bird's
// extractor identity strings sit well under this; the cap exists so callers
// cannot push arbitrary kilobytes into a TEXT column via this opaque field.
func TestNotes_Create_AuthorIDMaxLength(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	overLong := strings.Repeat("a", 257) // one past the 256-rune cap
	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": testAuthorTypeAgent,
		"author_id":   overLong,
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (author_id over 256 runes must be rejected)", resp.StatusCode)
	}
	var errResp map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&errResp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if errResp["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", errResp["code"])
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for over-long author_id: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorTypeRejectsNUL ensures NUL bytes inside author_type
// are caught by validateText, the same way they are for title/body/type.
func TestNotes_Create_AuthorTypeRejectsNUL(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": "ce:Human\x00Author",
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (NUL byte in author_type must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for NUL author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorIDRejectsNUL — same NUL-byte guard for author_id.
func TestNotes_Create_AuthorIDRejectsNUL(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": testAuthorTypeAgent,
		"author_id":   "agent\x00id",
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (NUL byte in author_id must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for NUL author_id: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorTypeRejectsInvalidUTF8 sends a raw 0xFF byte inside
// author_type. encoding/json rejects invalid UTF-8 in JSON strings outright,
// so we hand-craft the JSON bytes to bypass json.Marshal's validation and
// ensure the handler-side validateText catches it.
func TestNotes_Create_AuthorTypeRejectsInvalidUTF8(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Hand-built JSON with a raw 0xFF byte inside the author_type literal.
	// Go's json.Decoder enforces UTF-8 on string values, so the request will
	// fail at decode-time today (400 invalid_request) — that's already a
	// rejection. Once author_type goes through validateText, even if the
	// caller smuggles bytes via Unicode escapes (� type tricks), the
	// helper rejects invalid runes too. Either path yields 400.
	body := []byte(`{"title":"t","body":"b","author_type":"ce:Bad` + "\xff" + `Author"}`)
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (invalid UTF-8 in author_type must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for invalid-UTF-8 author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorTypeRejectsReplacementChar guards the U+FFFD check
// that sits AFTER validateText. Callers can smuggle the replacement character
// directly via a JSON � escape — that byte sequence is valid UTF-8 (so
// utf8.ValidString accepts it) but is the canonical decoder substitution for
// invalid input, so a legitimate ce:* identifier never contains it. Drop the
// guard and this test fails: the decoded "ce:Bad�Author" string would
// reach the store as a real author_type value.
func TestNotes_Create_AuthorTypeRejectsReplacementChar(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// JSON � escape: decoder produces a valid UTF-8 U+FFFD rune. validateText
	// (utf8.ValidString) cannot see this; only the dedicated guard catches it.
	body := []byte(`{"title":"t","body":"b","author_type":"ce:Bad�Author"}`)
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (U+FFFD in author_type must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for U+FFFD author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorTypeRejectsWhitespaceOnly mirrors the title rule:
// "   " is meaningless for author_type and must be rejected at the boundary.
// Without this, a literal 3-space author_type persists as "   " and short-
// circuits the COALESCE-default in the store (because the value is non-empty).
func TestNotes_Create_AuthorTypeRejectsWhitespaceOnly(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": "   ",
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (whitespace-only author_type must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for whitespace-only author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_AuthorIDAllowsWhitespaceOnly pins the asymmetric rule:
// author_id is opaque-from-Bird, so we do NOT trim or reject whitespace-only
// values. A future "tidy validation" change that adds TrimSpace+empty-check
// to author_id would silently break callers using identity schemes that
// allow whitespace. This test is a regression guard.
func TestNotes_Create_AuthorIDAllowsWhitespaceOnly(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"author_type": testAuthorTypeAgent,
		"author_id":   "   ",
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 (whitespace-only author_id must be allowed — opaque)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["author_id"] != "   " {
		t.Errorf("author_id: got %v, want %q (must echo verbatim, not trim)", got["author_id"], "   ")
	}
}

// ============================================================================
// T2b — Raw-shape ingestion lifts author_* from YAML frontmatter (sauce-pvqv).
//
// The raw-shape POST path currently dumps every non-typed YAML key into
// fm.Extra and then assigns the whole map to in.Frontmatter. Author fields
// land in the JSONB grab-bag instead of the dedicated columns, becoming
// invisible to typed queries and the API response. These tests pin the lift:
// after frontmatter.Parse, author_type and author_id must be hoisted out of
// Extra into NoteInput's typed fields.
// ============================================================================

// TestNotes_Create_RawImport_LiftsAuthorType verifies a YAML author_type
// makes it onto the dedicated column AND is removed from frontmatter.
func TestNotes_Create_RawImport_LiftsAuthorType(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\nauthor_type: ce:AgentAuthor\ntitle: t\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["author_type"] != testAuthorTypeAgent {
		t.Errorf("author_type: got %v, want %q (must be lifted from YAML frontmatter)", got["author_type"], testAuthorTypeAgent)
	}
	// Critical: the lifted key must NOT remain in frontmatter — otherwise it
	// is dual-stored and a PUT could race a stale value back.
	fm, _ := got["frontmatter"].(map[string]any)
	if _, leaked := fm["author_type"]; leaked {
		t.Errorf("author_type leaked into frontmatter map: %v (must be lifted out, not duplicated)", fm)
	}
}

// TestNotes_Create_RawImport_LiftsAuthorID — same lift for author_id.
func TestNotes_Create_RawImport_LiftsAuthorID(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\nauthor_id: my-agent\ntitle: t\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["author_id"] != "my-agent" {
		t.Errorf("author_id: got %v, want %q (must be lifted from YAML frontmatter)", got["author_id"], "my-agent")
	}
	fm, _ := got["frontmatter"].(map[string]any)
	if _, leaked := fm["author_id"]; leaked {
		t.Errorf("author_id leaked into frontmatter map: %v (must be lifted out, not duplicated)", fm)
	}
}

// TestNotes_Create_RawImport_AuthorTypeNonStringRejected — YAML allows
// scalar ints (e.g. `author_type: 42`); fm.Extra would store it as int.
// The handler must reject non-string values rather than silently coerce.
func TestNotes_Create_RawImport_AuthorTypeNonStringRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\nauthor_type: 42\ntitle: t\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (non-string author_type in YAML must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for non-string author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_RawImport_AuthorIDEmptyStringNullified — YAML
// `author_id: ""` must map to SQL NULL, matching the typed-shape handler.
func TestNotes_Create_RawImport_AuthorIDEmptyStringNullified(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\nauthor_id: \"\"\ntitle: t\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	respBytes, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read body: %v", err)
	}
	var raw2 map[string]json.RawMessage
	if err := json.Unmarshal(respBytes, &raw2); err != nil {
		t.Fatalf("decode raw: %v", err)
	}
	if string(raw2["author_id"]) != "null" {
		t.Errorf("author_id raw: got %s, want null (empty-string YAML author_id must nullify)", string(raw2["author_id"]))
	}
	// Lift evidence: frontmatter must NOT carry author_id either. Today (pre-GREEN)
	// the empty string lands in Extra and leaks into the response frontmatter.
	var got map[string]any
	if err := json.Unmarshal(respBytes, &got); err != nil {
		t.Fatalf("decode any: %v", err)
	}
	fm, _ := got["frontmatter"].(map[string]any)
	if _, leaked := fm["author_id"]; leaked {
		t.Errorf("empty-string author_id leaked into frontmatter: %v (must be lifted out)", fm)
	}
}

// TestNotes_Create_RawImport_LiftedAuthorTypeIsValidated guards the lift's
// placement in the request flow: the lift must happen BEFORE validateNoteInput
// so an over-length / NUL-byte / U+FFFD author_type from YAML is rejected the
// same way as a typed-shape author_type. If a future refactor moves the lift
// past the validation call, the unvalidated value reaches the store and this
// test fails.
func TestNotes_Create_RawImport_LiftedAuthorTypeIsValidated(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// 65-rune author_type — one past maxAuthorTypeLen (64).
	overLong := strings.Repeat("a", 65)
	raw := "---\nauthor_type: " + overLong + "\ntitle: t\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (over-length lifted author_type must be rejected)", resp.StatusCode)
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called for over-length lifted author_type: %v", store.createInputs)
	}
}

// TestNotes_Create_RawImport_FrontmatterEmptyAfterLift — once both author_*
// keys are lifted, a YAML doc that contained only those plus title must end
// up with an empty frontmatter map on the wire (no leftover author_* keys).
func TestNotes_Create_RawImport_FrontmatterEmptyAfterLift(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\ntitle: t\nauthor_type: ce:AgentAuthor\nauthor_id: agent-7\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	fm, _ := got["frontmatter"].(map[string]any)
	if _, leaked := fm["author_type"]; leaked {
		t.Errorf("author_type leaked into frontmatter: %v", fm)
	}
	if _, leaked := fm["author_id"]; leaked {
		t.Errorf("author_id leaked into frontmatter: %v", fm)
	}
	if len(fm) != 0 {
		t.Errorf("frontmatter map should be empty after lift, got %v", fm)
	}
}

// ============================================================================
// T2c — PUT frontmatter scrub (sauce-pvqv RED).
//
// updateNoteRequest accepts arbitrary `frontmatter map[string]any`. A PUT with
// frontmatter:{"author_type": "..."} would defeat the create-only immutability
// guard — the value lives in the JSONB blob and is returned in API responses
// (red-team finding #4). The handler must scrub author_type / author_id from
// the inbound frontmatter and 400 if either is present.
// ============================================================================

// putT2cSeedNote posts a typed note and returns its id, for tests that need a
// real id to PUT against. Helper keeps the actual T2c assertions terse.
func putT2cSeedNote(t *testing.T, srv *httptest.Server, tenant, project uuid.UUID) string {
	t.Helper()
	createBody, _ := json.Marshal(map[string]any{"title": "seed", "body": "b"})
	cr := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, createBody)
	defer cr.Body.Close()
	if cr.StatusCode != http.StatusCreated {
		t.Fatalf("seed create status: got %d, want 201", cr.StatusCode)
	}
	var created struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(cr.Body).Decode(&created); err != nil {
		t.Fatalf("decode seed: %v", err)
	}
	return created.ID
}

// TestNotes_Update_RejectsAuthorTypeInFrontmatter pins the scrub: a PUT body
// with frontmatter.author_type must 400, not silently land the value in the
// JSONB blob.
func TestNotes_Update_RejectsAuthorTypeInFrontmatter(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	id := putT2cSeedNote(t, srv, tenant, project)
	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"frontmatter": map[string]any{"author_type": "ce:HumanAuthor"},
	})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+id, tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (frontmatter.author_type must be scrubbed)", resp.StatusCode)
	}
	var errResp map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&errResp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if errResp["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", errResp["code"])
	}
}

// TestNotes_Update_RejectsAuthorIDInFrontmatter — same scrub for author_id.
func TestNotes_Update_RejectsAuthorIDInFrontmatter(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	id := putT2cSeedNote(t, srv, tenant, project)
	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"frontmatter": map[string]any{"author_id": "smuggled-id"},
	})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+id, tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (frontmatter.author_id must be scrubbed)", resp.StatusCode)
	}
	var errResp map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&errResp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if errResp["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", errResp["code"])
	}
}

// TestNotes_Update_AllowsArbitraryFrontmatterKey ensures the scrub is
// targeted, not a blanket frontmatter ban. A custom key like "my_custom_key"
// must still round-trip through PUT.
func TestNotes_Update_AllowsArbitraryFrontmatterKey(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	id := putT2cSeedNote(t, srv, tenant, project)
	body, _ := json.Marshal(map[string]any{
		"title":       "t",
		"body":        "b",
		"frontmatter": map[string]any{"my_custom_key": "value"},
	})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+id, tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (non-reserved frontmatter keys must pass through)", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	fm, _ := got["frontmatter"].(map[string]any)
	if fm["my_custom_key"] != "value" {
		t.Errorf("frontmatter.my_custom_key: got %v, want %q", fm["my_custom_key"], "value")
	}
}

// TestNotes_Update_RejectsBothReservedFrontmatterKeys — PUT with both
// reserved keys at once must still 400 (single error). Locks the precedence
// so a future implementation that only checks one key fails this test.
func TestNotes_Update_RejectsBothReservedFrontmatterKeys(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.New()
	project := uuid.New()
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	id := putT2cSeedNote(t, srv, tenant, project)
	body, _ := json.Marshal(map[string]any{
		"title": "t",
		"body":  "b",
		"frontmatter": map[string]any{
			"author_type": "ce:HumanAuthor",
			"author_id":   "y",
		},
	})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+id, tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (both reserved keys present must 400)", resp.StatusCode)
	}
	var errResp map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&errResp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if errResp["code"] != "invalid_request" {
		t.Errorf("code: got %v, want invalid_request", errResp["code"])
	}
	// The error message should mention at least one of the offending keys so
	// callers can see what to remove. We accept either name (single error,
	// not a list, per the spec).
	msg, _ := errResp["error"].(string)
	if !strings.Contains(msg, "author_type") && !strings.Contains(msg, "author_id") {
		t.Errorf("error message %q should mention author_type or author_id", msg)
	}
}

// TestNotes_Update_RejectsAuthorFields documents the create-only contract
// for author_type / author_id: PUT /v1/notes/{id} uses
// DisallowUnknownFields, and updateNoteRequest deliberately omits the
// author fields so callers can't relabel the author after creation. If a
// future change adds these fields to updateNoteRequest, this test fails —
// flag the design decision before it ships. Bird does not pass author
// fields on update today, and Brain's audit story assumes immutable
// authorship.
func TestNotes_Update_RejectsAuthorFields(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ab000000-aaaa-0000-aaaa-aaaaab000000")
	project := uuid.MustParse("ab000000-aaaa-0000-aaaa-aaaaab000001")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Seed a note via the typed POST so we have a real id to PUT against.
	createBody, _ := json.Marshal(map[string]any{"title": "t", "body": "b"})
	cr := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, createBody)
	if cr.StatusCode != http.StatusCreated {
		cr.Body.Close()
		t.Fatalf("create status: got %d, want 201", cr.StatusCode)
	}
	var created struct {
		ID string `json:"id"`
	}
	_ = json.NewDecoder(cr.Body).Decode(&created)
	cr.Body.Close()

	for _, field := range []string{"author_type", "author_id"} {
		field := field
		t.Run(field, func(t *testing.T) {
			t.Parallel()
			body, _ := json.Marshal(map[string]any{
				"title": "t",
				"body":  "b",
				field:   "ce:AgentAuthor",
			})
			resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+created.ID, tenant, body)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("PUT with %s: got %d, want 400 (DisallowUnknownFields must reject author fields on update)", field, resp.StatusCode)
			}
		})
	}
}

// TestNotes_Update_PreservesAuthor is the COVERAGE counterpart of
// TestNotes_Update_RejectsAuthorFields (sauce-pvqv C1). The reject-test
// proves that PUT bodies CONTAINING author_type / author_id are 400'd, but
// it does not cover the path where a normal PUT (no author fields, just
// title/body/frontmatter) lands successfully and the existing author fields
// survive untouched. Without this guard, a future refactor that accidentally
// blanks author_type or author_id on Update would slip past the existing
// suite — both at the API layer (handler -> store) and the response shape.
//
// Contract pinned:
//   - PUT 200, response shows updated title/body, but author_type and
//     author_id match the values the note was CREATED with.
//   - GET round-trip after PUT confirms the persisted note still carries the
//     original author fields (so the assertion is not just about response
//     decoration but real persistence through the store).
func TestNotes_Update_PreservesAuthor(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ac000000-aaaa-0000-aaaa-aaaaac000000")
	project := uuid.MustParse("ac000000-aaaa-0000-aaaa-aaaaac000001")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Seed: POST a note with explicit author fields so we know the values
	// that must survive the update.
	createBody, _ := json.Marshal(map[string]any{
		"title":       "original",
		"body":        "original body",
		"author_type": testAuthorTypeAgent,
		"author_id":   "test-agent-1",
	})
	cr := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, createBody)
	if cr.StatusCode != http.StatusCreated {
		cr.Body.Close()
		t.Fatalf("create status: got %d, want 201", cr.StatusCode)
	}
	var created struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(cr.Body).Decode(&created); err != nil {
		cr.Body.Close()
		t.Fatalf("decode create: %v", err)
	}
	cr.Body.Close()

	// Act: PUT a normal update — new title, new body, a frontmatter key — but
	// no author fields anywhere. Exercises the full update path.
	updateBody, _ := json.Marshal(map[string]any{
		"title":       "new title",
		"body":        "new body",
		"frontmatter": map[string]any{"my_key": "v"},
	})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+created.ID, tenant, updateBody)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("put status: got %d, want 200", resp.StatusCode)
	}
	var updated map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&updated); err != nil {
		t.Fatalf("decode put: %v", err)
	}
	if updated["title"] != "new title" {
		t.Errorf("put title: got %v, want %q", updated["title"], "new title")
	}
	if updated["body"] != "new body" {
		t.Errorf("put body: got %v, want %q", updated["body"], "new body")
	}
	if updated["author_type"] != testAuthorTypeAgent {
		t.Errorf("put author_type: got %v, want %q (must be unchanged)", updated["author_type"], testAuthorTypeAgent)
	}
	if updated["author_id"] != "test-agent-1" {
		t.Errorf("put author_id: got %v, want %q (must be unchanged)", updated["author_id"], "test-agent-1")
	}

	// GET round-trip: independent read path confirms persistence, not just
	// the Update return shape.
	getResp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+created.ID, tenant, nil)
	defer getResp.Body.Close()
	if getResp.StatusCode != http.StatusOK {
		t.Fatalf("get status: got %d, want 200", getResp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(getResp.Body).Decode(&got); err != nil {
		t.Fatalf("decode get: %v", err)
	}
	if got["author_type"] != testAuthorTypeAgent {
		t.Errorf("get author_type: got %v, want %q (must persist after PUT)", got["author_type"], testAuthorTypeAgent)
	}
	if got["author_id"] != "test-agent-1" {
		t.Errorf("get author_id: got %v, want %q (must persist after PUT)", got["author_id"], "test-agent-1")
	}
}
