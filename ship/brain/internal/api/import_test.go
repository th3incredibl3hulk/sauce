package api

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestImport_HappyPath(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body := mustJSON(t, importRequest{Notes: []importNoteRequest{
		{Type: "ce:ConceptNote", Title: "Specific Yield", Body: "Energy / capacity"},
		{Type: "ce:ConceptNote", Title: "Performance Ratio", Body: "Actual / theoretical"},
		{Type: "ce:ConceptNote", Title: "Soiling Loss Index", Body: "Dust → less light"},
	}})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var got importResponse
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got.Created != 3 || got.Failed != 0 {
		t.Fatalf("counts: created=%d failed=%d, want 3/0", got.Created, got.Failed)
	}
	if len(got.NoteIDs) != 3 {
		t.Fatalf("note_ids: got %d, want 3", len(got.NoteIDs))
	}
}

func TestImport_PartialFailureCollectsErrors(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	notes := []importNoteRequest{
		{Type: "ce:ConceptNote", Title: "OK", Body: "fine"},
		{Type: "ce:ConceptNote", Title: "", Body: "missing title"}, // invalid
		{Type: "ce:ConceptNote", Title: "Also OK", Body: "fine"},
		{Type: "ce:ConceptNote", Title: strings.Repeat("x", 1000), Body: "title too long"}, // invalid
	}
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", tenant, mustJSON(t, importRequest{Notes: notes}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200 (partial success)", resp.StatusCode)
	}
	var got importResponse
	_ = json.NewDecoder(resp.Body).Decode(&got)
	if got.Created != 2 || got.Failed != 2 {
		t.Fatalf("counts: created=%d failed=%d, want 2/2", got.Created, got.Failed)
	}
	if len(got.Errors) != 2 {
		t.Fatalf("errors: got %d, want 2", len(got.Errors))
	}
	if got.Errors[0].Index != 1 || got.Errors[1].Index != 3 {
		t.Fatalf("error indices: got %d,%d want 1,3", got.Errors[0].Index, got.Errors[1].Index)
	}
}

func TestImport_AllFailedReturns422(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	notes := []importNoteRequest{{Title: "", Body: "x"}, {Title: "", Body: "y"}}
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", tenant, mustJSON(t, importRequest{Notes: notes}))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusUnprocessableEntity {
		t.Fatalf("status: got %d, want 422", resp.StatusCode)
	}
}

func TestImport_EmptyNotesArrayRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", tenant, []byte(`{"notes":[]}`))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
}

func TestImport_CrossTenantReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	owner := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	intruder := uuid.MustParse("99999999-9999-9999-9999-999999999999")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, owner)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	body := mustJSON(t, importRequest{Notes: []importNoteRequest{{Title: "X", Body: "y"}}})
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", intruder, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant)", resp.StatusCode)
	}
}

func TestImport_UnknownFieldsRejected(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", tenant,
		[]byte(`{"notes":[{"title":"x","body":"y","unknown_field":"oops"}]}`))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (DisallowUnknownFields)", resp.StatusCode)
	}
}

func TestImport_TooManyNotes(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	notes := make([]importNoteRequest, maxImportNotes+1)
	for i := range notes {
		notes[i] = importNoteRequest{Title: "x", Body: "y"}
	}
	resp := doNotes(t, srv, http.MethodPost, "/v1/projects/"+project.String()+"/import", tenant, mustJSON(t, importRequest{Notes: notes}))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (over cap)", resp.StatusCode)
	}
}

// ── helpers ─────────────────────────────────────────────────────────────────

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := json.NewEncoder(&buf).Encode(v); err != nil {
		t.Fatalf("marshal: %v", err)
	}
	return buf.Bytes()
}
