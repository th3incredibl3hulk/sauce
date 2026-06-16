package db

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/collibra/finch/internal/api"
)

const edgesByFromNoteQ = `
	SELECT e.id, e.project_id, e.from_note, e.to_note, e.rel_type, e.created_at
	FROM edges e
	WHERE e.from_note = $1
	  AND e.rel_type = 'ce:references'
	ORDER BY e.created_at ASC
	LIMIT 500
`

// Compile-time guard: if api.MaxReferenceResults changes, this assignment will fail.
const _ = uint(500 - api.MaxReferenceResults)
const _ = uint(api.MaxReferenceResults - 500)

// ListReferencesFrom returns outbound edges from noteID iff the note's
// project belongs to tenantID. Server-side hard cap of api.MaxReferenceResults.
//
// Two-step: first verify the note is visible to the tenant (so we can return
// ErrNoteNotFound); then read its outbound edges. The race window between
// the two queries is acceptable for v1.
func (s *NoteStore) ListReferencesFrom(ctx context.Context, tenantID, noteID uuid.UUID) ([]api.Edge, error) {
	const visibleQ = `
		SELECT 1
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.id = $1 AND p.tenant_id = $2
	`
	var dummy int
	if err := s.pool.QueryRow(ctx, visibleQ, noteID, tenantID).Scan(&dummy); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, api.ErrNoteNotFound
		}
		return nil, err
	}

	rows, err := s.pool.Query(ctx, edgesByFromNoteQ, noteID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []api.Edge{}
	for rows.Next() {
		var (
			id        uuid.UUID
			projectID uuid.UUID
			fromNote  uuid.UUID
			toNote    uuid.UUID
			relType   string
			createdAt time.Time
		)
		if err := rows.Scan(&id, &projectID, &fromNote, &toNote, &relType, &createdAt); err != nil {
			return nil, err
		}
		out = append(out, api.NewEdgeRow(id, projectID, fromNote, toNote, relType, createdAt))
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// ListEdgesByProject returns all edges in a project, scoped by tenant.
func (s *NoteStore) ListEdgesByProject(ctx context.Context, tenantID, projectID uuid.UUID) ([]api.Edge, error) {
	const q = `
		SELECT e.id, e.project_id, e.from_note, e.to_note, e.rel_type, e.created_at
		FROM edges e
		JOIN projects p ON p.id = e.project_id
		WHERE e.project_id = $1 AND p.tenant_id = $2
		ORDER BY e.created_at ASC
		LIMIT 2000
	`
	rows, err := s.pool.Query(ctx, q, projectID, tenantID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []api.Edge{}
	for rows.Next() {
		var (
			id        uuid.UUID
			pid       uuid.UUID
			fromNote  uuid.UUID
			toNote    uuid.UUID
			relType   string
			createdAt time.Time
		)
		if err := rows.Scan(&id, &pid, &fromNote, &toNote, &relType, &createdAt); err != nil {
			return nil, err
		}
		out = append(out, api.NewEdgeRow(id, pid, fromNote, toNote, relType, createdAt))
	}
	return out, rows.Err()
}

// ListReferencesFromInProject returns outbound edges from noteID iff the note
// belongs to projectID within tenantID. Returns ErrNoteNotFound if the note
// exists in the tenant but not in the given project — defense-in-depth for the
// MCP path which is scoped by both tenant and project.
func (s *NoteStore) ListReferencesFromInProject(ctx context.Context, tenantID, projectID, fromNoteID uuid.UUID) ([]api.Edge, error) {
	const visibleQ = `
		SELECT 1
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.id = $1 AND p.tenant_id = $2 AND n.project_id = $3
	`
	var dummy int
	if err := s.pool.QueryRow(ctx, visibleQ, fromNoteID, tenantID, projectID).Scan(&dummy); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, api.ErrNoteNotFound
		}
		return nil, err
	}

	rows, err := s.pool.Query(ctx, edgesByFromNoteQ, fromNoteID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []api.Edge{}
	for rows.Next() {
		var (
			id         uuid.UUID
			edgeProjID uuid.UUID
			fromNote   uuid.UUID
			toNote     uuid.UUID
			relType    string
			createdAt  time.Time
		)
		if err := rows.Scan(&id, &edgeProjID, &fromNote, &toNote, &relType, &createdAt); err != nil {
			return nil, err
		}
		out = append(out, api.NewEdgeRow(id, edgeProjID, fromNote, toNote, relType, createdAt))
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}
