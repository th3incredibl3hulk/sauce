package db

import (
	"context"
	"errors"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
)

// pgForeignKeyViolation is the SQLSTATE for a foreign key violation.
const pgForeignKeyViolation = "23503"

// NoteStore is the Postgres-backed implementation of api.NoteStore. The
// notes table has NO tenant_id column — every method joins through
// projects.tenant_id to enforce isolation.
type NoteStore struct {
	pool *pgxpool.Pool
}

// NewNoteStore returns a NoteStore backed by the given pgxpool.Pool.
func NewNoteStore(pool *pgxpool.Pool) *NoteStore {
	return &NoteStore{pool: pool}
}

// Compile-time assertion: *NoteStore satisfies api.NoteStore.
var _ api.NoteStore = (*NoteStore)(nil)

// pgUniqueViolation is the SQLSTATE for a unique constraint violation.
const pgUniqueViolation = "23505"

// scanNote scans a row in the canonical column order used throughout this
// file: (id, tenant_id, project_id, type, title, body, frontmatter, aliases,
// author_type, author_id, version, created_at, updated_at).
//
// author_id is nullable in the schema; we scan into a *string so SQL NULL
// round-trips as a nil pointer through the api layer.
type noteRowScanner interface {
	Scan(dest ...any) error
}

func scanNote(row noteRowScanner) (api.Note, error) {
	var (
		id          uuid.UUID
		tid         uuid.UUID
		pid         uuid.UUID
		nType       string
		title       string
		body        string
		frontmatter map[string]any
		aliases     []string
		authorType  string
		authorID    *string
		version     int64
		createdAt   time.Time
		updatedAt   time.Time
	)
	if err := row.Scan(&id, &tid, &pid, &nType, &title, &body, &frontmatter, &aliases, &authorType, &authorID, &version, &createdAt, &updatedAt); err != nil {
		return api.Note{}, err
	}
	if frontmatter == nil {
		frontmatter = map[string]any{}
	}
	if aliases == nil {
		aliases = []string{}
	}
	return api.NewNoteRow(id, tid, pid, nType, title, body, frontmatter, aliases, createdAt, updatedAt, authorType, authorID, version), nil
}

// ProjectExistsForTenant returns true iff a project with projectID exists and
// belongs to tenantID. Used by listNotes to prevent the empty-list oracle.
func (s *NoteStore) ProjectExistsForTenant(ctx context.Context, tenantID, projectID uuid.UUID) (bool, error) {
	const q = `SELECT 1 FROM projects WHERE id = $1 AND tenant_id = $2 LIMIT 1`
	var dummy int
	err := s.pool.QueryRow(ctx, q, projectID, tenantID).Scan(&dummy)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return false, nil
		}
		return false, err
	}
	return true, nil
}

// listByProjectHardCap is the maximum number of rows ListByProject will ever
// return regardless of the caller's NoteFilter.Limit. Sourced from sauce-73q
// (cursor pagination is the future fix for callers that need more).
const listByProjectHardCap = 500

// ListByProject returns notes for projectID iff that project belongs to
// tenantID. Filter args narrow by type and/or alias (alias membership). Sorts
// deterministically by created_at DESC.
//
// f.Limit clamps to listByProjectHardCap (500) when zero or out of range.
// f.Offset is clamped at zero. Cursor pagination is sauce-73q.
func (s *NoteStore) ListByProject(ctx context.Context, tenantID, projectID uuid.UUID, f api.NoteFilter) ([]api.Note, error) {
	limit := f.Limit
	if limit <= 0 || limit > listByProjectHardCap {
		limit = listByProjectHardCap
	}
	offset := f.Offset
	if offset < 0 {
		offset = 0
	}
	const q = `
		SELECT n.id, p.tenant_id, n.project_id, n.type, n.title, n.body,
		       n.frontmatter, n.aliases, n.author_type, n.author_id,
		       n.version, n.created_at, n.updated_at
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.project_id = $1
		  AND p.tenant_id = $2
		  AND ($3::text = '' OR n.type = $3)
		  AND ($4::text = '' OR $4 = ANY(n.aliases))
		ORDER BY n.created_at DESC
		-- id DESC tiebreaker omitted: idx_notes_project_created covers only
		-- (project_id, created_at DESC). Adding id to the ORDER BY forces a
		-- post-index sort. Track: sauce-73q (add id to the index and re-add tiebreaker).
		LIMIT $5 OFFSET $6
	`
	rows, err := s.pool.Query(ctx, q, projectID, tenantID, f.Type, f.Alias, limit, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []api.Note{}
	for rows.Next() {
		n, err := scanNote(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, n)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// Create inserts a new note iff in.ProjectID belongs to tenantID. Returns
// api.ErrNoteNotFound when the project is missing or cross-tenant (so
// foreign-tenant project ids cannot be probed).
func (s *NoteStore) Create(ctx context.Context, tenantID uuid.UUID, in api.NoteInput) (api.Note, error) {
	// First verify the project belongs to this tenant. Done inline as a CTE
	// so the insert is gated by the tenancy check in a single round-trip.
	const q = `
		WITH ok AS (
			SELECT id FROM projects WHERE id = $1 AND tenant_id = $2
		)
		INSERT INTO notes (project_id, type, title, body, frontmatter, aliases, author_type, author_id)
		SELECT $1, COALESCE(NULLIF($3, ''), 'ce:Note'), $4, $5,
		       COALESCE($6::jsonb, '{}'::jsonb), COALESCE($7::text[], '{}'::text[]),
		       COALESCE(NULLIF($8, ''), 'ce:HumanAuthor'), NULLIF($9, '')
		FROM ok
		RETURNING id, $2::uuid, project_id, type, title, body, frontmatter, aliases,
		          author_type, author_id, version, created_at, updated_at
	`
	// COALESCE/NULLIF pattern: author_type defaults to 'ce:HumanAuthor' on empty input;
	// author_id '' → NULL (sentinel pattern matching the type field).
	frontmatter := in.Frontmatter
	if frontmatter == nil {
		frontmatter = map[string]any{}
	}
	aliases := in.Aliases
	if aliases == nil {
		aliases = []string{}
	}
	// author_id is *string in NoteInput so callers can express "no id" as
	// nil. The SQL uses NULLIF($9, '') to convert empty string -> NULL,
	// which means we can flatten nil to "" without losing information.
	var authorID string
	if in.AuthorID != nil {
		authorID = *in.AuthorID
	}
	row := s.pool.QueryRow(ctx, q, in.ProjectID, tenantID, in.Type, in.Title, in.Body, frontmatter, aliases, in.AuthorType, authorID)
	n, err := scanNote(row)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Note{}, api.ErrNoteNotFound
		}
		return api.Note{}, err
	}
	return n, nil
}

// Get returns the note with id=noteID iff its project belongs to tenantID.
func (s *NoteStore) Get(ctx context.Context, tenantID, noteID uuid.UUID) (api.Note, error) {
	const q = `
		SELECT n.id, p.tenant_id, n.project_id, n.type, n.title, n.body,
		       n.frontmatter, n.aliases, n.author_type, n.author_id,
		       n.version, n.created_at, n.updated_at
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.id = $1 AND p.tenant_id = $2
	`
	row := s.pool.QueryRow(ctx, q, noteID, tenantID)
	n, err := scanNote(row)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Note{}, api.ErrNoteNotFound
		}
		return api.Note{}, err
	}
	return n, nil
}

// GetInProject returns the note with id=noteID iff it belongs to projectID
// within tenantID. Returns ErrNoteNotFound if the note exists in the tenant
// but not in the given project — defense-in-depth for the MCP path which
// is scoped by both tenant and project.
func (s *NoteStore) GetInProject(ctx context.Context, tenantID, projectID, noteID uuid.UUID) (api.Note, error) {
	const q = `
		SELECT n.id, p.tenant_id, n.project_id, n.type, n.title, n.body,
		       n.frontmatter, n.aliases, n.author_type, n.author_id,
		       n.version, n.created_at, n.updated_at
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.id = $1 AND p.tenant_id = $2 AND n.project_id = $3
	`
	row := s.pool.QueryRow(ctx, q, noteID, tenantID, projectID)
	n, err := scanNote(row)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Note{}, api.ErrNoteNotFound
		}
		return api.Note{}, err
	}
	return n, nil
}

// Update fully replaces the note's mutable columns (PUT semantics — no
// COALESCE guards). The handler is responsible for validation; callers must
// supply valid non-empty type, non-nil frontmatter map, and non-nil aliases
// slice before calling. Tenant-scoped via JOIN.
//
// When in.Version is non-zero, Update first checks the stored version in a
// transaction. If the note does not exist, ErrNoteNotFound is returned. If the
// stored version does not match in.Version, ErrVersionConflict is returned and
// the row is left unchanged. When in.Version is zero, no version check is
// performed (backward-compatible / wildcard path).
func (s *NoteStore) Update(ctx context.Context, tenantID, noteID uuid.UUID, in api.NoteInput) (api.Note, error) {
	fm := in.Frontmatter
	if fm == nil {
		fm = map[string]any{}
	}
	aliases := in.Aliases
	if aliases == nil {
		aliases = []string{}
	}

	// When in.Version == 0 skip the transaction overhead — use a direct UPDATE.
	if in.Version == 0 {
		const q = `
			UPDATE notes n
			SET type = $3,
			    title = $4,
			    body = $5,
			    frontmatter = $6::jsonb,
			    aliases = $7::text[],
			    version = version + 1,
			    updated_at = now()
			FROM projects p
			WHERE n.id = $1 AND p.id = n.project_id AND p.tenant_id = $2
			RETURNING n.id, p.tenant_id, n.project_id, n.type, n.title, n.body,
			          n.frontmatter, n.aliases, n.author_type, n.author_id,
			          n.version, n.created_at, n.updated_at
		`
		row := s.pool.QueryRow(ctx, q, noteID, tenantID, in.Type, in.Title, in.Body, fm, aliases)
		n, err := scanNote(row)
		if err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return api.Note{}, api.ErrNoteNotFound
			}
			return api.Note{}, err
		}
		return n, nil
	}

	// Versioned path: wrap in a transaction to atomically check and update.
	// TODO(perf): two round-trips (SELECT FOR UPDATE + UPDATE); a single
	// CAS UPDATE WHERE version=$V would halve this. Benchmark before changing —
	// the per-row lock avoids dirty-read races under READ COMMITTED.
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return api.Note{}, err
	}
	defer func() {
		if rbErr := tx.Rollback(ctx); rbErr != nil && !errors.Is(rbErr, pgx.ErrTxClosed) {
			log.Printf("warn: notes Update rollback error: %v", rbErr)
		}
	}()

	// Step 1: check existence and current version. FOR UPDATE locks the notes
	// row so a concurrent versioned Update on the same note serializes behind
	// us — without the lock, two callers could both read version=N and both
	// pass the version check before either writes.
	const checkQ = `
		SELECT n.version
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.id = $1 AND p.tenant_id = $2
		FOR UPDATE OF n
	`
	var existingVersion int64
	if err := tx.QueryRow(ctx, checkQ, noteID, tenantID).Scan(&existingVersion); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Note{}, api.ErrNoteNotFound
		}
		return api.Note{}, err
	}
	if existingVersion != in.Version {
		return api.Note{}, api.ErrVersionConflict
	}

	// Step 2: apply the update.
	const updateQ = `
		UPDATE notes n
		SET type = $3,
		    title = $4,
		    body = $5,
		    frontmatter = $6::jsonb,
		    aliases = $7::text[],
		    version = version + 1,
		    updated_at = now()
		FROM projects p
		WHERE n.id = $1 AND p.id = n.project_id AND p.tenant_id = $2
		RETURNING n.id, p.tenant_id, n.project_id, n.type, n.title, n.body,
		          n.frontmatter, n.aliases, n.author_type, n.author_id,
		          n.version, n.created_at, n.updated_at
	`
	row := tx.QueryRow(ctx, updateQ, noteID, tenantID, in.Type, in.Title, in.Body, fm, aliases)
	n, err := scanNote(row)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Note{}, api.ErrNoteNotFound
		}
		return api.Note{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return api.Note{}, err
	}
	return n, nil
}

// Delete removes the note iff it belongs to tenantID's projects.
func (s *NoteStore) Delete(ctx context.Context, tenantID, noteID uuid.UUID) error {
	const q = `
		DELETE FROM notes
		WHERE id = $1
		  AND project_id IN (SELECT id FROM projects WHERE tenant_id = $2)
	`
	tag, err := s.pool.Exec(ctx, q, noteID, tenantID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return api.ErrNoteNotFound
	}
	return nil
}

// Link creates a (from, to, relType) edge iff BOTH notes belong to projects
// in tenantID AND both notes belong to the SAME project. Returns
// api.ErrEdgeAlreadyExists on UNIQUE conflict, api.ErrNoteNotFound when
// either note is missing or cross-tenant or cross-project.
func (s *NoteStore) Link(ctx context.Context, tenantID, fromID, toID uuid.UUID, relType string) (api.Edge, error) {
	// Defense-in-depth self-link guard (handler also blocks this).
	if fromID == toID {
		return api.Edge{}, api.ErrNoteSelfLink
	}
	// First confirm both notes exist within this tenant. We join through
	// projects.tenant_id and require both rows to be visible.
	const checkQ = `
		SELECT n.id, n.project_id
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE n.id = ANY($1::uuid[]) AND p.tenant_id = $2
	`
	rows, err := s.pool.Query(ctx, checkQ, []uuid.UUID{fromID, toID}, tenantID)
	if err != nil {
		return api.Edge{}, err
	}
	visible := map[uuid.UUID]uuid.UUID{}
	for rows.Next() {
		var nid, pid uuid.UUID
		if err := rows.Scan(&nid, &pid); err != nil {
			rows.Close()
			return api.Edge{}, err
		}
		visible[nid] = pid
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return api.Edge{}, err
	}
	fromProj, fromOK := visible[fromID]
	toProj, toOK := visible[toID]
	if !fromOK || !toOK {
		return api.Edge{}, api.ErrNoteNotFound
	}
	// Cross-project edges are disallowed: both notes must be in the same project.
	if fromProj != toProj {
		return api.Edge{}, api.ErrNoteNotFound
	}

	const insertQ = `
		INSERT INTO edges (project_id, from_note, to_note, rel_type)
		VALUES ($1, $2, $3, $4)
		RETURNING id, project_id, from_note, to_note, rel_type, created_at
	`
	var (
		id        uuid.UUID
		pid       uuid.UUID
		fn        uuid.UUID
		tn        uuid.UUID
		rt        string
		createdAt time.Time
	)
	err = s.pool.QueryRow(ctx, insertQ, fromProj, fromID, toID, relType).
		Scan(&id, &pid, &fn, &tn, &rt, &createdAt)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) {
			switch pgErr.Code {
			case pgUniqueViolation:
				return api.Edge{}, api.ErrEdgeAlreadyExists
			case pgForeignKeyViolation:
				return api.Edge{}, api.ErrNoteNotFound
			}
		}
		return api.Edge{}, err
	}
	return api.NewEdgeRow(id, pid, fn, tn, rt, createdAt), nil
}

// LinkBatch inserts multiple edges in a single round-trip using unnest.
// Duplicates (UNIQUE conflict) are silently skipped. Returns the number
// of edges actually inserted.
func (s *NoteStore) LinkBatch(ctx context.Context, projectID uuid.UUID, fromIDs, toIDs []uuid.UUID, relType string) (int, error) {
	if len(fromIDs) != len(toIDs) {
		return 0, errors.New("fromIDs and toIDs length mismatch")
	}
	if len(fromIDs) == 0 {
		return 0, nil
	}
	const q = `
		INSERT INTO edges (project_id, from_note, to_note, rel_type)
		SELECT $1, f, t, $4
		FROM unnest($2::uuid[], $3::uuid[]) AS data(f, t)
		WHERE f != t
		ON CONFLICT (from_note, to_note, rel_type) DO NOTHING
	`
	tag, err := s.pool.Exec(ctx, q, projectID, fromIDs, toIDs, relType)
	if err != nil {
		return 0, err
	}
	return int(tag.RowsAffected()), nil
}

// DeleteInProject deletes the note iff it belongs to projectID within
// tenantID. Defense-in-depth: the tenant gate is applied at the SQL layer
// even though the handler enforces it via ProjectExistsForTenant.
func (s *NoteStore) DeleteInProject(ctx context.Context, tenantID, projectID, noteID uuid.UUID) error {
	const q = `
		DELETE FROM notes
		WHERE id = $3
		  AND project_id = $2
		  AND project_id IN (SELECT id FROM projects WHERE tenant_id = $1)
	`
	tag, err := s.pool.Exec(ctx, q, tenantID, projectID, noteID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return api.ErrNoteNotFound
	}
	return nil
}

// LinkInProject inserts an edge from fromID to toID iff BOTH endpoints
// belong to projectID within tenantID. Self-link returns ErrNoteSelfLink.
// Cross-project endpoints return ErrNoteNotFound.
//
// The existence check and INSERT are wrapped in a transaction to eliminate the
// TOCTOU window between the COUNT check and the INSERT. Without a transaction,
// a concurrent DELETE of either note between the two statements could result
// in an FK violation or a dangling reference.
func (s *NoteStore) LinkInProject(ctx context.Context, tenantID, projectID, fromID, toID uuid.UUID, relType string) (api.Edge, error) {
	if fromID == toID {
		return api.Edge{}, api.ErrNoteSelfLink
	}
	if relType == "" {
		relType = api.RelReferences
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return api.Edge{}, err
	}
	defer func() {
		if rbErr := tx.Rollback(ctx); rbErr != nil && !errors.Is(rbErr, pgx.ErrTxClosed) {
			log.Printf("warn: notes LinkInProject rollback error: %v", rbErr)
		}
	}()

	const checkQ = `
		SELECT COUNT(*)
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		WHERE p.tenant_id = $1
		  AND n.project_id = $2
		  AND n.id = ANY($3::uuid[])
	`
	var count int
	if err := tx.QueryRow(ctx, checkQ, tenantID, projectID, []uuid.UUID{fromID, toID}).Scan(&count); err != nil {
		return api.Edge{}, err
	}
	if count < 2 {
		return api.Edge{}, api.ErrNoteNotFound
	}

	const insertQ = `
		INSERT INTO edges (project_id, from_note, to_note, rel_type)
		VALUES ($1, $2, $3, $4)
		RETURNING id, project_id, from_note, to_note, rel_type, created_at
	`
	var (
		id        uuid.UUID
		pid       uuid.UUID
		fn        uuid.UUID
		tn        uuid.UUID
		rt        string
		createdAt time.Time
	)
	err = tx.QueryRow(ctx, insertQ, projectID, fromID, toID, relType).
		Scan(&id, &pid, &fn, &tn, &rt, &createdAt)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) {
			switch pgErr.Code {
			case pgUniqueViolation:
				return api.Edge{}, api.ErrEdgeAlreadyExists
			case pgForeignKeyViolation:
				return api.Edge{}, api.ErrNoteNotFound
			}
		}
		return api.Edge{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return api.Edge{}, err
	}
	return api.NewEdgeRow(id, pid, fn, tn, rt, createdAt), nil
}
