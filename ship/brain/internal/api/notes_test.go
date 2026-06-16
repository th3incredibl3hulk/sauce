package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// doNotes sends an authenticated, tenanted request and returns the response.
// Mirrors doProjects in projects_test.go so tests stay shape-compatible.
func doNotes(t *testing.T, srv *httptest.Server, method, path string, tenant uuid.UUID, body []byte) *http.Response {
	t.Helper()
	var rdr *bytes.Reader
	if body != nil {
		rdr = bytes.NewReader(body)
	}
	var req *http.Request
	var err error
	if rdr != nil {
		req, err = http.NewRequest(method, srv.URL+path, rdr)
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
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do %s %s: %v", method, path, err)
	}
	return resp
}

// ---------- LIST ----------

func TestNotes_List_Empty(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+project.String()+"/notes", tenant, nil)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Notes []map[string]any `json:"notes"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body.Notes == nil {
		t.Fatal("notes key missing or null; want empty array")
	}
	if len(body.Notes) != 0 {
		t.Fatalf("notes: got %d, want 0", len(body.Notes))
	}
}

func TestNotes_List_FiltersByProjectAndTenant(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	projA := uuid.MustParse("aaaa1111-aaaa-1111-aaaa-aaaa11111111")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	store.seedProject(projA, tenantA)
	store.seedProject(projB, tenantB)
	if _, err := store.Create(context.Background(), tenantA, NoteInput{ProjectID: projA, Title: "n-a", Body: "ba"}); err != nil {
		t.Fatalf("seed A: %v", err)
	}
	if _, err := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "n-b", Body: "bb"}); err != nil {
		t.Fatalf("seed B: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+projA.String()+"/notes", tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Notes []map[string]any `json:"notes"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(body.Notes) != 1 {
		t.Fatalf("notes: got %d, want 1", len(body.Notes))
	}
	if body.Notes[0]["title"] != "n-a" {
		t.Errorf("title: got %v, want n-a", body.Notes[0]["title"])
	}
	// Phase 3b sauce-lsly: Note wire shape exports tenant_id so Bird can
	// authorize against the parent tenant without a separate lookup. The list
	// response must surface the seeded tenant for each note, mirroring the
	// Project wire shape.
	gotTenant, present := body.Notes[0]["tenant_id"]
	if !present {
		t.Fatal("response missing tenant_id field on listed note")
	}
	if gotTenant != tenantA.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenantA)
	}
}

// Cross-tenant: tenant A asking for notes inside a project owned by tenant B
// must get 404 — prevents existence probing via the empty-list oracle.
func TestNotes_List_CrossTenantHidesNotes(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aaaa2222-aaaa-2222-aaaa-aaaa22222222")
	tenantB := uuid.MustParse("bbbb2222-bbbb-2222-bbbb-bbbb22222222")
	projB := uuid.MustParse("bbbb3333-bbbb-3333-bbbb-bbbb33333333")
	store.seedProject(projB, tenantB)
	if _, err := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "secret", Body: "x"}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+projB.String()+"/notes", tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant list must not expose existence)", resp.StatusCode)
	}
}

func TestNotes_List_FiltersByType(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("33333333-3333-3333-3333-333333333333")
	project := uuid.MustParse("44444444-4444-4444-4444-444444444444")
	store.seedProject(project, tenant)
	if _, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Type: "ce:Note", Title: "n", Body: "b"}); err != nil {
		t.Fatalf("seed1: %v", err)
	}
	if _, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Type: "ce:Bookmark", Title: "bm", Body: "b"}); err != nil {
		t.Fatalf("seed2: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+project.String()+"/notes?type=ce:Bookmark", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Notes []map[string]any `json:"notes"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(body.Notes) != 1 {
		t.Fatalf("notes: got %d, want 1", len(body.Notes))
	}
	if body.Notes[0]["type"] != "ce:Bookmark" {
		t.Errorf("type: got %v, want ce:Bookmark", body.Notes[0]["type"])
	}
}

func TestNotes_List_InvalidProjectUUID(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("55555555-5555-5555-5555-555555555555")

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/garbage/notes", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	if len(store.listProjects) != 0 {
		t.Error("store.ListByProject must not be called for invalid project UUID")
	}
}

// uuid.Nil as the {pid} segment must 400 — same hardening as parseNoteID.
// Mutation: removing `|| id == uuid.Nil` from parseProjectIDFromPath would
// otherwise reach the store with the all-zero project id.
func TestNotes_List_NilProjectUUIDRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("eeee5555-eeee-5555-eeee-eeee55555555")

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+uuid.Nil.String()+"/notes", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for uuid.Nil project id", resp.StatusCode)
	}
	if len(store.listProjects) != 0 {
		t.Error("store.ListByProject must not be called for nil project UUID")
	}
}

// ---------- CREATE (typed JSON) ----------

func TestNotes_Create_Success(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("66666666-6666-6666-6666-666666666666")
	project := uuid.MustParse("77777777-7777-7777-7777-777777777777")
	store.seedProject(project, tenant)
	mintedID := uuid.MustParse("88888888-8888-8888-8888-888888888888")
	store.createIDToMint = mintedID

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title":   "Hello",
		"body":    "world",
		"type":    "ce:Note",
		"aliases": []string{"hi", "howdy"},
		"frontmatter": map[string]any{
			"tags": []string{"x", "y"},
		},
	})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	wantLoc := "/v1/notes/" + mintedID.String()
	if got := resp.Header.Get("Location"); got != wantLoc {
		t.Errorf("Location header: got %q, want %q", got, wantLoc)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["id"] != mintedID.String() {
		t.Errorf("id: got %v, want %s", got["id"], mintedID)
	}
	if got["title"] != "Hello" {
		t.Errorf("title: got %v, want Hello", got["title"])
	}
	if got["body"] != "world" {
		t.Errorf("body: got %v, want world", got["body"])
	}
	// Phase 3b sauce-lsly: Create response must include tenant_id matching the
	// tenant header — Bird relies on this on the typed wire shape.
	gotTenant, present := got["tenant_id"]
	if !present {
		t.Fatal("response missing tenant_id field on created note")
	}
	if gotTenant != tenant.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenant)
	}
	// Aliases round-trip.
	aliases, ok := got["aliases"].([]any)
	if !ok || len(aliases) != 2 {
		t.Fatalf("aliases: got %v, want [hi howdy]", got["aliases"])
	}
	// Store saw the right tenant + project.
	if len(store.createTenants) != 1 || store.createTenants[0] != tenant {
		t.Errorf("Create tenant arg: got %v, want [%s]", store.createTenants, tenant)
	}
	if store.createInputs[0].ProjectID != project {
		t.Errorf("Create project arg: got %s, want %s", store.createInputs[0].ProjectID, project)
	}
}

func TestNotes_Create_RejectsInvalidBody(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999999")
	project := uuid.MustParse("aaaa9999-aaaa-9999-aaaa-aaaa99999999")

	cases := []struct {
		name string
		body string
	}{
		{"missing title", `{"body":"x"}`},
		{"empty title", `{"title":"","body":"x"}`},
		{"title too long", fmt.Sprintf(`{"title":%q,"body":"x"}`, strings.Repeat("a", maxNoteTitleLen+1))},
		{"type too long", fmt.Sprintf(`{"title":"t","body":"x","type":%q}`, strings.Repeat("a", maxNoteTypeLen+1))},
		{"too many aliases", `{"title":"t","body":"x","aliases":` + manyAliases(maxNoteAliasCount+1) + `}`},
		{"alias too long", fmt.Sprintf(`{"title":"t","body":"x","aliases":[%q]}`, strings.Repeat("a", maxNoteAliasLen+1))},
		{"invalid json", `{not json`},
		{"empty body", ``},
		{"unknown field", `{"title":"t","body":"x","tenant_id":"00000000-0000-0000-0000-000000000000"}`},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			store.seedProject(project, tenant)
			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, []byte(tc.body))
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("status: got %d, want 400", resp.StatusCode)
			}
			var b map[string]string
			_ = json.NewDecoder(resp.Body).Decode(&b)
			if b["code"] != "invalid_request" {
				t.Errorf("code: got %q, want invalid_request", b["code"])
			}
			if len(store.createInputs) != 0 {
				t.Errorf("store.Create called for invalid input: %v", store.createInputs)
			}
		})
	}
}

func manyAliases(n int) string {
	parts := make([]string, n)
	for i := range parts {
		parts[i] = fmt.Sprintf("%q", fmt.Sprintf("a%d", i))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func TestNotes_Create_NullByteRejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("aaaa4444-aaaa-4444-aaaa-aaaa44444444")
	project := uuid.MustParse("bbbb4444-bbbb-4444-bbbb-bbbb44444444")

	cases := []struct {
		name string
		body string
	}{
		{"null in title", `{"title":"bad` + "\x00" + `","body":"ok"}`},
		{"null in body", `{"title":"ok","body":"bad` + "\x00" + `"}`},
		{"null in alias", `{"title":"ok","body":"ok","aliases":["bad` + "\x00" + `"]}`},
		{"null in type", `{"title":"ok","body":"ok","type":"bad` + "\x00" + `"}`},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			store.seedProject(project, tenant)
			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, []byte(tc.body))
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("%s: status got %d, want 400", tc.name, resp.StatusCode)
			}
			if len(store.createInputs) != 0 {
				t.Errorf("store.Create called with null byte: %v", store.createInputs)
			}
		})
	}
}

// Multi-byte UTF-8 title at exactly maxNoteTitleLen runes must succeed.
func TestNotes_Create_MultibyteTitleAtBoundary(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aaaa5555-aaaa-5555-aaaa-aaaa55555555")
	project := uuid.MustParse("bbbb5555-bbbb-5555-bbbb-bbbb55555555")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	title := strings.Repeat("é", maxNoteTitleLen)
	body, _ := json.Marshal(map[string]string{"title": title, "body": "x"})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 (multibyte at boundary)", resp.StatusCode)
	}
}

// Body > 1 MiB must be rejected with 413 payload_too_large.
func TestNotes_Create_OversizedBodyRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aaaa6666-aaaa-6666-aaaa-aaaa66666666")
	project := uuid.MustParse("bbbb6666-bbbb-6666-bbbb-bbbb66666666")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	oversized := fmt.Sprintf(`{"title":"t","body":%q}`, strings.Repeat("x", maxNoteRequestBytes+1))
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, []byte(oversized))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("status: got %d, want 413 for oversized body", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "payload_too_large" {
		t.Errorf("code: got %q, want payload_too_large", b["code"])
	}
	if len(store.createInputs) != 0 {
		t.Errorf("store.Create called with oversized body: %v", store.createInputs)
	}
}

// Cross-tenant: POST into a project owned by another tenant must be 404.
func TestNotes_Create_CrossTenantReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aaaa7777-aaaa-7777-aaaa-aaaa77777777")
	tenantB := uuid.MustParse("bbbb7777-bbbb-7777-bbbb-bbbb77777777")
	projB := uuid.MustParse("cccc7777-cccc-7777-cccc-cccc77777777")
	store.seedProject(projB, tenantB)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"title": "intruder", "body": "x"})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+projB.String()+"/notes", tenantA, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant create)", resp.StatusCode)
	}
}

// ---------- CREATE (raw import path) ----------

func TestNotes_Create_RawImport_WithFrontmatter(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aaaa8888-aaaa-8888-aaaa-aaaa88888888")
	project := uuid.MustParse("bbbb8888-bbbb-8888-bbbb-bbbb88888888")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\n" +
		"title: From Frontmatter\n" +
		"type: ce:Bookmark\n" +
		"aliases:\n  - alpha\n  - beta\n" +
		"tags:\n  - one\n" +
		"---\n" +
		"This is the body.\n"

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
	if got["title"] != "From Frontmatter" {
		t.Errorf("title: got %v, want From Frontmatter", got["title"])
	}
	if got["type"] != "ce:Bookmark" {
		t.Errorf("type: got %v, want ce:Bookmark", got["type"])
	}
	bodyStr, _ := got["body"].(string)
	if !strings.Contains(bodyStr, "This is the body.") {
		t.Errorf("body: got %q, want it to contain the post-frontmatter content", bodyStr)
	}
	if strings.Contains(bodyStr, "title: From Frontmatter") {
		t.Errorf("body leaked frontmatter: %q", bodyStr)
	}
	aliases, _ := got["aliases"].([]any)
	if len(aliases) != 2 {
		t.Errorf("aliases: got %v, want 2", aliases)
	}
}

func TestNotes_Create_RawImport_NoFrontmatter(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aaaa9999-aaaa-9999-aaaa-aaaa99999999")
	project := uuid.MustParse("bbbb9999-bbbb-9999-bbbb-bbbb99999999")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// No frontmatter — but raw import requires SOMETHING to derive a title
	// from. We require callers to either supply typed JSON OR include
	// frontmatter with a title. Bare-raw with no title is a 400.
	body, _ := json.Marshal(map[string]string{"raw": "Just a body, no fences here.\n"})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (raw without title)", resp.StatusCode)
	}
}

func TestNotes_Create_RawImport_MalformedYAML(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("cccc1111-cccc-1111-cccc-cccc11111111")
	project := uuid.MustParse("dddd1111-dddd-1111-dddd-dddd11111111")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\ntitle: ok\n  bad: : :\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for malformed YAML", resp.StatusCode)
	}
}

func TestNotes_Create_RawImport_UnterminatedFence(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("cccc2222-cccc-2222-cccc-cccc22222222")
	project := uuid.MustParse("dddd2222-dddd-2222-dddd-dddd22222222")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\ntitle: ok\nbody-without-closing-fence\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for unterminated frontmatter", resp.StatusCode)
	}
}

// ---------- GET BY ID ----------

func TestNotes_Get_Success(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("eeee1111-eeee-1111-eeee-eeee11111111")
	project := uuid.MustParse("ffff1111-ffff-1111-ffff-ffff11111111")
	store.seedProject(project, tenant)
	n, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "got-me", Body: "b"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+n.ID.String(), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["id"] != n.ID.String() {
		t.Errorf("id: got %v, want %s", got["id"], n.ID)
	}
	if got["title"] != "got-me" {
		t.Errorf("title: got %v, want got-me", got["title"])
	}
	// Phase 3b sauce-lsly: Get response must include tenant_id matching the
	// tenant header. Mirrors the Project Get wire shape.
	gotTenant, present := got["tenant_id"]
	if !present {
		t.Fatal("response missing tenant_id field on fetched note")
	}
	if gotTenant != tenant.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenant)
	}
}

func TestNotes_Get_InvalidUUID(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("eeee2222-eeee-2222-eeee-eeee22222222")

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/not-a-uuid", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	if len(store.getTenants) != 0 {
		t.Error("store.Get must not be called for invalid UUID")
	}
}

func TestNotes_Get_NilUUIDRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("eeee3333-eeee-3333-eeee-eeee33333333")

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+uuid.Nil.String(), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for uuid.Nil note id", resp.StatusCode)
	}
	if len(store.getTenants) != 0 {
		t.Error("store.Get must not be called for nil UUID")
	}
}

func TestNotes_Get_NotFound(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("eeee4444-eeee-4444-eeee-eeee44444444")

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+uuid.New().String(), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
}

func TestNotes_Get_DifferentTenantReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aaaa1010-aaaa-1010-aaaa-aaaa10101010")
	tenantB := uuid.MustParse("bbbb1010-bbbb-1010-bbbb-bbbb10101010")
	projB := uuid.MustParse("cccc1010-cccc-1010-cccc-cccc10101010")
	store.seedProject(projB, tenantB)
	n, err := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "B-owns", Body: "x"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+n.ID.String(), tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (must not leak existence as 403)", resp.StatusCode)
	}
}

// ---------- UPDATE ----------

func TestNotes_Update_Success(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("dddd0101-dddd-0101-dddd-dddd01010101")
	project := uuid.MustParse("dddd0202-dddd-0202-dddd-dddd02020202")
	store.seedProject(project, tenant)
	n, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "old", Body: "old"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]any{
		"title": "new", "body": "new body", "type": "ce:Note",
	})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["title"] != "new" {
		t.Errorf("title: got %v, want new", got["title"])
	}
	if got["body"] != "new body" {
		t.Errorf("body: got %v, want new body", got["body"])
	}
	// Phase 3b sauce-lsly: Update response must include tenant_id matching the
	// tenant header so the wire shape is uniform across List/Get/Create/Update.
	gotTenant, present := got["tenant_id"]
	if !present {
		t.Fatal("response missing tenant_id field on updated note")
	}
	if gotTenant != tenant.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenant)
	}
}

// PUT must NOT accept the raw-import shape — raw is a create-only ergonomic.
func TestNotes_Update_RejectsRawShape(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("dddd0303-dddd-0303-dddd-dddd03030303")
	project := uuid.MustParse("dddd0404-dddd-0404-dddd-dddd04040404")
	store.seedProject(project, tenant)
	n, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "ok", Body: "ok"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"raw": "---\ntitle: nope\n---\nbody\n"})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (raw on PUT must be rejected)", resp.StatusCode)
	}
}

func TestNotes_Update_DifferentTenantReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("dddd0505-dddd-0505-dddd-dddd05050505")
	tenantB := uuid.MustParse("dddd0606-dddd-0606-dddd-dddd06060606")
	projB := uuid.MustParse("dddd0707-dddd-0707-dddd-dddd07070707")
	store.seedProject(projB, tenantB)
	n, _ := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "B", Body: "B"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"title": "x", "body": "x"})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenantA, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
}

// ---------- DELETE ----------

func TestNotes_Delete_Success(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("eeee0808-eeee-0808-eeee-eeee08080808")
	project := uuid.MustParse("eeee0909-eeee-0909-eeee-eeee09090909")
	store.seedProject(project, tenant)
	n, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "doomed", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodDelete, "/v1/notes/"+n.ID.String(), tenant, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("status: got %d, want 204", resp.StatusCode)
	}
	if len(store.deleteTenants) != 1 || store.deleteTenants[0] != tenant {
		t.Errorf("Delete tenant arg: got %v, want [%s]", store.deleteTenants, tenant)
	}
}

func TestNotes_Delete_DifferentTenantReturns404AndIsNoOp(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("ffff0101-ffff-0101-ffff-ffff01010101")
	tenantB := uuid.MustParse("ffff0202-ffff-0202-ffff-ffff02020202")
	projB := uuid.MustParse("ffff0303-ffff-0303-ffff-ffff03030303")
	store.seedProject(projB, tenantB)
	n, _ := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "B", Body: "B"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodDelete, "/v1/notes/"+n.ID.String(), tenantA, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
	if _, err := store.Get(context.Background(), tenantB, n.ID); err != nil {
		t.Errorf("note deleted across tenants: %v", err)
	}
}

// ---------- LINKS ----------

func TestNotes_Link_Success(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aabb0101-aabb-0101-aabb-aabb01010101")
	project := uuid.MustParse("aabb0202-aabb-0202-aabb-aabb02020202")
	store.seedProject(project, tenant)
	from, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})
	to, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "to", Body: "y"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": to.ID.String()})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["from_note"] != from.ID.String() {
		t.Errorf("from_note: got %v, want %s", got["from_note"], from.ID)
	}
	if got["to_note"] != to.ID.String() {
		t.Errorf("to_note: got %v, want %s", got["to_note"], to.ID)
	}
	if got["rel_type"] != "ce:references" {
		t.Errorf("rel_type: got %v, want ce:references", got["rel_type"])
	}
}

func TestNotes_Link_SelfLinkRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aabb0303-aabb-0303-aabb-aabb03030303")
	project := uuid.MustParse("aabb0404-aabb-0404-aabb-aabb04040404")
	store.seedProject(project, tenant)
	n, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "n", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": n.ID.String()})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+n.ID.String()+"/links", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for self-link", resp.StatusCode)
	}
}

// Self-link detection MUST normalize UUID case — passing the same id but
// in different case (URL lower, body upper) must still be rejected as
// self-link. uuid.Parse already case-normalizes, so this pins behavior
// against accidental string-comparison regressions.
func TestNotes_Link_SelfLinkCaseInsensitive(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aabb1818-aabb-1818-aabb-aabb18181818")
	project := uuid.MustParse("aabb1919-aabb-1919-aabb-aabb19191919")
	store.seedProject(project, tenant)
	n, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "n", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// URL uses lowercase (uuid.String() default); body uses upper.
	body, _ := json.Marshal(map[string]string{"to_note": strings.ToUpper(n.ID.String())})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+n.ID.String()+"/links", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for case-different self-link", resp.StatusCode)
	}
}

func TestNotes_Link_DuplicateReturns409(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aabb0505-aabb-0505-aabb-aabb05050505")
	project := uuid.MustParse("aabb0606-aabb-0606-aabb-aabb06060606")
	store.seedProject(project, tenant)
	from, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})
	to, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "to", Body: "y"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": to.ID.String()})
	// First call succeeds.
	r1 := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenant, body)
	r1.Body.Close()
	if r1.StatusCode != http.StatusCreated {
		t.Fatalf("first link status: got %d, want 201", r1.StatusCode)
	}
	// Second call must be 409 (we choose honest-conflict over silent-idempotent).
	r2 := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenant, body)
	defer r2.Body.Close()
	if r2.StatusCode != http.StatusConflict {
		t.Fatalf("duplicate link status: got %d, want 409", r2.StatusCode)
	}
}

func TestNotes_Link_ToNoteMissingReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aabb0707-aabb-0707-aabb-aabb07070707")
	project := uuid.MustParse("aabb0808-aabb-0808-aabb-aabb08080808")
	store.seedProject(project, tenant)
	from, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": uuid.New().String()})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 for missing to_note", resp.StatusCode)
	}
}

func TestNotes_Link_CrossTenantToNoteReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aabb0909-aabb-0909-aabb-aabb09090909")
	tenantB := uuid.MustParse("aabb1010-aabb-1010-aabb-aabb10101010")
	projA := uuid.MustParse("aabb1111-aabb-1111-aabb-aabb11111111")
	projB := uuid.MustParse("aabb1212-aabb-1212-aabb-aabb12121212")
	store.seedProject(projA, tenantA)
	store.seedProject(projB, tenantB)
	from, _ := store.Create(context.Background(), tenantA, NoteInput{ProjectID: projA, Title: "from-A", Body: "x"})
	to, _ := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "to-B", Body: "y"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": to.ID.String()})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenantA, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant to_note)", resp.StatusCode)
	}
}

func TestNotes_Link_CrossTenantFromNoteReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aabb1313-aabb-1313-aabb-aabb13131313")
	tenantB := uuid.MustParse("aabb1414-aabb-1414-aabb-aabb14141414")
	projB := uuid.MustParse("aabb1515-aabb-1515-aabb-aabb15151515")
	store.seedProject(projB, tenantB)
	from, _ := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "from-B", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": uuid.New().String()})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenantA, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant from_note)", resp.StatusCode)
	}
}

func TestNotes_Link_RejectsInvalidBody(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("aabb1616-aabb-1616-aabb-aabb16161616")
	project := uuid.MustParse("aabb1717-aabb-1717-aabb-aabb17171717")
	store.seedProject(project, tenant)
	from, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	cases := []struct {
		name string
		body string
	}{
		{"missing to_note", `{}`},
		{"empty to_note", `{"to_note":""}`},
		{"malformed to_note", `{"to_note":"not-a-uuid"}`},
		{"nil to_note", `{"to_note":"00000000-0000-0000-0000-000000000000"}`},
		{"unknown field", `{"to_note":"` + uuid.New().String() + `","extra":"x"}`},
		{"empty body", ``},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenant, []byte(tc.body))
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("%s: status got %d, want 400", tc.name, resp.StatusCode)
			}
		})
	}
}

// ---------- TENANT MIDDLEWARE SANITY ----------

// Confirm that the middleware enforces X-Finch-Tenant: a missing header
// must short-circuit before the handler runs (the store should never see
// the call).
func TestNotes_MissingTenantHeaderRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/"+uuid.New().String(), uuid.Nil, nil)
	defer resp.Body.Close()
	// RequireTenant returns 400 on missing header (see internal/api/tenant.go).
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (missing tenant)", resp.StatusCode)
	}
	if len(store.getTenants) != 0 {
		t.Error("store reached despite missing tenant header")
	}
}

// ---------- ERROR MAPPING ----------

func TestNotes_StoreError_MapsTo500(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("ddee0101-ddee-0101-ddee-ddee01010101")
	project := uuid.MustParse("ddee0202-ddee-0202-ddee-ddee02020202")
	boom := errors.New("boom")

	cases := []struct {
		name   string
		setup  func(s *fakeNoteStore)
		method string
		path   func(noteID uuid.UUID) string
		body   []byte
	}{
		{
			name:   "list",
			setup:  func(s *fakeNoteStore) { s.listErr = boom },
			method: http.MethodGet,
			path:   func(uuid.UUID) string { return "/v1/projects/" + project.String() + "/notes" },
		},
		{
			name:   "create",
			setup:  func(s *fakeNoteStore) { s.createErr = boom },
			method: http.MethodPost,
			path:   func(uuid.UUID) string { return "/v1/projects/" + project.String() + "/notes" },
			body:   []byte(`{"title":"t","body":"x"}`),
		},
		{
			name:   "get",
			setup:  func(s *fakeNoteStore) { s.getErr = boom },
			method: http.MethodGet,
			path:   func(id uuid.UUID) string { return "/v1/notes/" + id.String() },
		},
		{
			name:   "update",
			setup:  func(s *fakeNoteStore) { s.updateErr = boom },
			method: http.MethodPut,
			path:   func(id uuid.UUID) string { return "/v1/notes/" + id.String() },
			body:   []byte(`{"title":"t","body":"x"}`),
		},
		{
			name:   "delete",
			setup:  func(s *fakeNoteStore) { s.deleteErr = boom },
			method: http.MethodDelete,
			path:   func(id uuid.UUID) string { return "/v1/notes/" + id.String() },
		},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			store.seedProject(project, tenant)
			// Pre-create a note so update/delete/get path resolves before the
			// programmable error fires.
			n, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "seed", Body: "x"})
			tc.setup(store)
			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			resp := doNotes(t, srv, tc.method, tc.path(n.ID), tenant, tc.body)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusInternalServerError {
				t.Fatalf("status: got %d, want 500", resp.StatusCode)
			}
			var b map[string]string
			_ = json.NewDecoder(resp.Body).Decode(&b)
			if b["code"] != "internal" {
				t.Errorf("code: got %q, want internal", b["code"])
			}
			if strings.Contains(b["error"], "boom") {
				t.Errorf("error message leaked underlying error: %q", b["error"])
			}
		})
	}
}

// Sentinel sanity.
func TestErrNoteNotFound_IsSentinel(t *testing.T) {
	t.Parallel()
	if ErrNoteNotFound == nil {
		t.Fatal("ErrNoteNotFound is nil")
	}
	wrapped := fmt.Errorf("wrap: %w", ErrNoteNotFound)
	if !errors.Is(wrapped, ErrNoteNotFound) {
		t.Fatal("errors.Is failed to unwrap to ErrNoteNotFound")
	}
}

// ---------- PUT / full-replace semantics ----------

// PUT with only required fields must clear existing frontmatter and aliases.
func TestNotes_Update_PutClearsFrontmatterAndAliases(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee010101-ee01-0101-ee01-ee0101010101")
	project := uuid.MustParse("ee020202-ee02-0202-ee02-ee0202020202")
	store.seedProject(project, tenant)
	// Seed with frontmatter and aliases.
	n, err := store.Create(context.Background(), tenant, NoteInput{
		ProjectID:   project,
		Title:       "original",
		Body:        "orig body",
		Aliases:     []string{"alpha"},
		Frontmatter: map[string]any{"key": "val"},
	})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// PUT with minimal fields — no aliases or frontmatter.
	body, _ := json.Marshal(map[string]string{"title": "x", "body": "y", "type": "ce:Note"})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	// Aliases must be cleared to empty (not retain "alpha").
	aliases, _ := got["aliases"].([]any)
	if len(aliases) != 0 {
		t.Errorf("PUT aliases: got %v, want empty (full-replace clears them)", aliases)
	}
	// Frontmatter must be cleared to {} (not retain {"key":"val"}).
	fm, _ := got["frontmatter"].(map[string]any)
	if len(fm) != 0 {
		t.Errorf("PUT frontmatter: got %v, want empty map (full-replace clears it)", fm)
	}
}

// ---------- LIST: ?alias= query parameter ----------

func TestNotes_List_FiltersByAlias(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee030303-ee03-0303-ee03-ee0303030303")
	project := uuid.MustParse("ee040404-ee04-0404-ee04-ee0404040404")
	store.seedProject(project, tenant)
	if _, err := store.Create(context.Background(), tenant, NoteInput{
		ProjectID: project, Title: "has-alias", Body: "b",
		Aliases: []string{"my-alias"},
	}); err != nil {
		t.Fatalf("seed1: %v", err)
	}
	if _, err := store.Create(context.Background(), tenant, NoteInput{
		ProjectID: project, Title: "no-alias", Body: "b",
	}); err != nil {
		t.Fatalf("seed2: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+project.String()+"/notes?alias=my-alias", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Notes []map[string]any `json:"notes"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(body.Notes) != 1 {
		t.Fatalf("notes: got %d, want 1", len(body.Notes))
	}
	if body.Notes[0]["title"] != "has-alias" {
		t.Errorf("title: got %v, want has-alias", body.Notes[0]["title"])
	}
}

// ---------- 413 for oversized bodies ----------

func TestNotes_Update_OversizedBodyReturns413(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee050505-ee05-0505-ee05-ee0505050505")
	project := uuid.MustParse("ee060606-ee06-0606-ee06-ee0606060606")
	store.seedProject(project, tenant)
	n, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "seed", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	oversized := fmt.Sprintf(`{"title":"t","body":%q,"type":"ce:Note"}`, strings.Repeat("x", maxNoteRequestBytes+1))
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+n.ID.String(), tenant, []byte(oversized))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("status: got %d, want 413", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "payload_too_large" {
		t.Errorf("code: got %q, want payload_too_large", b["code"])
	}
}

func TestNotes_Link_OversizedBodyReturns413(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee070707-ee07-0707-ee07-ee0707070707")
	project := uuid.MustParse("ee080808-ee08-0808-ee08-ee0808080808")
	store.seedProject(project, tenant)
	n, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "seed", Body: "x"})

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Build a body that exceeds the limit using padding.
	padding := strings.Repeat("x", maxNoteRequestBytes+1)
	oversized := fmt.Sprintf(`{"to_note":%q,"pad":%q}`, n.ID.String(), padding)
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+n.ID.String()+"/links", tenant, []byte(oversized))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("status: got %d, want 413", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "payload_too_large" {
		t.Errorf("code: got %q, want payload_too_large", b["code"])
	}
}

// ---------- Cross-tenant message uniformity ----------

func TestNotes_Create_RawImport_CrossTenantReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("ee090909-ee09-0909-ee09-ee0909090909")
	tenantB := uuid.MustParse("ee101010-ee10-1010-ee10-ee1010101010")
	projB := uuid.MustParse("ee111111-ee11-1111-ee11-ee1111111111")
	store.seedProject(projB, tenantB)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	raw := "---\ntitle: Intruder\ntype: ce:Note\n---\nbody\n"
	body, _ := json.Marshal(map[string]string{"raw": raw})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+projB.String()+"/notes", tenantA, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant raw import)", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", b["code"])
	}
}

// Cross-tenant create (typed path) must return the same "not_found" code as
// the raw path.
func TestNotes_Create_CrossTenantUniformMessage(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("ee121212-ee12-1212-ee12-ee1212121212")
	tenantB := uuid.MustParse("ee131313-ee13-1313-ee13-ee1313131313")
	projB := uuid.MustParse("ee141414-ee14-1414-ee14-ee1414141414")
	store.seedProject(projB, tenantB)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"title": "intruder", "body": "x"})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+projB.String()+"/notes", tenantA, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", b["code"])
	}
}

// ---------- Whitespace-only title rejected ----------

func TestNotes_Create_WhitespaceTitleRejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("ee151515-ee15-1515-ee15-ee1515151515")
	project := uuid.MustParse("ee161616-ee16-1616-ee16-ee1616161616")

	cases := []struct {
		name  string
		title string
	}{
		{"spaces only", "   "},
		{"tab only", "\t"},
		{"newlines only", "\n\n"},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			store.seedProject(project, tenant)
			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			body, _ := json.Marshal(map[string]string{"title": tc.title, "body": "x"})
			resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("%s: status got %d, want 400", tc.name, resp.StatusCode)
			}
			if len(store.createInputs) != 0 {
				t.Errorf("store.Create called with whitespace title")
			}
		})
	}
}

// ---------- Empty and duplicate aliases rejected ----------

func TestNotes_Create_EmptyAndDuplicateAliasesRejected(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("ee171717-ee17-1717-ee17-ee1717171717")
	project := uuid.MustParse("ee181818-ee18-1818-ee18-ee1818181818")

	cases := []struct {
		name    string
		aliases string
	}{
		{"empty string alias", `[""]`},
		{"mixed empty", `["x",""]`},
		{"duplicate", `["a","a"]`},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			store.seedProject(project, tenant)
			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			body := []byte(`{"title":"t","body":"x","aliases":` + tc.aliases + `}`)
			resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("%s: status got %d, want 400", tc.name, resp.StatusCode)
			}
		})
	}
}

// ---------- {"raw": null} should 400 cleanly ----------

func TestNotes_Create_RawNull_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee191919-ee19-1919-ee19-ee1919191919")
	project := uuid.MustParse("ee202020-ee20-2020-ee20-ee2020202020")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, []byte(`{"raw":null}`))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for {raw:null}", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
}

// ---------- ?type and ?alias query param validation ----------

func TestNotes_List_InvalidQueryParams(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("ee212121-ee21-2121-ee21-ee2121212121")
	project := uuid.MustParse("ee222222-ee22-2222-ee22-ee2222222222")

	cases := []struct {
		name  string
		query string
	}{
		{"type too long", "type=" + strings.Repeat("a", maxNoteTypeLen+1)},
		{"alias too long", "alias=" + strings.Repeat("a", maxNoteAliasLen+1)},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeNoteStore()
			store.seedProject(project, tenant)
			srv := httptest.NewServer(notesTestRouter(store))
			t.Cleanup(srv.Close)

			resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+project.String()+"/notes?"+tc.query, tenant, nil)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("%s: status got %d, want 400", tc.name, resp.StatusCode)
			}
		})
	}
}

// ---------- List response envelope ----------

// The list response must not include total or next_cursor keys when they are nil
// (omitempty), preserving the existing {"notes":[...]} contract.
func TestNotes_List_ResponseEnvelopeNoExtraKeys(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee232323-ee23-2323-ee23-ee2323232323")
	project := uuid.MustParse("ee242424-ee24-2424-ee24-ee2424242424")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/"+project.String()+"/notes", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var raw map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if _, has := raw["total"]; has {
		t.Error("response must not include 'total' key when nil")
	}
	if _, has := raw["next_cursor"]; has {
		t.Error("response must not include 'next_cursor' key when nil")
	}
	if _, has := raw["notes"]; !has {
		t.Error("response must include 'notes' key")
	}
}

// ---------- Absolute Location header ----------

func TestNotes_Create_LocationHeader(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee252525-ee25-2525-ee25-ee2525252525")
	project := uuid.MustParse("ee262626-ee26-2626-ee26-ee2626262626")
	store.seedProject(project, tenant)
	mintedID := uuid.MustParse("ee272727-ee27-2727-ee27-ee2727272727")
	store.createIDToMint = mintedID

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"title": "loc-test", "body": "x"})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	loc := resp.Header.Get("Location")
	if loc == "" {
		t.Fatal("Location header missing")
	}
	// In httptest, scheme+host are empty so we expect relative path fallback.
	if !strings.Contains(loc, "/v1/notes/"+mintedID.String()) {
		t.Errorf("Location header: got %q, want it to contain /v1/notes/%s", loc, mintedID)
	}
}

// With X-Forwarded-Proto + X-Forwarded-Host, Location should be absolute.
func TestNotes_Create_LocationHeader_Absolute(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee282828-ee28-2828-ee28-ee2828282828")
	project := uuid.MustParse("ee292929-ee29-2929-ee29-ee2929292929")
	store.seedProject(project, tenant)
	mintedID := uuid.MustParse("ee303030-ee30-3030-ee30-ee3030303030")
	store.createIDToMint = mintedID

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"title": "abs-loc", "body": "x"})
	bodyBytes, _ := json.Marshal(map[string]string{"title": "abs-loc", "body": "x"})

	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/projects/"+project.String()+"/notes", bytes.NewReader(bodyBytes))
	req.Header.Set("Authorization", "Bearer "+notesTestSecret)
	req.Header.Set("X-Finch-Tenant", tenant.String())
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Forwarded-Proto", "https")
	req.Header.Set("X-Forwarded-Host", "api.example.com")
	_ = body

	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	loc := resp.Header.Get("Location")
	wantPrefix := "https://api.example.com/v1/notes/"
	if !strings.HasPrefix(loc, wantPrefix) {
		t.Errorf("Location: got %q, want prefix %q (absolute with X-Forwarded headers)", loc, wantPrefix)
	}
}

// ---------- StoreError covers link ----------

func TestNotes_StoreError_Link_MapsTo500(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("ee313131-ee31-3131-ee31-ee3131313131")
	project := uuid.MustParse("ee323232-ee32-3232-ee32-ee3232323232")
	boom := errors.New("boom")

	store := newFakeNoteStore()
	store.seedProject(project, tenant)
	from, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})
	to, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "to", Body: "y"})
	store.linkErr = boom

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"to_note": to.ID.String()})
	resp := doNotes(t, srv, http.MethodPost, "/v1/notes/"+from.ID.String()+"/links", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "internal" {
		t.Errorf("code: got %q, want internal", b["code"])
	}
}

// ---------- {"raw":"...","title":"x"} rejected (raw+typed mix) ----------

func TestNotes_Create_RejectsRawWithTypedFields(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ee333333-ee33-3333-ee33-ee3333333333")
	project := uuid.MustParse("ee343434-ee34-3434-ee34-ee3434343434")
	store.seedProject(project, tenant)
	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// raw + title together must be rejected (DisallowUnknownFields on rawNoteRequest)
	body := []byte(`{"raw":"---\ntitle: ok\n---\nbody\n","title":"extra"}`)
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (raw + typed fields)", resp.StatusCode)
	}
}

// ---------- BODY LENGTH CAP ----------

func TestNotes_Create_BodyTooLong_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ff001111-ff00-1111-ff00-ff0011111111")
	project := uuid.MustParse("ff002222-ff00-2222-ff00-ff0022222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// body of 900*1024+1 bytes — one byte over maxNoteBodyBytes.
	oversizedBody := strings.Repeat("x", 900*1024+1)
	payload, _ := json.Marshal(map[string]string{"title": "valid title", "body": oversizedBody})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, payload)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (body over maxNoteBodyBytes)", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
	if !strings.Contains(b["error"], "body") {
		t.Errorf("error message: got %q, want mention of body", b["error"])
	}
}

func TestNotes_Update_BodyTooLong_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("ff003333-ff00-3333-ff00-ff0033333333")
	project := uuid.MustParse("ff004444-ff00-4444-ff00-ff0044444444")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// Create a valid note first.
	createPayload, _ := json.Marshal(map[string]string{"title": "ok", "body": "short"})
	cr := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/notes", tenant, createPayload)
	defer cr.Body.Close()
	if cr.StatusCode != http.StatusCreated {
		t.Fatalf("create status: got %d, want 201", cr.StatusCode)
	}
	var created struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(cr.Body).Decode(&created); err != nil {
		t.Fatalf("decode create response: %v", err)
	}

	// Now try to update with an oversized body.
	oversizedBody := strings.Repeat("x", 900*1024+1)
	updatePayload, _ := json.Marshal(map[string]string{"title": "valid title", "body": oversizedBody})
	resp := doNotes(t, srv, http.MethodPut, "/v1/notes/"+created.ID, tenant, updatePayload)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (body over maxNoteBodyBytes on update)", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
	if !strings.Contains(b["error"], "body") {
		t.Errorf("error message: got %q, want mention of body", b["error"])
	}
}
