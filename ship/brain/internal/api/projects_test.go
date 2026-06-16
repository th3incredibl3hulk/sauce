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
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
)

// fakeProjectStore is a minimal in-memory ProjectStore for handler tests.
// It tracks the tenant arg of each List call so tests can assert that the
// handler scopes by tenant rather than blanket-listing.
type fakeProjectStore struct {
	mu       sync.Mutex
	projects map[uuid.UUID]Project // keyed by project id

	// Programmable behavior:
	createErr error
	getErr    error
	listErr   error
	deleteErr error
	updateErr error

	// Observed call args:
	listTenants    []uuid.UUID
	createTenants  []uuid.UUID
	createNames    []string
	getTenants     []uuid.UUID
	deleteTenants  []uuid.UUID
	deleteIDs      []uuid.UUID
	createIDToMint uuid.UUID // if zero, store mints a fresh one

	// Update call tracking:
	updateArgs   []updateCallArgs
	updateReturn Project // returned on successful Update (zero value if not set)
}

// updateCallArgs records one invocation of fakeProjectStore.Update.
type updateCallArgs struct {
	tenantID uuid.UUID
	id       uuid.UUID
	in       ProjectUpdate
}

func newFakeStore() *fakeProjectStore {
	return &fakeProjectStore{projects: map[uuid.UUID]Project{}}
}

func (s *fakeProjectStore) Create(_ context.Context, tenantID uuid.UUID, name, desc, useCase string) (Project, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.createTenants = append(s.createTenants, tenantID)
	s.createNames = append(s.createNames, name)
	if s.createErr != nil {
		return Project{}, s.createErr
	}
	id := s.createIDToMint
	if id == (uuid.UUID{}) {
		id = uuid.New()
	}
	now := time.Date(2026, 4, 25, 12, 0, 0, 0, time.UTC)
	p := Project{
		ID:          id,
		TenantID:    tenantID,
		Name:        name,
		Description: desc,
		UseCase:     useCase,
		CreatedAt:   now,
		UpdatedAt:   now,
	}
	s.projects[id] = p
	return p, nil
}

func (s *fakeProjectStore) Get(_ context.Context, tenantID, id uuid.UUID) (Project, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.getTenants = append(s.getTenants, tenantID)
	if s.getErr != nil {
		return Project{}, s.getErr
	}
	p, ok := s.projects[id]
	if !ok || p.TenantID != tenantID {
		return Project{}, ErrProjectNotFound
	}
	return p, nil
}

func (s *fakeProjectStore) List(_ context.Context, tenantID uuid.UUID) ([]Project, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.listTenants = append(s.listTenants, tenantID)
	if s.listErr != nil {
		return nil, s.listErr
	}
	out := []Project{}
	for _, p := range s.projects {
		if p.TenantID == tenantID {
			out = append(out, p)
		}
	}
	return out, nil
}

func (s *fakeProjectStore) Delete(_ context.Context, tenantID, id uuid.UUID) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.deleteTenants = append(s.deleteTenants, tenantID)
	s.deleteIDs = append(s.deleteIDs, id)
	if s.deleteErr != nil {
		return s.deleteErr
	}
	p, ok := s.projects[id]
	if !ok || p.TenantID != tenantID {
		return ErrProjectNotFound
	}
	delete(s.projects, id)
	return nil
}

func (s *fakeProjectStore) Update(_ context.Context, tenantID, id uuid.UUID, in ProjectUpdate) (Project, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.updateArgs = append(s.updateArgs, updateCallArgs{tenantID: tenantID, id: id, in: in})
	if s.updateErr != nil {
		return Project{}, s.updateErr
	}
	p, ok := s.projects[id]
	if !ok || p.TenantID != tenantID {
		return Project{}, ErrProjectNotFound
	}
	if in.Name != nil {
		p.Name = *in.Name
	}
	if in.Description != nil {
		p.Description = *in.Description
	}
	p.UpdatedAt = time.Date(2026, 4, 25, 13, 0, 0, 0, time.UTC)
	s.projects[id] = p
	// If the caller set a specific updateReturn, honour it (e.g. when the
	// test wants full control over the shape of the returned project).
	if s.updateReturn != (Project{}) {
		return s.updateReturn, nil
	}
	return p, nil
}

// projectTestSecret is the bearer token used for handler integration tests
// that go through NewRouter (auth + tenant + projects, all wired together).
const projectTestSecret = "proj-test-secret-with-enough-entropy-bbbbbbbb"

// projectTestRouter wraps newProjectsTestHarness with the package-local test
// secret so individual tests don't have to thread it through.
func projectTestRouter(store ProjectStore) http.Handler {
	return newProjectsTestHarness(projectTestSecret, store)
}

// doProjects sends an authenticated, tenanted request and returns the response.
func doProjects(t *testing.T, srv *httptest.Server, method, path string, tenant uuid.UUID, body []byte) *http.Response {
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
	req.Header.Set("Authorization", "Bearer "+projectTestSecret)
	req.Header.Set("X-Finch-Tenant", tenant.String())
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

func TestProjects_List_Empty(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	resp := doProjects(t, srv, http.MethodGet, "/v1/projects", tenant, nil)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Projects []map[string]any `json:"projects"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body.Projects == nil {
		t.Fatal("projects key missing or null; want empty array")
	}
	if len(body.Projects) != 0 {
		t.Fatalf("projects: got %d, want 0", len(body.Projects))
	}
	if len(store.listTenants) != 1 || store.listTenants[0] != tenant {
		t.Fatalf("List tenant arg: got %v, want [%s]", store.listTenants, tenant)
	}
}

func TestProjects_List_FiltersByTenant(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	tenantA := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")

	// Pre-populate two projects in different tenants.
	if _, err := store.Create(context.Background(), tenantA, "alpha", "for A", ""); err != nil {
		t.Fatalf("seed A: %v", err)
	}
	if _, err := store.Create(context.Background(), tenantB, "beta", "for B", ""); err != nil {
		t.Fatalf("seed B: %v", err)
	}

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doProjects(t, srv, http.MethodGet, "/v1/projects", tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body struct {
		Projects []map[string]any `json:"projects"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(body.Projects) != 1 {
		t.Fatalf("projects: got %d, want 1 (tenant scoping)", len(body.Projects))
	}
	if body.Projects[0]["name"] != "alpha" {
		t.Errorf("name: got %v, want alpha", body.Projects[0]["name"])
	}
	// Response MUST include tenant_id so Bird can pass it to authorize!
	// (sauce-lsly: reversed from the prior "opaque handle" stance — Bird's
	// action_policy authorize! call requires tenant_id from the wire payload.)
	gotTenant, ok := body.Projects[0]["tenant_id"]
	if !ok {
		t.Fatal("response missing required tenant_id field")
	}
	if gotTenant != tenantA.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenantA)
	}
	// The store must have been called scoped to the request's tenant.
	if got := store.listTenants[len(store.listTenants)-1]; got != tenantA {
		t.Fatalf("List tenant arg: got %s, want %s", got, tenantA)
	}
}

// ---------- CREATE ----------

func TestProjects_Create_Success(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	mintedID := uuid.MustParse("12345678-1234-1234-1234-123456789012")
	store.createIDToMint = mintedID

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("cccccccc-cccc-cccc-cccc-cccccccccccc")
	body, _ := json.Marshal(map[string]string{"name": "new-proj", "description": "hi"})
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	wantLoc := "/v1/projects/" + mintedID.String()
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
	if got["name"] != "new-proj" {
		t.Errorf("name: got %v, want new-proj", got["name"])
	}
	if got["description"] != "hi" {
		t.Errorf("description: got %v, want hi", got["description"])
	}
	// Response MUST include tenant_id matching the request tenant
	// (sauce-lsly: Bird's authorize! requires it from the create response).
	gotTenant, ok := got["tenant_id"]
	if !ok {
		t.Fatal("response missing required tenant_id field")
	}
	if gotTenant != tenant.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenant)
	}
	// Store saw the right tenant.
	if len(store.createTenants) != 1 || store.createTenants[0] != tenant {
		t.Errorf("Create tenant arg: got %v, want [%s]", store.createTenants, tenant)
	}
}

func TestProjects_Create_RejectsInvalidBody(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("dddddddd-dddd-dddd-dddd-dddddddddddd")

	cases := []struct {
		name string
		body string
	}{
		{"missing name", `{"description":"x"}`},
		{"empty name", `{"name":"","description":"x"}`},
		{"name too long", fmt.Sprintf(`{"name":%q}`, strings.Repeat("a", 256))},
		{"invalid json", `{not json`},
		{"empty body", ``},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeStore()
			srv := httptest.NewServer(projectTestRouter(store))
			t.Cleanup(srv.Close)

			resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, []byte(tc.body))
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("status: got %d, want 400", resp.StatusCode)
			}
			var body map[string]string
			_ = json.NewDecoder(resp.Body).Decode(&body)
			if body["code"] != "invalid_request" {
				t.Errorf("code: got %q, want invalid_request", body["code"])
			}
			// Store must not have seen a Create call for invalid input.
			if len(store.createNames) != 0 {
				t.Errorf("Create called with invalid input: %v", store.createNames)
			}
		})
	}
}

func TestProjects_Create_AcceptsNameAt255(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee")
	name := strings.Repeat("a", 255)
	body, _ := json.Marshal(map[string]string{"name": name})
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 (255-char name is the boundary, must be accepted)", resp.StatusCode)
	}
}

// ---------- GET BY ID ----------

func TestProjects_Get_Success(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	tenant := uuid.MustParse("ffffffff-ffff-ffff-ffff-ffffffffffff")
	p, err := store.Create(context.Background(), tenant, "got-me", "desc", "")
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doProjects(t, srv, http.MethodGet, "/v1/projects/"+p.ID.String(), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["id"] != p.ID.String() {
		t.Errorf("id: got %v, want %s", got["id"], p.ID)
	}
	if got["name"] != "got-me" {
		t.Errorf("name: got %v, want got-me", got["name"])
	}
	// Response MUST include tenant_id so Bird's authorize! can use it.
	gotTenant, ok := got["tenant_id"]
	if !ok {
		t.Fatal("response missing required tenant_id field")
	}
	if gotTenant != tenant.String() {
		t.Errorf("tenant_id: got %v, want %s", gotTenant, tenant)
	}
}

func TestProjects_Get_InvalidUUID(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("11111111-2222-3333-4444-555555555555")

	resp := doProjects(t, srv, http.MethodGet, "/v1/projects/not-a-uuid", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	var body map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&body)
	if body["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", body["code"])
	}
	if len(store.getTenants) != 0 {
		t.Error("store.Get must not be called for invalid UUID")
	}
}

func TestProjects_Get_NotFound(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("22222222-2222-2222-2222-222222222222")
	missing := uuid.New()

	resp := doProjects(t, srv, http.MethodGet, "/v1/projects/"+missing.String(), tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
}

// Tenant isolation: GET-by-id for a project owned by a DIFFERENT tenant must
// return 404, not 403 — we must not leak existence across tenants.
func TestProjects_Get_DifferentTenantReturns404(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	tenantA := uuid.MustParse("aaaa1111-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbb1111-bbbb-bbbb-bbbb-bbbbbbbbbbbb")

	// Project belongs to tenant B.
	p, err := store.Create(context.Background(), tenantB, "B-owns-this", "", "")
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	// But tenant A asks for it -> must be 404, NOT 403.
	resp := doProjects(t, srv, http.MethodGet, "/v1/projects/"+p.ID.String(), tenantA, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (must not leak existence as 403)", resp.StatusCode)
	}
}

// ---------- DELETE ----------

func TestProjects_Delete_Success(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	tenant := uuid.MustParse("33333333-3333-3333-3333-333333333333")
	p, err := store.Create(context.Background(), tenant, "doomed", "", "")
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doProjects(t, srv, http.MethodDelete, "/v1/projects/"+p.ID.String(), tenant, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("status: got %d, want 204", resp.StatusCode)
	}
	if len(store.deleteTenants) != 1 || store.deleteTenants[0] != tenant {
		t.Errorf("Delete tenant arg: got %v, want [%s]", store.deleteTenants, tenant)
	}
}

func TestProjects_Delete_InvalidUUID(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)
	tenant := uuid.MustParse("44444444-4444-4444-4444-444444444444")

	resp := doProjects(t, srv, http.MethodDelete, "/v1/projects/garbage", tenant, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	if len(store.deleteIDs) != 0 {
		t.Error("store.Delete must not be called for invalid UUID")
	}
}

func TestProjects_Delete_NotFound(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("55555555-5555-5555-5555-555555555555")
	resp := doProjects(t, srv, http.MethodDelete, "/v1/projects/"+uuid.New().String(), tenant, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404", resp.StatusCode)
	}
}

// Tenant isolation: DELETE on a project owned by a DIFFERENT tenant must
// return 404, not 403, and must NOT actually delete the row.
func TestProjects_Delete_DifferentTenantReturns404AndIsNoOp(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	tenantA := uuid.MustParse("aaaa2222-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	tenantB := uuid.MustParse("bbbb2222-bbbb-bbbb-bbbb-bbbbbbbbbbbb")

	p, err := store.Create(context.Background(), tenantB, "B-owns-this", "", "")
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	resp := doProjects(t, srv, http.MethodDelete, "/v1/projects/"+p.ID.String(), tenantA, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 (must not leak existence as 403)", resp.StatusCode)
	}

	// Project still exists for tenant B.
	if _, err := store.Get(context.Background(), tenantB, p.ID); err != nil {
		t.Fatalf("project deleted across tenants: %v", err)
	}
}

// ---------- ERROR MAPPING ----------

// A non-sentinel store error must surface as 500 internal — never a 404 (which
// would mask infrastructure faults as "not found") and never a 200 with a
// degraded body. One case per handler keeps the matrix honest.
func TestProjects_StoreError_MapsTo500(t *testing.T) {
	t.Parallel()
	tenant := uuid.MustParse("77777777-7777-7777-7777-777777777777")
	boom := errors.New("boom")

	cases := []struct {
		name   string
		setup  func(s *fakeProjectStore)
		method string
		path   func(seedID uuid.UUID) string
		body   []byte
	}{
		{
			name:   "list",
			setup:  func(s *fakeProjectStore) { s.listErr = boom },
			method: http.MethodGet,
			path:   func(uuid.UUID) string { return "/v1/projects" },
		},
		{
			name:   "create",
			setup:  func(s *fakeProjectStore) { s.createErr = boom },
			method: http.MethodPost,
			path:   func(uuid.UUID) string { return "/v1/projects" },
			body:   []byte(`{"name":"x"}`),
		},
		{
			name:   "get",
			setup:  func(s *fakeProjectStore) { s.getErr = boom },
			method: http.MethodGet,
			path:   func(id uuid.UUID) string { return "/v1/projects/" + id.String() },
		},
		{
			name:   "delete",
			setup:  func(s *fakeProjectStore) { s.deleteErr = boom },
			method: http.MethodDelete,
			path:   func(id uuid.UUID) string { return "/v1/projects/" + id.String() },
		},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newFakeStore()
			tc.setup(store)
			srv := httptest.NewServer(projectTestRouter(store))
			t.Cleanup(srv.Close)

			resp := doProjects(t, srv, tc.method, tc.path(uuid.New()), tenant, tc.body)
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusInternalServerError {
				t.Fatalf("status: got %d, want 500", resp.StatusCode)
			}
			var body map[string]string
			_ = json.NewDecoder(resp.Body).Decode(&body)
			if body["code"] != "internal" {
				t.Errorf("code: got %q, want internal", body["code"])
			}
			// Internal error message must not leak the underlying error.
			if strings.Contains(body["error"], "boom") {
				t.Errorf("error message leaked underlying error: %q", body["error"])
			}
		})
	}
}

// Create must reject a body containing fields outside the documented schema.
// Removing DisallowUnknownFields would silently drop the typo — a real footgun.
func TestProjects_Create_RejectsUnknownFields(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("88888888-8888-8888-8888-888888888888")
	body := []byte(`{"name":"x","tenant_id":"00000000-0000-0000-0000-000000000000"}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 (unknown field tenant_id must be rejected)", resp.StatusCode)
	}
	if len(store.createNames) != 0 {
		t.Errorf("Create called despite unknown field: %v", store.createNames)
	}
}

// ---------- BODY SIZE + DESCRIPTION LIMITS ----------

// M9: bodies larger than 64 KiB must be rejected with 400.
func TestProjects_Create_OversizedBodyRejected(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999991")
	// Build a body that exceeds 64 KiB.
	oversized := fmt.Sprintf(`{"name":%q}`, strings.Repeat("x", 64*1024+1))
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, []byte(oversized))
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for oversized body", resp.StatusCode)
	}
	if len(store.createNames) != 0 {
		t.Errorf("store.Create called with oversized body: %v", store.createNames)
	}
}

// M9: description longer than maxProjectDescLen must be rejected with 400.
func TestProjects_Create_OversizedDescriptionRejected(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999992")
	body, _ := json.Marshal(map[string]string{
		"name":        "valid-name",
		"description": strings.Repeat("d", maxProjectDescLen+1),
	})
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for oversized description", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
}

// M10: a name containing a null byte must be rejected with 400.
func TestProjects_Create_NullByteInNameRejected(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999993")
	// JSON string literal with Go escape sequence \x00 to inject a null byte.
	body := []byte(`{"name":"bad` + "\x00" + `name"}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for null byte in name", resp.StatusCode)
	}
	if len(store.createNames) != 0 {
		t.Errorf("store.Create called with null byte in name: %v", store.createNames)
	}
}

// M10: a null byte in description must be rejected with 400.
func TestProjects_Create_NullByteInDescriptionRejected(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999994")
	body := []byte(`{"name":"ok","description":"bad` + "\x00" + `desc"}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for null byte in description", resp.StatusCode)
	}
}

// L: a multi-byte UTF-8 name with exactly maxProjectNameLen runes must succeed.
func TestProjects_Create_MultibyteNameAtBoundaryAccepted(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999995")
	// "é" is 2 bytes in UTF-8; 255 of them = 510 bytes but only 255 runes.
	name := strings.Repeat("é", maxProjectNameLen)
	body, _ := json.Marshal(map[string]string{"name": name})
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 for 255-rune multibyte name", resp.StatusCode)
	}
}

// F10: createProject must trim the name and reject whitespace-only names —
// matching patchProject's behaviour. Without this, "   " is accepted on POST,
// stored as "   ", and then any subsequent PATCH that targets the same name
// is rejected for being blank — an inconsistency that lets data leak in
// through one verb that the other refuses.
func TestProjects_Create_RejectsWhitespaceOnlyName(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-99999999f100")
	body := []byte(`{"name":"   "}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for whitespace-only name", resp.StatusCode)
	}
	var b map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&b)
	if b["code"] != "invalid_request" {
		t.Errorf("code: got %q, want invalid_request", b["code"])
	}
	if len(store.createNames) != 0 {
		t.Errorf("Create must not be called for whitespace-only name: %v", store.createNames)
	}
}

// F10: createProject must trim leading/trailing whitespace from the name
// before persisting (matching patchProject). The stored name and the response
// body must reflect the trimmed value, not the user-submitted padding.
func TestProjects_Create_TrimsLeadingTrailingSpacesInName(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-99999999f101")
	body := []byte(`{"name":"  hello  "}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201", resp.StatusCode)
	}
	var got map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got["name"] != "hello" {
		t.Errorf("response name: got %v, want %q (must trim before persisting)", got["name"], "hello")
	}
	// The store must have received the trimmed name, not the padded one.
	if len(store.createNames) != 1 {
		t.Fatalf("Create call count: got %d, want 1", len(store.createNames))
	}
	if store.createNames[0] != "hello" {
		t.Errorf("Create name arg: got %q, want %q", store.createNames[0], "hello")
	}
}

// L: a multi-byte UTF-8 name with maxProjectNameLen+1 runes must be rejected.
func TestProjects_Create_MultibyteNameOverBoundaryRejected(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("99999999-9999-9999-9999-999999999996")
	name := strings.Repeat("é", maxProjectNameLen+1)
	body, _ := json.Marshal(map[string]string{"name": name})
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400 for 256-rune multibyte name", resp.StatusCode)
	}
}

// Sanity: the sentinel is a real, non-nil error and matches via errors.Is.
func TestErrProjectNotFound_IsSentinel(t *testing.T) {
	t.Parallel()
	if ErrProjectNotFound == nil {
		t.Fatal("ErrProjectNotFound is nil")
	}
	wrapped := fmt.Errorf("wrap: %w", ErrProjectNotFound)
	if !errors.Is(wrapped, ErrProjectNotFound) {
		t.Fatal("errors.Is failed to unwrap to ErrProjectNotFound")
	}
}

// ---------- PATCH ----------

// doPatchProject sends an authenticated, tenanted PATCH request to
// /v1/projects/{id} and returns the raw response. Mirrors doProjects.
func doPatchProject(t *testing.T, srv *httptest.Server, projectID string, tenant uuid.UUID, body []byte) *http.Response {
	t.Helper()
	url := srv.URL + "/v1/projects/" + projectID
	var req *http.Request
	var err error
	if body != nil {
		req, err = http.NewRequest(http.MethodPatch, url, bytes.NewReader(body))
	} else {
		req, err = http.NewRequest(http.MethodPatch, url, nil)
	}
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+projectTestSecret)
	if tenant != uuid.Nil {
		req.Header.Set("X-Finch-Tenant", tenant.String())
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("PATCH %s: %v", url, err)
	}
	return resp
}

// TestPatchProject covers all specified behaviours of PATCH /v1/projects/{id}.
func TestPatchProject(t *testing.T) {
	t.Parallel()

	tenant := uuid.MustParse("cccccccc-1111-1111-1111-cccccccccccc")

	// seedProject creates a project in the fake store and returns it.
	seedProject := func(t *testing.T, store *fakeProjectStore, name, desc string) Project {
		t.Helper()
		p, err := store.Create(context.Background(), tenant, name, desc, "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}
		return p
	}

	t.Run("happy path name only", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "original-name", "original-desc")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "New Name"})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status: got %d, want 200", resp.StatusCode)
		}
		var got map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if got["name"] != "New Name" {
			t.Errorf("name: got %v, want %q", got["name"], "New Name")
		}
		if got["description"] != "original-desc" {
			t.Errorf("description: got %v, want %q", got["description"], "original-desc")
		}
		if got["id"] != p.ID.String() {
			t.Errorf("id: got %v, want %s", got["id"], p.ID)
		}
		// Response MUST include tenant_id so Bird's authorize! can use it.
		gotTenant, ok := got["tenant_id"]
		if !ok {
			t.Fatal("response missing required tenant_id field")
		}
		if gotTenant != tenant.String() {
			t.Errorf("tenant_id: got %v, want %s", gotTenant, tenant)
		}
		// Store must have been called with the correct args.
		if len(store.updateArgs) != 1 {
			t.Fatalf("Update call count: got %d, want 1", len(store.updateArgs))
		}
		args := store.updateArgs[0]
		if args.tenantID != tenant {
			t.Errorf("Update tenantID: got %s, want %s", args.tenantID, tenant)
		}
		if args.id != p.ID {
			t.Errorf("Update id: got %s, want %s", args.id, p.ID)
		}
		wantName := "New Name"
		if args.in.Name == nil || *args.in.Name != wantName {
			t.Errorf("Update in.Name: got %v, want %q", args.in.Name, wantName)
		}
		if args.in.Description != nil {
			t.Errorf("Update in.Description: got %v, want nil (not provided)", args.in.Description)
		}
	})

	t.Run("happy path description only", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "unchanged-name", "old-desc")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"description": "New desc"})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status: got %d, want 200", resp.StatusCode)
		}
		var got map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if got["name"] != "unchanged-name" {
			t.Errorf("name: got %v, want %q", got["name"], "unchanged-name")
		}
		if got["description"] != "New desc" {
			t.Errorf("description: got %v, want %q", got["description"], "New desc")
		}
		if len(store.updateArgs) != 1 {
			t.Fatalf("Update call count: got %d, want 1", len(store.updateArgs))
		}
		args := store.updateArgs[0]
		if args.in.Name != nil {
			t.Errorf("Update in.Name: got %v, want nil (not provided)", args.in.Name)
		}
		wantDesc := "New desc"
		if args.in.Description == nil || *args.in.Description != wantDesc {
			t.Errorf("Update in.Description: got %v, want %q", args.in.Description, wantDesc)
		}
	})

	t.Run("happy path both fields", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "before-name", "before-desc")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "After Name", "description": "after desc"})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status: got %d, want 200", resp.StatusCode)
		}
		var got map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if got["name"] != "After Name" {
			t.Errorf("name: got %v, want %q", got["name"], "After Name")
		}
		if got["description"] != "after desc" {
			t.Errorf("description: got %v, want %q", got["description"], "after desc")
		}
		if len(store.updateArgs) != 1 {
			t.Fatalf("Update call count: got %d, want 1", len(store.updateArgs))
		}
		args := store.updateArgs[0]
		wantName, wantDesc := "After Name", "after desc"
		if args.in.Name == nil || *args.in.Name != wantName {
			t.Errorf("Update in.Name: got %v, want %q", args.in.Name, wantName)
		}
		if args.in.Description == nil || *args.in.Description != wantDesc {
			t.Errorf("Update in.Description: got %v, want %q", args.in.Description, wantDesc)
		}
	})

	t.Run("happy path description cleared", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "keep-name", "will-be-cleared")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		// description: "" is valid — it means "set to empty string".
		body, _ := json.Marshal(map[string]string{"description": ""})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status: got %d, want 200 (empty string description is valid — clears it)", resp.StatusCode)
		}
		var got map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if got["description"] != "" {
			t.Errorf("description: got %v, want empty string", got["description"])
		}
		if len(store.updateArgs) != 1 {
			t.Fatalf("Update call count: got %d, want 1", len(store.updateArgs))
		}
		args := store.updateArgs[0]
		emptyDesc := ""
		if args.in.Description == nil || *args.in.Description != emptyDesc {
			t.Errorf("Update in.Description: got %v, want pointer to empty string", args.in.Description)
		}
	})

	t.Run("empty body no fields", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "irrelevant", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{}`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for empty patch body", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if !strings.Contains(b["error"], "at least one field required") {
			t.Errorf("error: got %q, want message containing %q", b["error"], "at least one field required")
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called when body has no fields: %v", store.updateArgs)
		}
	})

	t.Run("null body no fields", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "irrelevant", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`null`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for null patch body", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for null body: %v", store.updateArgs)
		}
	})

	t.Run("explicit null name and null description treated as absent fields", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "keep", "keep desc")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{"name":null,"description":null}`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 — explicit JSON null fields count as absent", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called when all fields are null: %v", store.updateArgs)
		}
	})

	t.Run("blank name whitespace only", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "original", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "   "})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for whitespace-only name", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for blank name: %v", store.updateArgs)
		}
	})

	t.Run("name too long over 255 runes", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "short", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": strings.Repeat("a", maxProjectNameLen+1)})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for name > 255 runes", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for oversized name: %v", store.updateArgs)
		}
	})

	t.Run("description too long over 4096 runes", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "fine-name", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"description": strings.Repeat("d", maxProjectDescLen+1)})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for description > 4096 runes", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for oversized description: %v", store.updateArgs)
		}
	})

	t.Run("project not found", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		// Do NOT seed the project — store will return ErrProjectNotFound.
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		missing := uuid.New()
		body, _ := json.Marshal(map[string]string{"name": "anything"})
		resp := doPatchProject(t, srv, missing.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusNotFound {
			t.Fatalf("status: got %d, want 404 for unknown project", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "not_found" {
			t.Errorf("code: got %q, want not_found", b["code"])
		}
	})

	t.Run("cross tenant returns 404 not 403", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		tenantB := uuid.MustParse("bbbb3333-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
		// Project belongs to tenantB, but we'll request it as the primary tenant.
		p, err := store.Create(context.Background(), tenantB, "B-project", "", "")
		if err != nil {
			t.Fatalf("seed: %v", err)
		}
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "hostile update"})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusNotFound {
			t.Fatalf("status: got %d, want 404 (must not leak existence as 403)", resp.StatusCode)
		}
	})

	t.Run("db error maps to 500", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		// updateErr fires only inside Update, so seeding via Create is unaffected.
		store.updateErr = errors.New("db exploded")
		p := seedProject(t, store, "boom-project", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "trigger error"})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusInternalServerError {
			t.Fatalf("status: got %d, want 500", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "internal" {
			t.Errorf("code: got %q, want internal", b["code"])
		}
		// Must not leak internal error details.
		if strings.Contains(b["error"], "exploded") {
			t.Errorf("error message leaked internal detail: %q", b["error"])
		}
	})

	t.Run("missing tenant header", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "has-tenant", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		// uuid.Nil causes doPatchProject to omit the X-Finch-Tenant header.
		body, _ := json.Marshal(map[string]string{"name": "x"})
		resp := doPatchProject(t, srv, p.ID.String(), uuid.Nil, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 (RequireTenant rejects missing header)", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Error("Update must not be called when tenant header is absent")
		}
	})

	// F50: PATCH /v1/projects/{id} sits behind RequireSharedSecret; a request
	// with no Authorization header must return 401 before any handler logic
	// runs. Coverage gap: explicit auth-rejection check on the PATCH route.
	t.Run("unauthenticated returns 401", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "guarded", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "should not apply"})
		req, err := http.NewRequest(http.MethodPatch, srv.URL+"/v1/projects/"+p.ID.String(), bytes.NewReader(body))
		if err != nil {
			t.Fatalf("new request: %v", err)
		}
		// Deliberately no Authorization header. Tenant header is irrelevant
		// because auth runs first.
		req.Header.Set("X-Finch-Tenant", tenant.String())
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatalf("do PATCH: %v", err)
		}
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("status: got %d, want 401 (PATCH must be inside RequireSharedSecret group)", resp.StatusCode)
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for unauthenticated request: %v", store.updateArgs)
		}
	})

	// F51: PATCH /v1/projects/{id} uses json.NewDecoder(...).DisallowUnknownFields(),
	// so a body with an unknown key must be rejected with 400 invalid_request
	// before any store interaction. Coverage gap: this exact behaviour is asserted
	// for createProject but not for patchProject.
	t.Run("rejects unknown fields", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "schema-strict", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		// "extra" is not a documented field on PATCH; DisallowUnknownFields
		// must reject the entire body.
		body := []byte(`{"name":"x","extra":"y"}`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 (unknown field must be rejected)", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called when body has unknown fields: %v", store.updateArgs)
		}
	})

	t.Run("invalid project UUID in path", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": "x"})
		resp := doPatchProject(t, srv, "not-a-uuid", tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for non-UUID path param", resp.StatusCode)
		}
		var b map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&b)
		if b["code"] != "invalid_request" {
			t.Errorf("code: got %q, want invalid_request", b["code"])
		}
		if len(store.updateArgs) != 0 {
			t.Error("Update must not be called for invalid UUID path")
		}
	})

	t.Run("name exactly 255 runes accepted", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "under-limit", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body, _ := json.Marshal(map[string]string{"name": strings.Repeat("a", maxProjectNameLen)})
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status: got %d, want 200 for name at exactly 255 runes", resp.StatusCode)
		}
	})

	t.Run("name null byte rejected", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "clean", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{"name":"bad` + "\x00" + `name"}`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for null byte in name", resp.StatusCode)
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for null byte in name: %v", store.updateArgs)
		}
	})

	t.Run("description null byte rejected", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "clean", "")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{"description":"bad` + "\x00" + `desc"}`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status: got %d, want 400 for null byte in description", resp.StatusCode)
		}
		if len(store.updateArgs) != 0 {
			t.Errorf("Update must not be called for null byte in description: %v", store.updateArgs)
		}
	})

	// F19: patchProject must trim leading/trailing whitespace from the
	// description for consistency with the name-trim behaviour. Without this,
	// description "  spaced  " is stored verbatim while a name with the same
	// padding would be trimmed — an asymmetry between the two text fields.
	t.Run("description trimmed on patch", func(t *testing.T) {
		t.Parallel()
		store := newFakeStore()
		p := seedProject(t, store, "untouched-name", "old-desc")
		srv := httptest.NewServer(projectTestRouter(store))
		t.Cleanup(srv.Close)

		body := []byte(`{"description":"  spaced  "}`)
		resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			t.Fatalf("status: got %d, want 200", resp.StatusCode)
		}
		var got map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if got["description"] != "spaced" {
			t.Errorf("response description: got %v, want %q (must trim before persisting)", got["description"], "spaced")
		}
		if len(store.updateArgs) != 1 {
			t.Fatalf("Update call count: got %d, want 1", len(store.updateArgs))
		}
		args := store.updateArgs[0]
		if args.in.Description == nil {
			t.Fatalf("Update in.Description: got nil, want pointer to %q", "spaced")
		}
		if *args.in.Description != "spaced" {
			t.Errorf("Update in.Description: got %q, want %q (handler must trim before calling store)", *args.in.Description, "spaced")
		}
	})
}

// ---------- DUPLICATE NAME CONFLICT (sauce-lsly D2) ----------
//
// Create must surface ErrProjectNameTaken from the store as 409 Conflict with
// the canonical envelope shape (code "conflict"), matching the precedent at
// notes.go:889 (edge-already-exists). The Bird side already maps 409 to
// BrainClient::Conflict. Until the handler adds the new error mapping, these
// tests are RED.

// Same-case duplicate name → 409 with code "conflict" and a name-specific
// human-readable error message. The store signals the collision via
// ErrProjectNameTaken (which today does not exist — sentinel landing in GREEN).
func TestProjects_Create_DuplicateName_SameCase_Returns409Conflict(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	store.createErr = ErrProjectNameTaken
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	body := []byte(`{"name":"Foo"}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("status: got %d, want 409 Conflict (per sauce-lsly D2)", resp.StatusCode)
	}
	var got map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	if got["code"] != "conflict" {
		t.Errorf("code: got %q, want %q (matches notes.go:889 precedent)", got["code"], "conflict")
	}
	if got["error"] == "" {
		t.Error("error: got empty string, want a non-empty human-readable message")
	}
	// The error message must mention the name field — Bird surfaces it to the
	// user. A generic "conflict" string would not be actionable.
	if !strings.Contains(strings.ToLower(got["error"]), "name") {
		t.Errorf("error: got %q, want a message mentioning %q so Bird can surface it", got["error"], "name")
	}
	// Internal error message must not leak the underlying error.
	if strings.Contains(got["error"], "ErrProjectNameTaken") {
		t.Errorf("error message leaked sentinel name: %q", got["error"])
	}
}

// Mixed-case collision (caller submits "FOO" while "foo" exists) must produce
// the identical 409 envelope. The handler only sees the store's
// ErrProjectNameTaken — it does not branch on the request casing — so this is
// the same path. We pin it explicitly because the Bird-side UX guarantee is
// "any case collision yields the same conflict response".
func TestProjects_Create_DuplicateName_MixedCase_Returns409Conflict(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	store.createErr = ErrProjectNameTaken
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	body := []byte(`{"name":"FOO"}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("status: got %d, want 409 Conflict", resp.StatusCode)
	}
	var got map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	if got["code"] != "conflict" {
		t.Errorf("code: got %q, want %q", got["code"], "conflict")
	}
}

// Regression guard: a unique, valid name still returns 201 Created. The new
// ErrProjectNameTaken branch must NOT be reached for the happy path; ensure
// the handler does not over-match (e.g. mapping every non-nil store error to
// 409).
func TestProjects_Create_UniqueName_Still201(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	tenant := uuid.MustParse("cccccccc-cccc-cccc-cccc-cccccccccccc")
	body := []byte(`{"name":"unique-name"}`)
	resp := doProjects(t, srv, http.MethodPost, "/v1/projects", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("status: got %d, want 201 Created (happy path must not regress)", resp.StatusCode)
	}
}

// ---------- PATCH DUPLICATE NAME CONFLICT (sauce-lsly C1a) ----------
//
// patchProject must surface ErrProjectNameTaken from the store as 409 Conflict
// with the same canonical envelope shape used by createProject (code "conflict",
// error message mentioning "name"). Today the handler falls through to
// respondNotFoundOr500 which emits 500. These tests are RED until GREEN adds the
// errors.Is(err, ErrProjectNameTaken) check before that call.

// When the store returns ErrProjectNameTaken on Update, the handler must respond
// 409 Conflict with code "conflict" and a human-readable error mentioning "name".
func TestPatchProject_DuplicateName_Returns409Conflict(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	store.updateErr = ErrProjectNameTaken

	// Seed a project so the handler reaches the store.Update call (id must be a
	// valid UUID; the fake store will return updateErr regardless).
	tenant := uuid.MustParse("dddddddd-1111-1111-1111-dddddddddddd")
	p, err := store.Create(context.Background(), tenant, "Original", "", "")
	if err != nil {
		t.Fatalf("seed: %v", err)
	}

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"name": "Duplicate"})
	resp := doPatchProject(t, srv, p.ID.String(), tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("status: got %d, want 409 Conflict (per sauce-lsly C1a — store returns ErrProjectNameTaken)", resp.StatusCode)
	}
	var got map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	if got["code"] != "conflict" {
		t.Errorf("code: got %q, want %q (must match createProject and notes.go:889 precedent)", got["code"], "conflict")
	}
	wantError := "project name already taken"
	if got["error"] != wantError {
		t.Errorf("error: got %q, want %q", got["error"], wantError)
	}
}

// Regression guard: when the store returns ErrProjectNotFound on Update,
// the handler must still respond 404 — the new ErrProjectNameTaken branch
// must not swallow or reroute the not-found path.
func TestPatchProject_NotFound_Returns404(t *testing.T) {
	t.Parallel()
	store := newFakeStore()
	store.updateErr = ErrProjectNotFound

	tenant := uuid.MustParse("eeeeeeee-1111-1111-1111-eeeeeeeeeeee")
	missingID := uuid.New()

	srv := httptest.NewServer(projectTestRouter(store))
	t.Cleanup(srv.Close)

	body, _ := json.Marshal(map[string]string{"name": "New Name"})
	resp := doPatchProject(t, srv, missingID.String(), tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status: got %d, want 404 Not Found (ErrProjectNotFound must not regress)", resp.StatusCode)
	}
	var got map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	if got["code"] != "not_found" {
		t.Errorf("code: got %q, want %q", got["code"], "not_found")
	}
}
