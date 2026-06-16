package db

// mcp_logs.go — Postgres-backed read methods for the MCP call-log
// list/detail endpoints.
//
// Tenant scoping is enforced via JOIN through the projects table — the
// same defense-in-depth pattern as IsMCPServerActive. A row whose project
// belongs to a different tenant is invisible.

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/collibra/finch/internal/api"
)

// ListMCPCallLog returns up to opts.Limit rows from mcp_call_log for
// (projectID, tenantID) in reverse-chron order (created_at DESC, id DESC).
//
// Pagination uses keyset semantics: opts.Before, when non-nil, is the id of
// the last (oldest) row from the previous page. We look up that row's
// (created_at, id) via PK and apply the predicate
//
//	(created_at, id) < (cursor_ts, cursor_id)
//
// An unknown cursor or one belonging to a different project / tenant yields
// an empty slice with a nil next cursor — never an error and never an info
// leak.
//
// Next cursor: we fetch limit+1 rows; if more than limit came back there is
// at least one more page, and the cursor is the id of the last row in the
// trimmed result. Otherwise the cursor is nil.
func (s *MCPCallLogStore) ListMCPCallLog(
	ctx context.Context,
	projectID, tenantID uuid.UUID,
	opts api.MCPLogListOpts,
) ([]api.MCPCallLogEntry, *uuid.UUID, error) {
	limit := opts.Limit
	// The handler guarantees limit >= 1 before calling the store.
	// No silent coercion here — a limit < 1 is a caller bug.

	// Resolve the cursor row's (created_at, id) via PK + tenant scope.
	// If unknown / cross-project / cross-tenant, return empty (no leak).
	var cursorTS time.Time
	var cursorID uuid.UUID
	useCursor := false
	if opts.Before != nil {
		const cq = `
			SELECT l.created_at, l.id
			FROM mcp_call_log l
			JOIN projects p ON p.id = l.project_id
			WHERE l.id = $1 AND l.project_id = $2 AND p.tenant_id = $3`
		err := s.pool.QueryRow(ctx, cq, *opts.Before, projectID, tenantID).Scan(&cursorTS, &cursorID)
		if err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return []api.MCPCallLogEntry{}, nil, nil
			}
			return nil, nil, err
		}
		useCursor = true
	}

	// Fetch limit+1 to detect whether there is a further page.
	fetch := limit + 1

	// The list query shares its column list and JOIN across the first-page
	// and cursor-page variants — only the WHERE predicate differs. We build
	// it conditionally so the projection lives in one place.
	const listSelect = `
		SELECT l.id, l.project_id, p.tenant_id, l.server_id, l.tool_name, l.principal,
		       l.duration_ms, l.input,
		       COALESCE(octet_length(l.output::text), 0) AS output_size,
		       (l.error IS NOT NULL AND l.error != '') AS has_error,
		       l.created_at
		FROM mcp_call_log l
		JOIN projects p ON p.id = l.project_id
		WHERE l.project_id = $1 AND p.tenant_id = $2`
	const listOrder = `
		ORDER BY l.created_at DESC, l.id DESC`

	var (
		rows pgx.Rows
		err  error
	)
	if useCursor {
		q := listSelect + `
		  AND (l.created_at, l.id) < ($3, $4)` + listOrder + `
		LIMIT $5`
		rows, err = s.pool.Query(ctx, q, projectID, tenantID, cursorTS, cursorID, fetch)
	} else {
		q := listSelect + listOrder + `
		LIMIT $3`
		rows, err = s.pool.Query(ctx, q, projectID, tenantID, fetch)
	}
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()

	out := make([]api.MCPCallLogEntry, 0, limit)
	for rows.Next() {
		var (
			e         api.MCPCallLogEntry
			principal *string
			duration  *int
			inputRaw  []byte
		)
		if scanErr := rows.Scan(
			&e.ID, &e.ProjectID, &e.TenantID, &e.ServerID, &e.ToolName, &principal,
			&duration, &inputRaw, &e.OutputSize, &e.HasError, &e.CreatedAt,
		); scanErr != nil {
			return nil, nil, scanErr
		}
		e.Principal = principal
		e.DurationMS = duration
		if inputRaw != nil {
			e.Input = json.RawMessage(inputRaw)
		}
		out = append(out, e)
	}
	if rowsErr := rows.Err(); rowsErr != nil {
		return nil, nil, rowsErr
	}

	if len(out) > limit {
		out = out[:limit]
		last := out[len(out)-1].ID
		return out, &last, nil
	}
	return out, nil, nil
}

// GetMCPCallLog returns the full detail row for id scoped to
// (projectID, tenantID). Returns ErrMCPLogNotFound when the row does not
// exist, belongs to a different project, or belongs to a different tenant.
func (s *MCPCallLogStore) GetMCPCallLog(
	ctx context.Context,
	id, projectID, tenantID uuid.UUID,
) (api.MCPCallLogDetail, error) {
	const q = `
		SELECT l.id, l.project_id, p.tenant_id, l.server_id, l.tool_name, l.principal,
		       l.duration_ms, l.input, l.output, l.error,
		       COALESCE(octet_length(l.output::text), 0) AS output_size,
		       (l.error IS NOT NULL AND l.error != '') AS has_error,
		       l.created_at
		FROM mcp_call_log l
		JOIN projects p ON p.id = l.project_id
		WHERE l.id = $1 AND l.project_id = $2 AND p.tenant_id = $3`

	var (
		d         api.MCPCallLogDetail
		principal *string
		duration  *int
		inputRaw  []byte
		outputRaw []byte
		errStr    *string
	)
	err := s.pool.QueryRow(ctx, q, id, projectID, tenantID).Scan(
		&d.ID, &d.ProjectID, &d.TenantID, &d.ServerID, &d.ToolName, &principal,
		&duration, &inputRaw, &outputRaw, &errStr,
		&d.OutputSize, &d.HasError, &d.CreatedAt,
	)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return api.MCPCallLogDetail{}, api.ErrMCPLogNotFound
		}
		return api.MCPCallLogDetail{}, err
	}
	d.Principal = principal
	d.DurationMS = duration
	if inputRaw != nil {
		d.Input = json.RawMessage(inputRaw)
	}
	if outputRaw != nil {
		d.Output = json.RawMessage(outputRaw)
	}
	d.Error = errStr
	return d, nil
}
