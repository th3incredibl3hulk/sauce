package overlay

import (
	"context"
	"errors"
	"log/slog"
	"os"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/collibra/distill/extract"
	"github.com/google/uuid"
)

// --- mocks ---

type mockExtractor struct {
	result *extract.ExtractionResult
	err    error
	calls  int32
}

func (m *mockExtractor) Extract(_ context.Context, _ string, _ []string) (*extract.ExtractionResult, error) {
	atomic.AddInt32(&m.calls, 1)
	return m.result, m.err
}

type mockStore struct {
	mu    sync.Mutex
	notes map[uuid.UUID]Note
	links []linkRecord

	getNoteBody   string
	getErr        error
	createSeq     int
	conceptNotes  []ExistingNote
	listErr       error
	createdInputs []NoteInput
	updatedInputs []updateRecord
	linkErr       error
}

type linkRecord struct {
	fromID, toID uuid.UUID
	relType      string
}

type updateRecord struct {
	noteID uuid.UUID
	input  NoteInput
}

func newMockStore() *mockStore {
	return &mockStore{notes: make(map[uuid.UUID]Note)}
}

func (s *mockStore) Get(_ context.Context, _, noteID uuid.UUID) (Note, error) {
	if s.getErr != nil {
		return Note{}, s.getErr
	}
	return Note{ID: noteID, Body: s.getNoteBody}, nil
}

func (s *mockStore) Create(_ context.Context, _ uuid.UUID, in NoteInput) (Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id := uuid.New()
	n := Note{ID: id, Body: in.Body}
	s.notes[id] = n
	s.createdInputs = append(s.createdInputs, in)
	s.createSeq++
	return n, nil
}

func (s *mockStore) Update(_ context.Context, _, noteID uuid.UUID, in NoteInput) (Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := Note{ID: noteID, Body: in.Body}
	s.notes[noteID] = n
	s.updatedInputs = append(s.updatedInputs, updateRecord{noteID: noteID, input: in})
	return n, nil
}

func (s *mockStore) Delete(_ context.Context, _, _ uuid.UUID) error {
	return nil
}

func (s *mockStore) Link(_ context.Context, _, fromID, toID uuid.UUID, relType string) (Edge, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.linkErr != nil {
		return Edge{}, s.linkErr
	}
	s.links = append(s.links, linkRecord{fromID: fromID, toID: toID, relType: relType})
	return Edge{ID: uuid.New()}, nil
}

func (s *mockStore) LinkBatch(_ context.Context, _ uuid.UUID, fromIDs, toIDs []uuid.UUID, relType string) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.linkErr != nil {
		return 0, s.linkErr
	}
	for i := range fromIDs {
		s.links = append(s.links, linkRecord{fromID: fromIDs[i], toID: toIDs[i], relType: relType})
	}
	return len(fromIDs), nil
}

func (s *mockStore) ListConceptNotes(_ context.Context, _, _ uuid.UUID) ([]ExistingNote, error) {
	if s.listErr != nil {
		return nil, s.listErr
	}
	return s.conceptNotes, nil
}

func testLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelError}))
}

// --- tests ---

func TestNormalizeDomain(t *testing.T) {
	tests := []struct {
		input string
		want  string
	}{
		{"Enterprise", "enterprise"},
		{"Data Engineering", "data-engineering"},
		{"  Analytics  ", "analytics"},
		{"SOLAR PANEL monitoring", "solar-panel-monitoring"},
		{"already-kebab", "already-kebab"},
		{"", ""},
	}
	for _, tt := range tests {
		t.Run(tt.input, func(t *testing.T) {
			got := normalizeDomain(tt.input)
			if got != tt.want {
				t.Errorf("normalizeDomain(%q) = %q, want %q", tt.input, got, tt.want)
			}
		})
	}
}

func TestMergeAliases(t *testing.T) {
	tests := []struct {
		name     string
		existing []string
		incoming []string
		wantLen  int
	}{
		{"no overlap", []string{"a", "b"}, []string{"c", "d"}, 4},
		{"full overlap", []string{"a", "b"}, []string{"A", "B"}, 2},
		{"partial overlap", []string{"a", "b"}, []string{"B", "c"}, 3},
		{"empty existing", nil, []string{"a"}, 1},
		{"empty incoming", []string{"a"}, nil, 1},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := mergeAliases(tt.existing, tt.incoming)
			if len(got) != tt.wantLen {
				t.Errorf("mergeAliases(%v, %v) len = %d, want %d; got %v",
					tt.existing, tt.incoming, len(got), tt.wantLen, got)
			}
		})
	}
}

func TestFindMatchingNote(t *testing.T) {
	existing := []ExistingNote{
		{ID: uuid.New(), Title: "Collibra", Body: "data governance platform"},
		{ID: uuid.New(), Title: "Leonard Platzer", Body: "PM"},
		{ID: uuid.New(), Title: "Context Engine", Body: "knowledge graph"},
	}

	tests := []struct {
		name       string
		entityType string
		wantMatch  bool
		wantTitle  string
	}{
		{"Collibra", "System", true, "Collibra"},
		{"collibra", "System", true, "Collibra"},
		{"COLLIBRA", "System", true, "Collibra"},
		{"Leonard Platzer", "Person", true, "Leonard Platzer"},
		{"L. Platzer", "Person", true, "Leonard Platzer"},
		{"Context Engine", "System", true, "Context Engine"},
		{"Something Totally New", "Concept", false, ""},
		{"Data Lineage", "Concept", false, ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			match, ok := findMatchingNote(tt.name, tt.entityType, existing)
			if ok != tt.wantMatch {
				t.Errorf("findMatchingNote(%q, %q) match=%v, want %v", tt.name, tt.entityType, ok, tt.wantMatch)
			}
			if ok && match.Title != tt.wantTitle {
				t.Errorf("findMatchingNote(%q, %q) matched %q, want %q", tt.name, tt.entityType, match.Title, tt.wantTitle)
			}
		})
	}
}

func TestExtractOverlays_CreatesConcepts(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "Collibra is a data governance platform."

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "Data governance company", EntityType: "Organization", Domain: "enterprise"},
			{Name: "Data Governance", Definition: "Practice of managing data", EntityType: "Concept", Domain: "enterprise"},
		},
	}}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	tenant := uuid.New()
	project := uuid.New()
	noteID := uuid.New()

	result, err := runner.ExtractOverlays(context.Background(), tenant, project, noteID)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if result.NotesCreated != 2 {
		t.Errorf("NotesCreated = %d, want 2", result.NotesCreated)
	}
	if len(result.NoteIDs) != 2 {
		t.Errorf("NoteIDs len = %d, want 2", len(result.NoteIDs))
	}
	if len(store.createdInputs) != 2 {
		t.Fatalf("store.Create called %d times, want 2", len(store.createdInputs))
	}
	if store.createdInputs[0].Title != "Collibra" {
		t.Errorf("first created title = %q, want %q", store.createdInputs[0].Title, "Collibra")
	}
	if store.createdInputs[0].Type != overlayNoteType {
		t.Errorf("created type = %q, want %q", store.createdInputs[0].Type, overlayNoteType)
	}
}

func TestExtractOverlays_MergesExisting(t *testing.T) {
	existingID := uuid.New()
	store := newMockStore()
	store.getNoteBody = "Collibra builds data governance software."
	store.conceptNotes = []ExistingNote{
		{ID: existingID, Title: "Collibra", Body: "short", Aliases: []string{"CLB"}, EntityType: "Organization"},
	}

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "A data governance company that provides a cloud-native platform", EntityType: "Organization", Aliases: extract.FlexStrings{"Collibra Inc"}},
		},
	}}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	result, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if result.NotesCreated != 1 {
		t.Errorf("NotesCreated = %d, want 1", result.NotesCreated)
	}
	if len(store.updatedInputs) != 1 {
		t.Fatalf("store.Update called %d times, want 1", len(store.updatedInputs))
	}
	upd := store.updatedInputs[0]
	if upd.noteID != existingID {
		t.Errorf("updated note ID = %v, want %v", upd.noteID, existingID)
	}
	if len(upd.input.Aliases) != 2 {
		t.Errorf("merged aliases len = %d, want 2 (CLB + Collibra Inc)", len(upd.input.Aliases))
	}
	if upd.input.Body != "A data governance company that provides a cloud-native platform" {
		t.Errorf("body should use longer definition, got %q", upd.input.Body)
	}
}

func TestExtractOverlays_CreatesEdges(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "Collibra provides Data Governance."

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "Company", EntityType: "Organization"},
			{Name: "Data Governance", Definition: "Practice", EntityType: "Concept"},
		},
		Edges: []extract.ExtractedEdge{
			{From: "Collibra", To: "Data Governance", Type: "provides"},
		},
	}}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	_, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	edgeLinks := 0
	for _, l := range store.links {
		if l.relType == "ce:provides" {
			edgeLinks++
		}
	}
	if edgeLinks != 1 {
		t.Errorf("expected 1 ce:provides edge link, got %d (total links: %d)", edgeLinks, len(store.links))
	}
}

func TestExtractOverlays_ExtractorError(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "some text"

	ext := &mockExtractor{err: errors.New("API rate limit")}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	_, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if err.Error() != "API rate limit" {
		t.Errorf("error = %q, want %q", err.Error(), "API rate limit")
	}
}

func TestExtractOverlays_NoteNotFound(t *testing.T) {
	store := newMockStore()
	store.getErr = ErrNoteNotFound

	ext := &mockExtractor{}
	runner := NewRunnerWithExtractor(store, ext, testLogger())
	_, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if !errors.Is(err, ErrNoteNotFound) {
		t.Errorf("expected ErrNoteNotFound, got %v", err)
	}
}

func TestExtractOverlays_ConcurrentSameProject(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "test body"

	var callOrder []int
	var orderMu sync.Mutex

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Test", Definition: "test def", EntityType: "Concept"},
		},
	}}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	project := uuid.New()
	tenant := uuid.New()

	var wg sync.WaitGroup
	wg.Add(2)

	for i := 0; i < 2; i++ {
		go func(idx int) {
			defer wg.Done()
			runner.ExtractOverlays(context.Background(), tenant, project, uuid.New())
			orderMu.Lock()
			callOrder = append(callOrder, idx)
			orderMu.Unlock()
		}(i)
	}

	wg.Wait()

	if len(callOrder) != 2 {
		t.Errorf("expected 2 completions, got %d", len(callOrder))
	}
}

func TestExtractOverlays_LinksConceptToSource(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "Collibra does things"
	noteID := uuid.New()

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "Company", EntityType: "Organization"},
		},
	}}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	tenant := uuid.New()
	project := uuid.New()
	_, err := runner.ExtractOverlays(context.Background(), tenant, project, noteID)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	found := false
	for _, l := range store.links {
		if l.toID == noteID && l.relType == extractedFromRel {
			found = true
			break
		}
	}
	if !found {
		t.Error("expected an extractedFrom link to the source note")
	}
}
