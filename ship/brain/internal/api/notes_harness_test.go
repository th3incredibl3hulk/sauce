package api

import (
	"context"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/google/uuid"
)

// Canonical timestamps used across fake-store operations. Centralised here so
// tests that assert on time fields don't hard-code literal time.Date calls.
var (
	testNow          = time.Date(2026, 4, 25, 12, 0, 0, 0, time.UTC)
	testNowPlus1Hour = time.Date(2026, 4, 25, 13, 0, 0, 0, time.UTC)
	testNowPlus2Hour = time.Date(2026, 4, 25, 14, 0, 0, 0, time.UTC)
)

// newTestNote mints a Note with sensible defaults for direct insertion into a
// fakeNoteStore.notes map (i.e. when a test wants to bypass the Create path).
// Type defaults to "ce:Note", frontmatter and aliases are non-nil, both
// timestamps are testMCPNow, AuthorType is empty (renders the schema default
// at API edges), AuthorID is nil, and Version is 1 (matches the DB default).
//
// Tests that need a non-default field should set it on the returned Note
// before storing — the goal here is to keep call-site noise to the
// (id, tenant, project, title, body) tuple that varies between cases.
// NewNoteRow is a 13-arg positional (includes version).
func newTestNote(id, tenantID, projectID uuid.UUID, title, body string) Note {
	return NewNoteRow(
		id, tenantID, projectID,
		"ce:Note", title, body,
		map[string]any{}, []string{},
		testMCPNow, testMCPNow,
		"", nil, 1,
	)
}

// fakeNoteStore is a tenant-scoped in-memory NoteStore used by handler
// tests. Cross-tenant Get/Update/Delete and Link operations return
// ErrNoteNotFound — the same contract the real Postgres store must honour.
//
// Concurrency: every mutating field is guarded by mu. Tests that exercise
// goroutines share *fakeNoteStore via this mutex; this is the channel /
// race-aware pattern carried over from the projects harness lessons.
type fakeNoteStore struct {
	mu    sync.Mutex
	notes map[uuid.UUID]Note // keyed by note id
	// projectTenants maps a project id to the tenant that owns it. The
	// notes table has no tenant_id column, so the harness mirrors the
	// real-DB JOIN by looking up project ownership here.
	projectTenants map[uuid.UUID]uuid.UUID
	edges          []Edge

	// Programmable behavior:
	projectExistsErr error
	listErr          error
	createErr        error
	getErr           error
	updateErr        error
	deleteErr        error
	linkErr          error

	// Observed call args:
	listTenants    []uuid.UUID
	listProjects   []uuid.UUID
	listFilters    []NoteFilter
	createTenants  []uuid.UUID
	createInputs   []NoteInput
	getTenants     []uuid.UUID
	updateTenants  []uuid.UUID
	deleteTenants  []uuid.UUID
	deleteIDs      []uuid.UUID
	linkTenants    []uuid.UUID
	createIDToMint uuid.UUID // if zero, store mints fresh
	linkIDToMint   uuid.UUID

	// Search:
	searchErr     error
	searchResults []SearchResult // when non-nil, returned verbatim by Search
	searchTenants []uuid.UUID
	searchProjs   []uuid.UUID
	searchOpts    []SearchOptions

	// References:
	referencesErr     error
	referencesTenants []uuid.UUID
	referencesNotes   []uuid.UUID

	// DeleteInProject / LinkInProject (Admin MCP):
	deleteInProjectProjs []uuid.UUID
	linkInProjectProjs   []uuid.UUID
	linkInProjectFrom    []uuid.UUID
	linkInProjectTo      []uuid.UUID
	linkInProjectRel     []string
}

// Compile-time assertions: harness fakes must keep up with the NoteStore
// contract. If a method is added to the interface, this file fails to build
// before any test runs — preventing silent harness drift.
var (
	_ NoteStore = (*fakeNoteStore)(nil)
	_ NoteStore = noopNoteStore{}
)

func newFakeNoteStore() *fakeNoteStore {
	return &fakeNoteStore{
		notes:          map[uuid.UUID]Note{},
		projectTenants: map[uuid.UUID]uuid.UUID{},
	}
}

// seedProject registers projectID as belonging to tenantID. Necessary
// because the fake mirrors the projects-JOIN tenant scope rather than the
// notes table's columns.
func (s *fakeNoteStore) seedProject(projectID, tenantID uuid.UUID) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.projectTenants[projectID] = tenantID
}

func (s *fakeNoteStore) ProjectExistsForTenant(_ context.Context, tenantID, projectID uuid.UUID) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.projectExistsErr != nil {
		return false, s.projectExistsErr
	}
	owner, ok := s.projectTenants[projectID]
	return ok && owner == tenantID, nil
}

func (s *fakeNoteStore) ListByProject(_ context.Context, tenantID, projectID uuid.UUID, f NoteFilter) ([]Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.listTenants = append(s.listTenants, tenantID)
	s.listProjects = append(s.listProjects, projectID)
	s.listFilters = append(s.listFilters, f)
	if s.listErr != nil {
		return nil, s.listErr
	}
	owner, ok := s.projectTenants[projectID]
	if !ok || owner != tenantID {
		// No project visible to this tenant -> empty list (mirrors
		// projects-JOIN: no rows returned).
		return []Note{}, nil
	}
	out := []Note{}
	for _, n := range s.notes {
		if n.ProjectID != projectID {
			continue
		}
		if f.Type != "" && n.Type != f.Type {
			continue
		}
		if f.Alias != "" {
			matched := false
			for _, a := range n.Aliases {
				if a == f.Alias {
					matched = true
					break
				}
			}
			if !matched {
				continue
			}
		}
		out = append(out, n)
	}
	// Apply Offset then Limit (mirrors LIMIT $5 OFFSET $6 in the real store).
	// Note: ordering is intentionally not stable here because the fake's map
	// iteration order is unspecified; tests that depend on pagination order
	// must seed deterministic content or assert filter values, not row order.
	if f.Offset > 0 {
		if f.Offset >= len(out) {
			return []Note{}, nil
		}
		out = out[f.Offset:]
	}
	if f.Limit > 0 && len(out) > f.Limit {
		out = out[:f.Limit]
	}
	return out, nil
}

func (s *fakeNoteStore) Create(_ context.Context, tenantID uuid.UUID, in NoteInput) (Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.createTenants = append(s.createTenants, tenantID)
	s.createInputs = append(s.createInputs, in)
	if s.createErr != nil {
		return Note{}, s.createErr
	}
	owner, ok := s.projectTenants[in.ProjectID]
	if !ok || owner != tenantID {
		return Note{}, ErrNoteNotFound
	}
	id := s.createIDToMint
	if id == (uuid.UUID{}) {
		id = uuid.New()
	}
	now := testNow
	noteType := in.Type
	if noteType == "" {
		noteType = "ce:Note"
	}
	fm := in.Frontmatter
	if fm == nil {
		fm = map[string]any{}
	}
	aliases := in.Aliases
	if aliases == nil {
		aliases = []string{}
	}
	// Mirror the SQL COALESCE(NULLIF($N, ''), 'ce:HumanAuthor') for author_type
	// and NULLIF($N, '') for author_id so the fake's defaulting matches the
	// real Postgres path. AuthorID stays a *string — nil means SQL NULL.
	authorType := in.AuthorType
	if authorType == "" {
		authorType = "ce:HumanAuthor"
	}
	n := Note{
		ID:          id,
		TenantID:    tenantID,
		ProjectID:   in.ProjectID,
		Type:        noteType,
		Title:       in.Title,
		Body:        in.Body,
		Frontmatter: fm,
		Aliases:     aliases,
		AuthorType:  authorType,
		AuthorID:    in.AuthorID,
		CreatedAt:   now,
		UpdatedAt:   now,
		Version:     1,
	}
	s.notes[id] = n
	return n, nil
}

func (s *fakeNoteStore) Get(_ context.Context, tenantID, noteID uuid.UUID) (Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.getTenants = append(s.getTenants, tenantID)
	if s.getErr != nil {
		return Note{}, s.getErr
	}
	n, ok := s.notes[noteID]
	if !ok {
		return Note{}, ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[n.ProjectID]
	if !hasOwner || owner != tenantID {
		return Note{}, ErrNoteNotFound
	}
	return n, nil
}

func (s *fakeNoteStore) Update(_ context.Context, tenantID, noteID uuid.UUID, in NoteInput) (Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.updateTenants = append(s.updateTenants, tenantID)
	if s.updateErr != nil {
		return Note{}, s.updateErr
	}
	n, ok := s.notes[noteID]
	if !ok {
		return Note{}, ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[n.ProjectID]
	if !hasOwner || owner != tenantID {
		return Note{}, ErrNoteNotFound
	}
	// Version check: if in.Version is nonzero and doesn't match stored version,
	// the note exists but was modified — return ErrVersionConflict, not NotFound.
	if in.Version != 0 && n.Version != in.Version {
		return Note{}, ErrVersionConflict
	}
	// PUT semantics: full replace (no COALESCE / fallback to existing values).
	n.Type = in.Type
	n.Title = in.Title
	n.Body = in.Body
	fm := in.Frontmatter
	if fm == nil {
		fm = map[string]any{}
	}
	n.Frontmatter = fm
	aliases := in.Aliases
	if aliases == nil {
		aliases = []string{}
	}
	n.Aliases = aliases
	n.UpdatedAt = testNowPlus1Hour
	n.Version++
	s.notes[noteID] = n
	return n, nil
}

func (s *fakeNoteStore) Delete(_ context.Context, tenantID, noteID uuid.UUID) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.deleteTenants = append(s.deleteTenants, tenantID)
	s.deleteIDs = append(s.deleteIDs, noteID)
	if s.deleteErr != nil {
		return s.deleteErr
	}
	n, ok := s.notes[noteID]
	if !ok {
		return ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[n.ProjectID]
	if !hasOwner || owner != tenantID {
		return ErrNoteNotFound
	}
	delete(s.notes, noteID)
	return nil
}

func (s *fakeNoteStore) Link(_ context.Context, tenantID, fromID, toID uuid.UUID, relType string) (Edge, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.linkTenants = append(s.linkTenants, tenantID)
	if s.linkErr != nil {
		return Edge{}, s.linkErr
	}
	if fromID == toID {
		return Edge{}, ErrNoteSelfLink
	}
	from, ok := s.notes[fromID]
	if !ok {
		return Edge{}, ErrNoteNotFound
	}
	if owner, hasOwner := s.projectTenants[from.ProjectID]; !hasOwner || owner != tenantID {
		return Edge{}, ErrNoteNotFound
	}
	to, ok := s.notes[toID]
	if !ok {
		return Edge{}, ErrNoteNotFound
	}
	if owner, hasOwner := s.projectTenants[to.ProjectID]; !hasOwner || owner != tenantID {
		return Edge{}, ErrNoteNotFound
	}
	for _, e := range s.edges {
		if e.FromNote == fromID && e.ToNote == toID && e.RelType == relType {
			return Edge{}, ErrEdgeAlreadyExists
		}
	}
	id := s.linkIDToMint
	if id == (uuid.UUID{}) {
		id = uuid.New()
	}
	now := testNowPlus2Hour
	e := Edge{
		ID:        id,
		ProjectID: from.ProjectID,
		FromNote:  fromID,
		ToNote:    toID,
		RelType:   relType,
		CreatedAt: now,
	}
	s.edges = append(s.edges, e)
	return e, nil
}

// Search implements api.NoteStore for the fake. Cross-tenant -> empty.
// If searchResults is non-nil, returns those verbatim (filtered by limit
// only). Otherwise performs a naive substring scan over title+body.
func (s *fakeNoteStore) Search(_ context.Context, tenantID, projectID uuid.UUID, opts SearchOptions) ([]SearchResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.searchTenants = append(s.searchTenants, tenantID)
	s.searchProjs = append(s.searchProjs, projectID)
	s.searchOpts = append(s.searchOpts, opts)
	if s.searchErr != nil {
		return nil, s.searchErr
	}
	owner, ok := s.projectTenants[projectID]
	if !ok || owner != tenantID {
		// Cross-tenant or missing project — surface as not found so the
		// handler returns 404 (uniform with the rest of the notes API).
		return nil, ErrNoteNotFound
	}
	if s.searchResults != nil {
		out := s.searchResults
		if opts.Limit > 0 && len(out) > opts.Limit {
			out = out[:opts.Limit]
		}
		return out, nil
	}
	out := []SearchResult{}
	for _, n := range s.notes {
		if n.ProjectID != projectID {
			continue
		}
		if opts.Type != "" && n.Type != opts.Type {
			continue
		}
		if opts.Query != "" && !strings.Contains(n.Title+" "+n.Body, opts.Query) {
			continue
		}
		out = append(out, SearchResult{
			NoteID:  n.ID.String(),
			Title:   n.Title,
			Score:   1.0,
			Snippet: n.Body,
		})
	}
	if opts.Limit > 0 && len(out) > opts.Limit {
		out = out[:opts.Limit]
	}
	return out, nil
}

// ListReferencesFrom implements api.NoteStore for the fake. Returns only
// outbound edges (e.FromNote == noteID), tenant-scoped.
func (s *fakeNoteStore) ListReferencesFrom(_ context.Context, tenantID, noteID uuid.UUID) ([]Edge, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.referencesTenants = append(s.referencesTenants, tenantID)
	s.referencesNotes = append(s.referencesNotes, noteID)
	if s.referencesErr != nil {
		return nil, s.referencesErr
	}
	from, ok := s.notes[noteID]
	if !ok {
		return nil, ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[from.ProjectID]
	if !hasOwner || owner != tenantID {
		return nil, ErrNoteNotFound
	}
	out := []Edge{}
	for _, e := range s.edges {
		if e.FromNote == noteID {
			out = append(out, e)
		}
	}
	return out, nil
}

// GetInProject implements api.NoteStore for the fake. Returns ErrNoteNotFound
// if the note exists but doesn't belong to projectID.
func (s *fakeNoteStore) GetInProject(_ context.Context, tenantID, projectID, noteID uuid.UUID) (Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.getTenants = append(s.getTenants, tenantID)
	if s.getErr != nil {
		return Note{}, s.getErr
	}
	n, ok := s.notes[noteID]
	if !ok {
		return Note{}, ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[n.ProjectID]
	if !hasOwner || owner != tenantID {
		return Note{}, ErrNoteNotFound
	}
	if n.ProjectID != projectID {
		return Note{}, ErrNoteNotFound
	}
	return n, nil
}

func (s *fakeNoteStore) ListEdgesByProject(_ context.Context, tenantID, projectID uuid.UUID) ([]Edge, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := []Edge{}
	for _, e := range s.edges {
		if e.ProjectID == projectID {
			out = append(out, e)
		}
	}
	return out, nil
}

// ListReferencesFromInProject implements api.NoteStore for the fake. Returns
// ErrNoteNotFound if the note exists but doesn't belong to projectID.
func (s *fakeNoteStore) ListReferencesFromInProject(_ context.Context, tenantID, projectID, noteID uuid.UUID) ([]Edge, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.referencesTenants = append(s.referencesTenants, tenantID)
	s.referencesNotes = append(s.referencesNotes, noteID)
	if s.referencesErr != nil {
		return nil, s.referencesErr
	}
	from, ok := s.notes[noteID]
	if !ok {
		return nil, ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[from.ProjectID]
	if !hasOwner || owner != tenantID {
		return nil, ErrNoteNotFound
	}
	if from.ProjectID != projectID {
		return nil, ErrNoteNotFound
	}
	out := []Edge{}
	for _, e := range s.edges {
		if e.FromNote == noteID {
			out = append(out, e)
		}
	}
	return out, nil
}

// DeleteInProject implements api.NoteStore for the fake. Returns ErrNoteNotFound
// if the note exists in the tenant but in a different project.
func (s *fakeNoteStore) DeleteInProject(_ context.Context, tenantID, projectID, noteID uuid.UUID) (err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.deleteTenants = append(s.deleteTenants, tenantID)
	s.deleteIDs = append(s.deleteIDs, noteID)
	s.deleteInProjectProjs = append(s.deleteInProjectProjs, projectID)
	if s.deleteErr != nil {
		return s.deleteErr
	}
	n, ok := s.notes[noteID]
	if !ok {
		return ErrNoteNotFound
	}
	owner, hasOwner := s.projectTenants[n.ProjectID]
	if !hasOwner || owner != tenantID {
		return ErrNoteNotFound
	}
	if n.ProjectID != projectID {
		return ErrNoteNotFound
	}
	delete(s.notes, noteID)
	return nil
}

// LinkInProject implements api.NoteStore for the fake. Verifies BOTH endpoints
// belong to projectID within tenantID. Self-link -> ErrNoteSelfLink.
func (s *fakeNoteStore) LinkInProject(_ context.Context, tenantID, projectID, fromID, toID uuid.UUID, relType string) (Edge, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.linkTenants = append(s.linkTenants, tenantID)
	s.linkInProjectProjs = append(s.linkInProjectProjs, projectID)
	s.linkInProjectFrom = append(s.linkInProjectFrom, fromID)
	s.linkInProjectTo = append(s.linkInProjectTo, toID)
	s.linkInProjectRel = append(s.linkInProjectRel, relType)
	if s.linkErr != nil {
		return Edge{}, s.linkErr
	}
	if fromID == toID {
		return Edge{}, ErrNoteSelfLink
	}
	from, ok := s.notes[fromID]
	if !ok {
		return Edge{}, ErrNoteNotFound
	}
	if owner, hasOwner := s.projectTenants[from.ProjectID]; !hasOwner || owner != tenantID {
		return Edge{}, ErrNoteNotFound
	}
	if from.ProjectID != projectID {
		return Edge{}, ErrNoteNotFound
	}
	to, ok := s.notes[toID]
	if !ok {
		return Edge{}, ErrNoteNotFound
	}
	if owner, hasOwner := s.projectTenants[to.ProjectID]; !hasOwner || owner != tenantID {
		return Edge{}, ErrNoteNotFound
	}
	if to.ProjectID != projectID {
		return Edge{}, ErrNoteNotFound
	}
	for _, e := range s.edges {
		if e.FromNote == fromID && e.ToNote == toID && e.RelType == relType {
			return Edge{}, ErrEdgeAlreadyExists
		}
	}
	id := s.linkIDToMint
	if id == (uuid.UUID{}) {
		id = uuid.New()
	}
	now := testNowPlus2Hour
	e := Edge{
		ID:        id,
		ProjectID: projectID,
		FromNote:  fromID,
		ToNote:    toID,
		RelType:   relType,
		CreatedAt: now,
	}
	s.edges = append(s.edges, e)
	return e, nil
}

func (s *fakeNoteStore) LinkBatch(_ context.Context, projectID uuid.UUID, fromIDs, toIDs []uuid.UUID, relType string) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.linkErr != nil {
		return 0, s.linkErr
	}
	created := 0
	for i := range fromIDs {
		if fromIDs[i] == toIDs[i] {
			continue
		}
		dup := false
		for _, e := range s.edges {
			if e.FromNote == fromIDs[i] && e.ToNote == toIDs[i] && e.RelType == relType {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		s.edges = append(s.edges, Edge{
			ID:        uuid.New(),
			ProjectID: projectID,
			FromNote:  fromIDs[i],
			ToNote:    toIDs[i],
			RelType:   relType,
			CreatedAt: testNowPlus2Hour,
		})
		created++
	}
	return created, nil
}

// notesTestSecret is the bearer token used for handler integration tests
// that exercise the full middleware stack via a notes-only test harness.
const notesTestSecret = "notes-test-secret-with-enough-entropy-aaaaaaaa"

// newNotesTestHarness builds a chi router that mirrors NewRouter wiring,
// but with only MountNotes mounted (no projects routes). MountNotes is
// gated by RequireSharedSecret + RequireTenant exactly as in production.
func newNotesTestHarness(secret string, store NoteStore) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(RequestIDHeader)
	r.Use(middleware.Recoverer)

	r.Get("/healthz", Healthz)

	r.Group(func(r chi.Router) {
		r.Use(RequireSharedSecret(secret))
		r.Use(RequireTenant)
		MountNotes(r, store)
	})

	return r
}

func notesTestRouter(store NoteStore) http.Handler {
	return newNotesTestHarness(notesTestSecret, store)
}

// noopNoteStore is a NoteStore that returns errors on every method. It is
// used to satisfy NewRouter's notes-store argument in tests that do NOT
// exercise the notes API (e.g., healthz, auth tests). Calling any method
// against it during a test is a programming error in that test.
type noopNoteStore struct{}

func (noopNoteStore) ProjectExistsForTenant(context.Context, uuid.UUID, uuid.UUID) (bool, error) {
	return false, nil
}
func (noopNoteStore) ListByProject(context.Context, uuid.UUID, uuid.UUID, NoteFilter) ([]Note, error) {
	return nil, ErrNoteNotFound
}
func (noopNoteStore) Create(context.Context, uuid.UUID, NoteInput) (Note, error) {
	return Note{}, ErrNoteNotFound
}
func (noopNoteStore) Get(context.Context, uuid.UUID, uuid.UUID) (Note, error) {
	return Note{}, ErrNoteNotFound
}
func (noopNoteStore) Update(context.Context, uuid.UUID, uuid.UUID, NoteInput) (Note, error) {
	return Note{}, ErrNoteNotFound
}
func (noopNoteStore) Delete(context.Context, uuid.UUID, uuid.UUID) error { return ErrNoteNotFound }
func (noopNoteStore) Link(context.Context, uuid.UUID, uuid.UUID, uuid.UUID, string) (Edge, error) {
	return Edge{}, ErrNoteNotFound
}
func (noopNoteStore) Search(context.Context, uuid.UUID, uuid.UUID, SearchOptions) ([]SearchResult, error) {
	return nil, ErrNoteNotFound
}
func (noopNoteStore) ListReferencesFrom(context.Context, uuid.UUID, uuid.UUID) ([]Edge, error) {
	return nil, ErrNoteNotFound
}
func (noopNoteStore) GetInProject(context.Context, uuid.UUID, uuid.UUID, uuid.UUID) (Note, error) {
	return Note{}, ErrNoteNotFound
}
func (noopNoteStore) ListReferencesFromInProject(context.Context, uuid.UUID, uuid.UUID, uuid.UUID) ([]Edge, error) {
	return nil, ErrNoteNotFound
}
func (noopNoteStore) ListEdgesByProject(context.Context, uuid.UUID, uuid.UUID) ([]Edge, error) {
	return nil, nil
}
func (noopNoteStore) DeleteInProject(context.Context, uuid.UUID, uuid.UUID, uuid.UUID) error {
	return ErrNoteNotFound
}
func (noopNoteStore) LinkInProject(context.Context, uuid.UUID, uuid.UUID, uuid.UUID, uuid.UUID, string) (Edge, error) {
	return Edge{}, ErrNoteNotFound
}
func (noopNoteStore) LinkBatch(context.Context, uuid.UUID, []uuid.UUID, []uuid.UUID, string) (int, error) {
	return 0, ErrNoteNotFound
}
