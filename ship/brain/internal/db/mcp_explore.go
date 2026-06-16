package db

// mcp_explore.go — Postgres-backed stores for MCP Explore (sauce-2fm).
//
// MCPServerStore:  IsMCPServerActive — SELECT active FROM mcp_servers WHERE ...
// MCPCallLogStore: WriteMCPCallLog   — INSERT INTO mcp_call_log ...

import (
	"context"
	"encoding/json"
	"errors"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
)

// -----------------------------------------------------------------------
// MCPServerStore
// -----------------------------------------------------------------------

// MCPServerStore is the Postgres-backed implementation of api.MCPServerStore.
type MCPServerStore struct {
	pool *pgxpool.Pool
}

// NewMCPServerStore returns a MCPServerStore backed by the given pgxpool.Pool.
func NewMCPServerStore(pool *pgxpool.Pool) *MCPServerStore {
	return &MCPServerStore{pool: pool}
}

// Compile-time assertion: *MCPServerStore satisfies api.MCPServerStore.
var _ api.MCPServerStore = (*MCPServerStore)(nil)

// IsMCPServerActive returns true iff there is an active=true row in
// mcp_servers for (projectID, serverID) and the project belongs to tenantID.
// A missing row returns (false, nil).
//
// The JOIN through projects is defense-in-depth: the handler already verifies
// tenant ownership via ProjectExistsForTenant, but this query adds a second
// layer so a bypassed pre-flight cannot read mcp_servers rows for another tenant.
func (s *MCPServerStore) IsMCPServerActive(ctx context.Context, projectID uuid.UUID, serverID string, tenantID uuid.UUID) (bool, error) {
	const q = `
		SELECT s.active
		FROM mcp_servers s
		JOIN projects p ON p.id = s.project_id
		WHERE s.project_id = $1 AND s.server_id = $2 AND p.tenant_id = $3`
	var active bool
	err := s.pool.QueryRow(ctx, q, projectID, serverID, tenantID).Scan(&active)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return false, nil
		}
		return false, err
	}
	return active, nil
}

// -----------------------------------------------------------------------
// MCPCallLogStore
// -----------------------------------------------------------------------

// MCPCallLogStore is the Postgres-backed implementation of api.MCPCallLogStore.
type MCPCallLogStore struct {
	pool *pgxpool.Pool
}

// NewMCPCallLogStore returns a MCPCallLogStore backed by the given pgxpool.Pool.
func NewMCPCallLogStore(pool *pgxpool.Pool) *MCPCallLogStore {
	return &MCPCallLogStore{pool: pool}
}

// Compile-time assertions: *MCPCallLogStore satisfies both the write-path
// (api.MCPCallLogStore) and read-path (api.MCPLogReader) interfaces. The
// read-path methods themselves live in mcp_logs.go.
var (
	_ api.MCPCallLogStore = (*MCPCallLogStore)(nil)
	_ api.MCPLogReader    = (*MCPCallLogStore)(nil)
)

// Byte caps for mcp_call_log columns. These prevent runaway rows during
// outages (error blowup) and protect against attacker-controlled large
// payloads inflating the audit table at the worst moment.
const (
	mcpCallLogMaxErrorBytes     = 2048 // error column: long pgx errors truncated
	mcpCallLogMaxJSONBytes      = 4096 // input/output JSONB: large bodies replaced with sentinel
	mcpCallLogMaxPrincipalBytes = 256  // principal column: X-Finch-Principal header value
)

// mcpTruncatedSentinel is stored in place of an oversized JSONB value.
// It retains the original byte count so operators can tell how large the
// payload was without re-running the tool call.
func mcpTruncatedSentinel(size int) []byte {
	b, _ := json.Marshal(map[string]any{"_truncated": true, "size": size})
	return b
}

// WriteMCPCallLog inserts one row into mcp_call_log. id and created_at use
// DB defaults (gen_random_uuid() and now()). Input and Output are serialised
// to JSONB; a nil Output is stored as SQL NULL.
//
// Byte caps: error is truncated at mcpCallLogMaxErrorBytes; input and output
// JSONB are replaced with a {"_truncated":true,"size":N} sentinel if their
// marshaled size exceeds mcpCallLogMaxJSONBytes.
func (s *MCPCallLogStore) WriteMCPCallLog(ctx context.Context, row api.MCPCallLogRow) error {
	inputJSON, err := json.Marshal(row.Input)
	if err != nil {
		inputJSON = []byte("{}")
	}
	if len(inputJSON) > mcpCallLogMaxJSONBytes {
		inputJSON = mcpTruncatedSentinel(len(inputJSON))
	}

	var outputJSON []byte
	if row.Output != nil {
		outputJSON, err = json.Marshal(row.Output)
		if err != nil {
			outputJSON = nil
		} else if len(outputJSON) > mcpCallLogMaxJSONBytes {
			outputJSON = mcpTruncatedSentinel(len(outputJSON))
		}
	}

	const q = `
		INSERT INTO mcp_call_log
			(project_id, server_id, tool_name, input, output, error, principal, duration_ms)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
	`
	// error column: truncate at cap (UTF-8-safe), then store NULL for empty string.
	errStr := row.Error
	if len(errStr) > mcpCallLogMaxErrorBytes {
		errStr = errStr[:mcpCallLogMaxErrorBytes]
		// Trim any trailing partial UTF-8 sequence introduced by byte truncation.
		errStr = strings.ToValidUTF8(errStr, "")
	}
	var errVal *string
	if errStr != "" {
		errVal = &errStr
	}

	// principal column: truncate at cap. For an opaque header value, byte
	// truncation is acceptable (rune-correctness is not required).
	principal := row.Principal
	if len(principal) > mcpCallLogMaxPrincipalBytes {
		principal = principal[:mcpCallLogMaxPrincipalBytes]
	}

	_, execErr := s.pool.Exec(ctx, q,
		row.ProjectID,
		row.ServerID,
		row.ToolName,
		inputJSON,
		outputJSON,
		errVal,
		principal,
		row.DurationMS,
	)
	return execErr
}
