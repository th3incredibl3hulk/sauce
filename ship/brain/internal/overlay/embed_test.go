package overlay

import (
	"context"
	"testing"

	"github.com/collibra/distill/extract"
	"github.com/google/uuid"
)

// --- embed mocks ---

type mockEmbedClient struct {
	calls   int
	texts   [][]string
	vectors [][]float32
	err     error
	healthy bool
}

func (m *mockEmbedClient) EmbedBatch(_ context.Context, texts []string) ([][]float32, error) {
	m.calls++
	m.texts = append(m.texts, texts)
	if m.err != nil {
		return nil, m.err
	}
	result := make([][]float32, len(texts))
	for i := range texts {
		if i < len(m.vectors) {
			result[i] = m.vectors[i]
		} else {
			result[i] = make([]float32, 384)
		}
	}
	return result, nil
}

func (m *mockEmbedClient) Healthy(_ context.Context) bool {
	return m.healthy
}

type mockEmbedStore struct {
	storedIDs     []uuid.UUID
	storedVecs    [][]float32
	similarCalls  int
	similarResult []SimilarNote
	storeErr      error
	findErr       error
}

func (m *mockEmbedStore) UpdateEmbeddingsBatch(_ context.Context, noteIDs []uuid.UUID, embeddings [][]float32) error {
	if m.storeErr != nil {
		return m.storeErr
	}
	m.storedIDs = append(m.storedIDs, noteIDs...)
	m.storedVecs = append(m.storedVecs, embeddings...)
	return nil
}

func (m *mockEmbedStore) FindSimilarByNoteID(_ context.Context, _, _, _ uuid.UUID, _ float64, _ int) ([]SimilarNote, error) {
	m.similarCalls++
	if m.findErr != nil {
		return nil, m.findErr
	}
	return m.similarResult, nil
}

// --- tests ---

func TestEmbedAndDiscover_NoEmbedder_SkipsEmbedding(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "test body"

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "Company", EntityType: "Organization"},
		},
	}}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	// No embedder — concepts are created but no embedding edges.
	// In production, the server refuses to start without the sidecar.

	result, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if result.NotesCreated != 1 {
		t.Errorf("NotesCreated = %d, want 1", result.NotesCreated)
	}
	// No relatedTo edges since no embedder
	for _, l := range store.links {
		if l.relType == "ce:relatedTo" {
			t.Error("should not create relatedTo edges without embedder")
		}
	}
}

func TestEmbedAndDiscover_EmbedsConcepts(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "Collibra provides Data Governance solutions."

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "Company", EntityType: "Organization"},
			{Name: "Data Governance", Definition: "Practice", EntityType: "Concept"},
		},
	}}

	embedClient := &mockEmbedClient{healthy: true}
	embedStore := &mockEmbedStore{}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	runner.SetEmbedder(embedClient, embedStore)

	_, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	if embedClient.calls != 1 {
		t.Errorf("embed calls = %d, want 1 (single batch)", embedClient.calls)
	}
	if len(embedStore.storedIDs) != 2 {
		t.Errorf("stored embeddings = %d, want 2", len(embedStore.storedIDs))
	}
}

func TestEmbedAndDiscover_CreatesRelatedToEdges(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "Collibra provides Data Governance."

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Collibra", Definition: "Company", EntityType: "Organization"},
			{Name: "Data Governance", Definition: "Practice", EntityType: "Concept"},
		},
	}}

	similarTarget := uuid.New()
	embedClient := &mockEmbedClient{healthy: true}
	embedStore := &mockEmbedStore{
		similarResult: []SimilarNote{
			{ID: similarTarget, Title: "Existing Concept", Similarity: 0.85},
		},
	}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	runner.SetEmbedder(embedClient, embedStore)

	_, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	relatedToEdges := 0
	for _, l := range store.links {
		if l.relType == "ce:relatedTo" && l.toID == similarTarget {
			relatedToEdges++
		}
	}
	if relatedToEdges == 0 {
		t.Error("expected at least one ce:relatedTo edge to the similar concept")
	}
	// Should have called FindSimilarByNoteID for each concept
	if embedStore.similarCalls != 2 {
		t.Errorf("FindSimilarByNoteID calls = %d, want 2 (one per concept)", embedStore.similarCalls)
	}
}

func TestEmbedAndDiscover_BatchPath(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "doc content"

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Table A", Definition: "A table", EntityType: "Table"},
		},
	}}

	embedClient := &mockEmbedClient{healthy: true}
	embedStore := &mockEmbedStore{}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	runner.SetEmbedder(embedClient, embedStore)

	noteIDs := []uuid.UUID{uuid.New(), uuid.New()}
	result, err := runner.ExtractOverlaysBatch(context.Background(), uuid.New(), uuid.New(), noteIDs)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if result.NotesCreated == 0 {
		t.Error("expected at least one concept created")
	}
	if embedClient.calls == 0 {
		t.Error("expected embed calls for batch path")
	}
	if len(embedStore.storedIDs) == 0 {
		t.Error("expected stored embeddings for batch path")
	}
}

func TestEmbedAndDiscover_EmbedErrorDoesNotBreakExtraction(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "test body"

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Concept A", Definition: "A thing", EntityType: "Concept"},
		},
		Edges: []extract.ExtractedEdge{},
	}}

	embedClient := &mockEmbedClient{
		healthy: true,
		err:     context.DeadlineExceeded,
	}
	embedStore := &mockEmbedStore{}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	runner.SetEmbedder(embedClient, embedStore)

	result, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("extraction should succeed even when embed fails: %v", err)
	}
	if result.NotesCreated != 1 {
		t.Errorf("NotesCreated = %d, want 1 (concepts should still be created)", result.NotesCreated)
	}
}

func TestEmbedAndDiscover_StoreErrorDoesNotBreakExtraction(t *testing.T) {
	store := newMockStore()
	store.getNoteBody = "test body"

	ext := &mockExtractor{result: &extract.ExtractionResult{
		Concepts: []extract.Concept{
			{Name: "Concept B", Definition: "Another thing", EntityType: "Concept"},
		},
	}}

	embedClient := &mockEmbedClient{healthy: true}
	embedStore := &mockEmbedStore{
		storeErr: context.DeadlineExceeded,
	}

	runner := NewRunnerWithExtractor(store, ext, testLogger())
	runner.SetEmbedder(embedClient, embedStore)

	result, err := runner.ExtractOverlays(context.Background(), uuid.New(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("extraction should succeed even when embed store fails: %v", err)
	}
	if result.NotesCreated != 1 {
		t.Errorf("NotesCreated = %d, want 1", result.NotesCreated)
	}
}
