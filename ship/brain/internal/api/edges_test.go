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

func referencesPath(noteID uuid.UUID) string {
	return "/v1/notes/" + noteID.String() + "/references"
}

// ---------- INPUT VALIDATION ----------

func TestReferences_BadUUID_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/not-a-uuid/references", tenant, nil)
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

func TestReferences_NilUUID_Returns400(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, "/v1/notes/00000000-0000-0000-0000-000000000000/references", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (uuid.Nil must be rejected)", resp.StatusCode)
	}
}

// ---------- TENANT ISOLATION ----------

func TestReferences_CrossTenantNote_Returns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	projB := uuid.MustParse("bbbb1111-bbbb-1111-bbbb-bbbb11111111")
	store.seedProject(projB, tenantB)
	bNote, err := store.Create(context.Background(), tenantB, NoteInput{ProjectID: projB, Title: "B", Body: "x"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, referencesPath(bNote.ID), tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (cross-tenant note must be uniform not_found)", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "not_found" {
		t.Errorf("code: got %q, want not_found", b["code"])
	}
}

func TestReferences_NonExistentNote_Returns404(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, referencesPath(uuid.New()), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
}

// ---------- HAPPY PATHS ----------

func TestReferences_HappyPath_ReturnsOneHopEdges(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	from, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})
	if err != nil {
		t.Fatalf("seed from: %v", err)
	}
	to1, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "to1", Body: "x"})
	to2, _ := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "to2", Body: "x"})

	if _, err := store.Link(context.Background(), tenant, from.ID, to1.ID, "ce:references"); err != nil {
		t.Fatalf("link 1: %v", err)
	}
	if _, err := store.Link(context.Background(), tenant, from.ID, to2.ID, "ce:references"); err != nil {
		t.Fatalf("link 2: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, referencesPath(from.ID), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body listReferencesResponse
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body.Total != 2 {
		t.Errorf("total: got %d, want 2", body.Total)
	}
	if len(body.Edges) != 2 {
		t.Fatalf("edges: got %d, want 2", len(body.Edges))
	}
	for _, e := range body.Edges {
		if e.FromNote != from.ID {
			t.Errorf("from_note: got %s, want %s", e.FromNote, from.ID)
		}
		if e.RelType != "ce:references" {
			t.Errorf("rel_type: got %q, want ce:references", e.RelType)
		}
	}
}

func TestReferences_NoOutboundEdges_ReturnsEmpty(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)

	from, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "lonely", Body: "x"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, referencesPath(from.ID), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var raw map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode: %v", err)
	}
	// edges should be `[]`, not `null` (json shape contract).
	if string(raw["edges"]) != "[]" {
		t.Errorf("edges: got %s, want []", string(raw["edges"]))
	}
	if string(raw["total"]) != "0" {
		t.Errorf("total: got %s, want 0", string(raw["total"]))
	}
}

// ---------- STORE ERROR ----------

func TestReferences_StoreError_Returns500(t *testing.T) {
	t.Parallel()
	store := newFakeNoteStore()
	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	project := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	store.seedProject(project, tenant)
	from, err := store.Create(context.Background(), tenant, NoteInput{ProjectID: project, Title: "from", Body: "x"})
	if err != nil {
		t.Fatalf("seed: %v", err)
	}
	store.referencesErr = errors.New("boom-references")

	srv := httptest.NewServer(notesTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doNotes(t, srv, http.MethodGet, referencesPath(from.ID), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status: got %d, want 500", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "internal" {
		t.Errorf("code: got %q, want internal", b["code"])
	}
	if strings.Contains(b["error"], "boom-references") {
		t.Errorf("error message leaked underlying error: %q", b["error"])
	}
}
