package db

import (
	"context"
	"fmt"
	"strings"

	"github.com/google/uuid"
)

// SimilarNote is a concept note found via hybrid vector+keyword search.
type SimilarNote struct {
	ID         uuid.UUID
	Title      string
	Similarity float64
}

// pgvectorString formats a float32 slice as a pgvector literal.
func pgvectorString(vec []float32) string {
	parts := make([]string, len(vec))
	for i, v := range vec {
		parts[i] = fmt.Sprintf("%f", v)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// UpdateEmbedding stores a vector embedding for a note.
func (s *NoteStore) UpdateEmbedding(ctx context.Context, noteID uuid.UUID, embedding []float32) error {
	vecStr := pgvectorString(embedding)
	_, err := s.pool.Exec(ctx,
		`UPDATE notes SET embedding = $1 WHERE id = $2`,
		vecStr, noteID,
	)
	return err
}

// UpdateEmbeddingsBatch stores vector embeddings for multiple notes in a
// single round-trip using unnest-based batch UPDATE.
func (s *NoteStore) UpdateEmbeddingsBatch(ctx context.Context, noteIDs []uuid.UUID, embeddings [][]float32) error {
	if len(noteIDs) != len(embeddings) {
		return fmt.Errorf("noteIDs and embeddings length mismatch: %d vs %d", len(noteIDs), len(embeddings))
	}
	if len(noteIDs) == 0 {
		return nil
	}
	ids := make([]string, len(noteIDs))
	vecs := make([]string, len(embeddings))
	for i := range noteIDs {
		ids[i] = noteIDs[i].String()
		vecs[i] = pgvectorString(embeddings[i])
	}
	q := `
		UPDATE notes SET embedding = data.vec::vector
		FROM unnest($1::uuid[], $2::text[]) AS data(id, vec)
		WHERE notes.id = data.id
	`
	_, err := s.pool.Exec(ctx, q, ids, vecs)
	return err
}

// FindSimilarByNoteID runs a hybrid search combining pgvector ANN cosine
// similarity with BM25 full-text matching. The source note's title+body
// is used as the keyword query, and its stored embedding drives the vector
// arm. Results are ranked by a weighted combination of both signals.
// Entirely in Postgres — no application-side vectors.
func (s *NoteStore) FindSimilarByNoteID(ctx context.Context, tenantID, projectID, noteID uuid.UUID, threshold float64, limit int) ([]SimilarNote, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, fmt.Errorf("begin tx: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()

	// IVFFlat default probes=1 gives poor recall with lists=100.
	if _, err := tx.Exec(ctx, "SET LOCAL ivfflat.probes = 10"); err != nil {
		return nil, fmt.Errorf("set ivfflat.probes: %w", err)
	}

	q := `
		WITH source AS (
			SELECT n.title, n.body, n.embedding
			FROM notes n
			JOIN projects p ON p.id = n.project_id
			WHERE n.id = $1
			  AND p.tenant_id = $2
			LIMIT 1
		),
		vector_matches AS (
			SELECT n.id, n.title,
			       1 - (n.embedding <=> source.embedding) AS vec_score
			FROM notes n
			JOIN projects p ON p.id = n.project_id
			CROSS JOIN source
			WHERE p.tenant_id = $2
			  AND n.project_id = $3
			  AND n.type = 'ce:ConceptNote'
			  AND n.embedding IS NOT NULL
			  AND n.id != $1
			  AND 1 - (n.embedding <=> source.embedding) > $4
			ORDER BY vec_score DESC
			LIMIT 50
		),
		keyword_matches AS (
			SELECT n.id, n.title,
			       ts_rank_cd(to_tsvector('english', n.title || ' ' || n.body),
			                  websearch_to_tsquery('english', source.title)) AS bm25_score
			FROM notes n
			JOIN projects p ON p.id = n.project_id
			CROSS JOIN source
			WHERE p.tenant_id = $2
			  AND n.project_id = $3
			  AND n.type = 'ce:ConceptNote'
			  AND n.id != $1
			  AND to_tsvector('english', n.title || ' ' || n.body)
			      @@ websearch_to_tsquery('english', source.title)
			LIMIT 50
		)
		SELECT COALESCE(v.id, k.id) AS id,
		       COALESCE(v.title, k.title) AS title,
		       COALESCE(v.vec_score, 0) * 0.7 + COALESCE(k.bm25_score, 0) * 0.3 AS score
		FROM vector_matches v
		FULL OUTER JOIN keyword_matches k ON v.id = k.id
		ORDER BY score DESC
		LIMIT $5
	`
	rows, err := tx.Query(ctx, q, noteID, tenantID, projectID, threshold, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var results []SimilarNote
	for rows.Next() {
		var r SimilarNote
		if err := rows.Scan(&r.ID, &r.Title, &r.Similarity); err != nil {
			return nil, err
		}
		results = append(results, r)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return results, tx.Commit(ctx)
}
