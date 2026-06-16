package db

// mcp_servers.go — Postgres-backed ListMCPServers and UpdateMCPServer for the
// MCP server configuration endpoints.

import (
	"context"
	"errors"
	"time" // needed for local scan variable

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/collibra/finch/internal/api"
)

// ListMCPServers returns configuration rows for both MCP servers ("explore"
// and "admin") for the given project. Missing rows are synthesised with
// defaults (active=false, description=nil) so the caller always sees a
// stable two-element slice in (explore, admin) order.
//
// Returns api.ErrProjectNotFound when projectID does not belong to tenantID
// — defense-in-depth alongside the handler's ProjectExistsForTenant gate.
func (s *MCPServerStore) ListMCPServers(ctx context.Context, projectID, tenantID uuid.UUID) ([]api.MCPServerEntry, error) {
	// Single round-trip for all cases. The CTE emits exactly one row when the
	// project exists (project_found=true) and zero rows when it does not. LEFT
	// JOIN against mcp_servers attaches any configured server rows; when none
	// exist yet the single project row still comes back with NULL server
	// columns. This lets us distinguish the two zero-mcp_servers cases without
	// a second query:
	//
	//   • result set empty          → project not found / tenant mismatch
	//   • rows present, server_id NULL → project found, no servers configured yet
	//   • rows present, server_id set  → project found, servers configured
	const q = `
		WITH project AS (
		    SELECT id, tenant_id FROM projects WHERE id = $1 AND tenant_id = $2
		)
		SELECT ms.server_id, ms.active, ms.description, ms.updated_at, p.tenant_id
		FROM project p
		LEFT JOIN mcp_servers ms ON ms.project_id = p.id`

	rows, err := s.pool.Query(ctx, q, projectID, tenantID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	projectFound := false
	rowMap := make(map[string]api.MCPServerEntry, 2)
	for rows.Next() {
		projectFound = true
		var serverID *string
		var active *bool
		var description *string
		var updatedAt *time.Time
		var rowTenantID uuid.UUID
		if err := rows.Scan(&serverID, &active, &description, &updatedAt, &rowTenantID); err != nil {
			return nil, err
		}
		if serverID == nil {
			// Project exists but no mcp_servers rows yet — NULL from LEFT JOIN.
			continue
		}
		if active == nil {
			continue
		}
		e := api.MCPServerEntry{
			TenantID:    rowTenantID,
			ServerID:    *serverID,
			Active:      *active,
			Description: description,
			UpdatedAt:   updatedAt,
		}
		rowMap[e.ServerID] = e
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	if !projectFound {
		return nil, api.ErrProjectNotFound
	}

	// Stable order: explore first, admin second — clients render a fixed
	// two-row table and do not sort. Synthesised defaults have UpdatedAt=nil
	// so callers can distinguish "no row yet" from a real timestamp.
	out := make([]api.MCPServerEntry, 0, len(api.MCPServerIDs))
	for _, sid := range api.MCPServerIDs {
		if e, ok := rowMap[sid]; ok {
			out = append(out, e)
			continue
		}
		out = append(out, api.MCPServerEntry{ServerID: sid, TenantID: tenantID})
	}
	return out, nil
}

// UpdateMCPServer upserts a single mcp_servers row, applying only the fields
// the caller explicitly set in patch. Returns api.ErrProjectNotFound when
// projectID does not belong to tenantID.
//
// The query is a single round-trip in the common case:
//
//   - The INSERT side is guarded by a SELECT against projects with the
//     tenant predicate; a cross-tenant project yields zero candidate rows,
//     making the INSERT a no-op and pgx.ErrNoRows the failure signal.
//   - When ActiveSet=false (description-only patch) and no prior row exists,
//     the INSERT is additionally suppressed by requiring either ActiveSet=true
//     OR an existing row (see $6 guard in WHERE). This preserves the semantic
//     distinction between "never configured" (no DB row) and "configured as
//     inactive" (row with active=false) that ListMCPServers exposes via its
//     LEFT JOIN result shape.
//   - On conflict, each updatable column uses a `CASE WHEN $set THEN
//     EXCLUDED.col ELSE mcp_servers.col END` guard so absent fields keep
//     their existing value. EXCLUDED references the row that *would have
//     been inserted* — its value is whatever the caller bound for that
//     parameter.
func (s *MCPServerStore) UpdateMCPServer(ctx context.Context, projectID uuid.UUID, serverID string, tenantID uuid.UUID, patch api.MCPServerPatch) (api.MCPServerDetail, error) {
	if !patch.ActiveSet && !patch.DescSet {
		return api.MCPServerDetail{}, errors.New("empty patch")
	}

	const q = `
		INSERT INTO mcp_servers (project_id, server_id, active, description, updated_at)
		SELECT $1, $2, COALESCE($3, false), $4, now()
		FROM projects p
		WHERE p.id = $1 AND p.tenant_id = $5
		  AND ($6 OR EXISTS (SELECT 1 FROM mcp_servers WHERE project_id = $1 AND server_id = $2))
		ON CONFLICT (project_id, server_id) DO UPDATE SET
		    active      = CASE WHEN $6 THEN EXCLUDED.active      ELSE mcp_servers.active      END,
		    description = CASE WHEN $7 THEN EXCLUDED.description ELSE mcp_servers.description END,
		    updated_at  = now()
		RETURNING server_id, active, description, updated_at`

	// Bind nullable parameters: when a field was not set the bound value is
	// SQL NULL, but the matching $set flag ensures the CASE expression
	// retains the existing column value rather than overwriting with NULL.
	var activeVal *bool
	if patch.ActiveSet {
		activeVal = &patch.Active
	}
	var descVal *string
	if patch.DescSet {
		descVal = patch.Desc
	}

	var detail api.MCPServerDetail
	err := s.pool.QueryRow(ctx, q,
		projectID,       // $1
		serverID,        // $2
		activeVal,       // $3
		descVal,         // $4
		tenantID,        // $5
		patch.ActiveSet, // $6
		patch.DescSet,   // $7
	).Scan(&detail.ServerID, &detail.Active, &detail.Description, &detail.UpdatedAt)
	if err == nil {
		// Stamp from input — projects.tenant_id was already verified by the
		// WHERE clause in the INSERT/UPDATE statement, so re-fetching via
		// RETURNING would be a join-to-self for no defense-in-depth gain.
		detail.TenantID = tenantID
	}
	if err != nil {
		if !errors.Is(err, pgx.ErrNoRows) {
			return api.MCPServerDetail{}, err
		}
		// pgx.ErrNoRows has two causes:
		//   1. Cross-tenant: the projects WHERE clause matched nothing.
		//   2. Description-only patch (ActiveSet=false) with no prior row:
		//      the INSERT was intentionally suppressed to avoid creating a
		//      row with active=false when the server has never been configured,
		//      which would collapse "never configured" with "configured inactive".
		// Disambiguate with a cheap project-existence check.
		if !patch.ActiveSet {
			// Use a fresh context: the handler context may be near expiry by the
			// time we reach this disambiguation query.
			chkCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			var exists bool
			chkErr := s.pool.QueryRow(chkCtx,
				`SELECT EXISTS (SELECT 1 FROM projects WHERE id = $1 AND tenant_id = $2)`,
				projectID, tenantID,
			).Scan(&exists)
			if chkErr != nil {
				return api.MCPServerDetail{}, chkErr
			}
			if exists {
				// Project exists but server has never been configured (no row).
				// A description-only PATCH against an unconfigured server is
				// rejected: callers must first activate the server (ActiveSet=true)
				// before describing it. The API layer translates this into 422 so
				// the "never configured" semantic is preserved — no DB row is
				// created here.
				return api.MCPServerDetail{}, api.ErrServerNotConfigured
			}
		}
		return api.MCPServerDetail{}, api.ErrProjectNotFound
	}
	return detail, nil
}
