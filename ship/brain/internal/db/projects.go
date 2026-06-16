package db

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
)

// ProjectStore is the Postgres-backed implementation of api.ProjectStore.
type ProjectStore struct {
	pool *pgxpool.Pool
}

// NewProjectStore returns a ProjectStore backed by the given pgxpool.Pool.
func NewProjectStore(pool *pgxpool.Pool) *ProjectStore {
	return &ProjectStore{pool: pool}
}

// Compile-time assertion: *ProjectStore satisfies api.ProjectStore.
var _ api.ProjectStore = (*ProjectStore)(nil)

// Create inserts a new project row scoped to the given tenant.
func (s *ProjectStore) Create(ctx context.Context, tenantID uuid.UUID, name, description, useCase string) (api.Project, error) {
	const q = `
		INSERT INTO projects (tenant_id, name, description, use_case)
		VALUES ($1, $2, $3, $4)
		RETURNING id, tenant_id, name, COALESCE(description, ''), COALESCE(use_case, ''), created_at, updated_at
	`
	var (
		id         uuid.UUID
		tid        uuid.UUID
		pName      string
		pDesc      string
		pUseCase   string
		pCreatedAt time.Time
		pUpdatedAt time.Time
	)
	if err := s.pool.QueryRow(ctx, q, tenantID, name, description, useCase).Scan(
		&id, &tid, &pName, &pDesc, &pUseCase, &pCreatedAt, &pUpdatedAt,
	); err != nil {
		// PG 23505 against the projects_tenant_id_lower_name_uidx unique
		// index means a project with the same (tenant_id, lower(name))
		// already exists. Translate to the api sentinel so the handler can
		// emit a 409 Conflict (sauce-lsly D2).
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == pgUniqueViolation {
			return api.Project{}, api.ErrProjectNameTaken
		}
		return api.Project{}, err
	}
	return api.Project{ID: id, TenantID: tid, Name: pName, Description: pDesc, UseCase: pUseCase, CreatedAt: pCreatedAt, UpdatedAt: pUpdatedAt}, nil
}

// Get returns the project with the given id IF it belongs to tenantID. When
// the row is missing or owned by a different tenant, it returns
// api.ErrProjectNotFound — never leaks existence across tenants.
func (s *ProjectStore) Get(ctx context.Context, tenantID, id uuid.UUID) (api.Project, error) {
	const q = `
		SELECT id, tenant_id, name, COALESCE(description, ''), COALESCE(use_case, ''), created_at, updated_at
		FROM projects
		WHERE id = $1 AND tenant_id = $2
	`
	var (
		pid        uuid.UUID
		tid        uuid.UUID
		pName      string
		pDesc      string
		pUseCase   string
		pCreatedAt time.Time
		pUpdatedAt time.Time
	)
	err := s.pool.QueryRow(ctx, q, id, tenantID).Scan(
		&pid, &tid, &pName, &pDesc, &pUseCase, &pCreatedAt, &pUpdatedAt,
	)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Project{}, api.ErrProjectNotFound
		}
		return api.Project{}, err
	}
	return api.Project{ID: pid, TenantID: tid, Name: pName, Description: pDesc, UseCase: pUseCase, CreatedAt: pCreatedAt, UpdatedAt: pUpdatedAt}, nil
}

// List returns all projects scoped to tenantID.
func (s *ProjectStore) List(ctx context.Context, tenantID uuid.UUID) ([]api.Project, error) {
	const q = `
		SELECT id, tenant_id, name, COALESCE(description, ''), COALESCE(use_case, ''), created_at, updated_at
		FROM projects
		WHERE tenant_id = $1
		ORDER BY created_at ASC
	`
	rows, err := s.pool.Query(ctx, q, tenantID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := []api.Project{}
	for rows.Next() {
		var (
			pid        uuid.UUID
			tid        uuid.UUID
			pName      string
			pDesc      string
			pUseCase   string
			pCreatedAt time.Time
			pUpdatedAt time.Time
		)
		if err := rows.Scan(&pid, &tid, &pName, &pDesc, &pUseCase, &pCreatedAt, &pUpdatedAt); err != nil {
			return nil, err
		}
		out = append(out, api.Project{ID: pid, TenantID: tid, Name: pName, Description: pDesc, UseCase: pUseCase, CreatedAt: pCreatedAt, UpdatedAt: pUpdatedAt})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// Delete removes the project with the given id IF it belongs to tenantID.
// Cross-tenant or missing rows return api.ErrProjectNotFound and are no-ops.
func (s *ProjectStore) Delete(ctx context.Context, tenantID, id uuid.UUID) error {
	const q = `DELETE FROM projects WHERE id = $1 AND tenant_id = $2`
	tag, err := s.pool.Exec(ctx, q, id, tenantID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return api.ErrProjectNotFound
	}
	return nil
}

// Update applies partial changes to the project with the given id IF it belongs
// to tenantID. Only fields with non-nil pointers in in are written; nil fields
// are left unchanged via COALESCE. Cross-tenant or missing rows return
// api.ErrProjectNotFound.
func (s *ProjectStore) Update(ctx context.Context, tenantID, id uuid.UUID, in api.ProjectUpdate) (api.Project, error) {
	const q = `
		UPDATE projects
		SET name        = COALESCE($3, name),
		    description = COALESCE($4, description),
		    use_case    = COALESCE($5, use_case),
		    updated_at  = now()
		WHERE id = $1 AND tenant_id = $2
		RETURNING id, tenant_id, name, COALESCE(description, ''), COALESCE(use_case, ''), created_at, updated_at
	`
	var (
		pid        uuid.UUID
		tid        uuid.UUID
		pName      string
		pDesc      string
		pUseCase   string
		pCreatedAt time.Time
		pUpdatedAt time.Time
	)
	err := s.pool.QueryRow(ctx, q, id, tenantID, in.Name, in.Description, in.UseCase).Scan(
		&pid, &tid, &pName, &pDesc, &pUseCase, &pCreatedAt, &pUpdatedAt,
	)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == pgUniqueViolation {
			return api.Project{}, api.ErrProjectNameTaken
		}
		if errors.Is(err, pgx.ErrNoRows) {
			return api.Project{}, api.ErrProjectNotFound
		}
		return api.Project{}, err
	}
	return api.Project{ID: pid, TenantID: tid, Name: pName, Description: pDesc, UseCase: pUseCase, CreatedAt: pCreatedAt, UpdatedAt: pUpdatedAt}, nil
}
