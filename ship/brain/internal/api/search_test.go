package api

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// searchPath returns /v1/projects/{pid}/search?<q...>
func searchPath(projectID uuid.UUID, q string) string {
	if q == "" {
		return "/v1/projects/" + projectID.String() + "/search"
	}
	return "/v1/projects/" + projectID.String() + "/search?" + q
}

// ---------- INPUT VALIDATION ----------

func TestSearch_EmptyQ_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	cases := []struct {
		name string
		raw  string
	}{
		{"missing q", ""},
		{"empty q", "q="},
		{"whitespace q", "q=%20%20%20"},
		{"tab/newline q", "q=%09%0A"},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			resp := doNotes(t, srv, http.MethodGet, searchPath(project, tc.raw), tenant, nil)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("status: got %d, want 400 for %q", resp.StatusCode, tc.raw)
			}
			var b map[string]string
			_ = json.NewDecoder(resp.Body).Decode(&b)
			if b["code"] != "invalid_request" {
				t.Errorf("code: got %q, want invalid_request", b["code"])
			}
		})
	}
}

func TestSearch_InvalidUTF8Q_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// %FF on its own is not valid UTF-8.
	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=%FF"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
}

func TestSearch_NullByteQ_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hi%00there"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
}

func TestSearch_InvalidUTF8Type_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello&type=%FF"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
}

func TestSearch_NullByteType_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello&type=ce%3ANote%00"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
}

// ---------- TENANT ISOLATION ----------

func TestSearch_CrossTenantProject_Returns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	store.seedProject(projB, tenantB)
	if _, err := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "secret", Body: "intel"}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(projB, "q=secret"), tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant must be uniform not_found)", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", b["code"])
	}
}

// ---------- HAPPY PATH ----------

func TestSearch_HappyPath_ReturnsResults(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	// Programmable results so we can assert ordering and exact shape
	// independent of the fake's naive substring scan.
	id1 := uuid.MustParse("aaaa0001-aaaa-0001-aaaa-aaaa00000001")
	id2 := uuid.MustParse("aaaa0002-aaaa-0002-aaaa-aaaa00000002")
	store.searchResults = []SearchResult{
		{NoteID: id1.String(), Title: "first", Score: 0.9, Snippet: "<mark>match</mark> one"},
		{NoteID: id2.String(), Title: "second", Score: 0.4, Snippet: "<mark>match</mark> two"},
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=match"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body searchResponse
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(body.Results) != 2 {
		t.Fatalf("results: got %d, want 2", len(body.Results))
	}
	if body.Results[0].NoteID != id1.String() {
		t.Errorf("first NoteID: got %q, want %q", body.Results[0].NoteID, id1.String())
	}
	if body.Results[0].Title != "first" {
		t.Errorf("first Title: got %q, want first", body.Results[0].Title)
	}
	if body.Results[0].Score <= body.Results[1].Score {
		t.Errorf("score order: got %v then %v, want desc", body.Results[0].Score, body.Results[1].Score)
	}
	if !strings.Contains(body.Results[0].Snippet, "<mark>") {
		t.Errorf("snippet: got %q, want highlighted", body.Results[0].Snippet)
	}
	// total/next_cursor reserved as null in v1.
	if body.Total != nil {
		t.Errorf("total: got %v, want null in v1", *body.Total)
	}
	if body.NextCursor != nil {
		t.Errorf("next_cursor: got %q, want null in v1", *body.NextCursor)
	}
}

// ---------- LIMIT ----------

func TestSearch_LimitDefault50(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=anything"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Limit != 50 {
		t.Errorf("default limit: got %d, want 50", store.searchOpts[0].Limit)
	}
}

func TestSearch_LimitClampedToMax(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=anything&limit=10000"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (limit must clamp, not reject)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Limit != 200 {
		t.Errorf("limit clamp: got %d, want 200", store.searchOpts[0].Limit)
	}
}

// ---------- TYPE FILTER ----------

func TestSearch_TypeFilterPropagatesToStore(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello&type=ce%3ANote"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Type != "ce:Note" {
		t.Errorf("type: got %q, want ce:Note", store.searchOpts[0].Type)
	}
	if store.searchOpts[0].Query != "hello" {
		t.Errorf("query: got %q, want hello", store.searchOpts[0].Query)
	}
}

// ---------- STORE ERROR ----------

func TestSearch_StoreError_Returns500(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)
	store.searchErr = errors.New("boom-search")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "internal" {
		t.Errorf("code: got %q, want internal", b["code"])
	}
	if strings.Contains(b["error"], "boom-search") {
		t.Errorf("error message leaked underlying error: %q", b["error"])
	}
}

func TestSearch_LimitZero_ClampedToOne(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=anything&limit=0"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (limit=0 must clamp, not reject)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Limit != 1 {
		t.Errorf("limit min-clamp: got %d, want 1", store.searchOpts[0].Limit)
	}
}

func TestSearch_NegativeCursor_ClampedToZero(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=anything&cursor=-50"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (negative cursor must clamp to 0)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Offset != 0 {
		t.Errorf("offset clamp: got %d, want 0", store.searchOpts[0].Offset)
	}
}

func TestSearch_CursorPropagatesAsOffset(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=anything&cursor=42"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Offset != 42 {
		t.Errorf("offset propagation: got %d, want 42", store.searchOpts[0].Offset)
	}
}

func TestSearch_NoMatches_ReturnsEmptySlice(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)
	// searchResults explicitly nil — fake's substring path returns []SearchResult{}.

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=nomatchforthis"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var raw map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode: %v", err)
	}
	// results must be `[]`, not `null` (json shape contract).
	if string(raw["results"]) != "[]" {
		t.Errorf("results: got %s, want []", string(raw["results"]))
	}
}

// ---------- BAD PROJECT ID ----------

func TestSearch_BadProjectID_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/projects/not-a-uuid/search?q=hello", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
}

// ---------- PERMISSIVE PARSING ----------

func TestSearch_NonNumericLimit_FallsBackToDefault(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello&limit=abc"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (non-numeric limit must fall back to default, not 400)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Limit != 50 {
		t.Errorf("limit fallback: got %d, want 50 (defaultSearchLimit)", store.searchOpts[0].Limit)
	}
}

func TestSearch_NonNumericCursor_FallsBackToZero(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello&cursor=xyz"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (non-numeric cursor must fall back to 0, not 400)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Offset != 0 {
		t.Errorf("offset fallback: got %d, want 0", store.searchOpts[0].Offset)
	}
}

func TestSearch_OffsetClampedToMax(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=anything&cursor=999999999"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (oversized cursor must clamp, not reject)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Offset != 10000 {
		t.Errorf("offset clamp: got %d, want %d (maxSearchOffset)", store.searchOpts[0].Offset, 10000)
	}
}

func TestSearch_ProjectExistsStoreError_Returns500(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)
	store.projectExistsErr = errors.New("boom-projectexists")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "internal" {
		t.Errorf("code: got %q, want internal", b["code"])
	}
	if strings.Contains(b["error"], "boom-projectexists") {
		t.Errorf("error message leaked underlying error: %q", b["error"])
	}
}

func TestSearch_TypeWhitespaceOnly_TreatedAsAbsent(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// ?type=%20%20 is whitespace-only; must be treated as absent (empty string).
	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q=hello&type=%20%20"), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (whitespace-only type must be treated as absent)", resp.StatusCode)
	}
	if len(store.searchOpts) != 1 {
		t.Fatalf("search calls: got %d, want 1", len(store.searchOpts))
	}
	if store.searchOpts[0].Type != "" {
		t.Errorf("type: got %q, want empty string (whitespace treated as absent)", store.searchOpts[0].Type)
	}
}

func TestSearch_QTooLong_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	// 1025 runes — one over maxSearchQueryLen (1024).
	q := strings.Repeat("a", 1025)
	resp := doNotes(t, srv, http.MethodGet, searchPath(project, "q="+q), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (q > maxSearchQueryLen must be rejected)", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
}
