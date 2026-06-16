package overlay

import (
	"context"
	"errors"

	"github.com/google/uuid"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
)

// StoreAdapter wraps an api.NoteStore to satisfy overlay.NoteStore.
type StoreAdapter struct {
	Inner api.NoteStore
}

func (a *StoreAdapter) Get(ctx context.Context, tenantID, noteID uuid.UUID) (Note, error) {
	n, err := a.Inner.Get(ctx, tenantID, noteID)
	if err != nil {
		if errors.Is(err, api.ErrNoteNotFound) {
			return Note{}, ErrNoteNotFound
		}
		return Note{}, err
	}
	return Note{ID: n.ID, Body: n.Body}, nil
}

func (a *StoreAdapter) Create(ctx context.Context, tenantID uuid.UUID, in NoteInput) (Note, error) {
	n, err := a.Inner.Create(ctx, tenantID, api.NoteInput{
		ProjectID:   in.ProjectID,
		Type:        in.Type,
		Title:       in.Title,
		Body:        in.Body,
		Aliases:     in.Aliases,
		Frontmatter: in.Frontmatter,
		AuthorType:  in.AuthorType,
		AuthorID:    in.AuthorID,
	})
	if err != nil {
		return Note{}, err
	}
	return Note{ID: n.ID, Body: n.Body}, nil
}

func (a *StoreAdapter) Update(ctx context.Context, tenantID, noteID uuid.UUID, in NoteInput) (Note, error) {
	n, err := a.Inner.Update(ctx, tenantID, noteID, api.NoteInput{
		ProjectID:   in.ProjectID,
		Type:        in.Type,
		Title:       in.Title,
		Body:        in.Body,
		Aliases:     in.Aliases,
		Frontmatter: in.Frontmatter,
		AuthorType:  in.AuthorType,
		AuthorID:    in.AuthorID,
	})
	if err != nil {
		return Note{}, err
	}
	return Note{ID: n.ID, Body: n.Body}, nil
}

func (a *StoreAdapter) Delete(ctx context.Context, tenantID, noteID uuid.UUID) error {
	return a.Inner.Delete(ctx, tenantID, noteID)
}

func (a *StoreAdapter) Link(ctx context.Context, tenantID, fromID, toID uuid.UUID, relType string) (Edge, error) {
	e, err := a.Inner.Link(ctx, tenantID, fromID, toID, relType)
	if err != nil {
		return Edge{}, err
	}
	return Edge{ID: e.ID}, nil
}

func (a *StoreAdapter) LinkBatch(ctx context.Context, projectID uuid.UUID, fromIDs, toIDs []uuid.UUID, relType string) (int, error) {
	return a.Inner.LinkBatch(ctx, projectID, fromIDs, toIDs, relType)
}

func (a *StoreAdapter) ListConceptNotes(ctx context.Context, tenantID, projectID uuid.UUID) ([]ExistingNote, error) {
	const pageSize = 500
	var out []ExistingNote
	offset := 0
	for {
		notes, err := a.Inner.ListByProject(ctx, tenantID, projectID, api.NoteFilter{
			Type:   api.ConceptNoteType,
			Limit:  pageSize,
			Offset: offset,
		})
		if err != nil {
			return nil, err
		}
		for _, n := range notes {
			et, _ := n.Frontmatter["entityType"].(string)
			out = append(out, ExistingNote{
				ID:         n.ID,
				Title:      n.Title,
				Body:       n.Body,
				Aliases:    n.Aliases,
				EntityType: et,
			})
		}
		if len(notes) < pageSize {
			break
		}
		offset += pageSize
	}
	return out, nil
}

// EmbeddingStoreAdapter wraps a db.NoteStore to satisfy overlay.EmbeddingStore.
type EmbeddingStoreAdapter struct {
	Inner EmbeddingDB
}

// EmbeddingDB is the subset of db.NoteStore methods needed for embeddings.
type EmbeddingDB interface {
	UpdateEmbeddingsBatch(ctx context.Context, noteIDs []uuid.UUID, embeddings [][]float32) error
	FindSimilarByNoteID(ctx context.Context, tenantID, projectID, noteID uuid.UUID, threshold float64, limit int) ([]db.SimilarNote, error)
}

func (a *EmbeddingStoreAdapter) UpdateEmbeddingsBatch(ctx context.Context, noteIDs []uuid.UUID, embeddings [][]float32) error {
	return a.Inner.UpdateEmbeddingsBatch(ctx, noteIDs, embeddings)
}

func (a *EmbeddingStoreAdapter) FindSimilarByNoteID(ctx context.Context, tenantID, projectID, noteID uuid.UUID, threshold float64, limit int) ([]SimilarNote, error) {
	results, err := a.Inner.FindSimilarByNoteID(ctx, tenantID, projectID, noteID, threshold, limit)
	if err != nil {
		return nil, err
	}
	out := make([]SimilarNote, len(results))
	for i, r := range results {
		out[i] = SimilarNote{
			ID:         r.ID,
			Title:      r.Title,
			Similarity: r.Similarity,
		}
	}
	return out, nil
}
