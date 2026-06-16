package db

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
)

// pgUndefinedTable is the SQLSTATE returned when the queried relation does
// not exist (e.g. goose_db_version was never created).
const pgUndefinedTable = "42P01"

// schemaCheckerQueryTimeout is the upper bound for the goose_db_version
// query. The probe must return promptly even if the DB is wedged.
const schemaCheckerQueryTimeout = 2 * time.Second

// PoolSchemaChecker is the production api.SchemaChecker — it queries the
// goose_db_version table directly to learn the highest applied migration.
//
// Returns api.ErrSchemaUninitialized if the table is missing (DB never
// migrated) or empty (table exists with no rows). Other errors propagate
// to /readyz as a generic "db_unreachable" reason.
type PoolSchemaChecker struct {
	pool *pgxpool.Pool
}

// NewPoolSchemaChecker constructs a PoolSchemaChecker over pool.
func NewPoolSchemaChecker(pool *pgxpool.Pool) *PoolSchemaChecker {
	return &PoolSchemaChecker{pool: pool}
}

// AppliedVersion returns the highest version_id whose latest row in
// goose_db_version is is_applied=true. Goose appends a new row with
// is_applied=false on `down`, so a naive `MAX(version_id) WHERE is_applied=true`
// would still return the head version after a rollback. We DISTINCT ON
// (version_id) ORDER BY id DESC to keep only the latest row per version, then
// MAX over the applied subset.
//
// Relationship to goose's own GetDBVersion (pressly/goose v3 EnsureDBVersion,
// see migrate.go): goose walks rows by id DESC and returns the first version
// whose latest row is is_applied=true. For linear up/down migration histories
// the two algorithms agree. They diverge only if migrations are applied
// out-of-order (e.g. v3 applied, then v2 applied later) — goose returns v2
// (the most-recently-applied), our CTE returns v3 (the highest applied).
// /readyz wants "highest applied version" semantics, so the CTE is preferred.
//
// Schema assumption: this query depends on goose's table layout — columns
// `id`, `version_id`, `is_applied` in `goose_db_version`. A goose major
// version that renames either is unlikely but would silently break this
// probe; the integration test TestPoolSchemaChecker_AfterGooseDown will
// detect it.
//
// Errors:
//   - api.ErrSchemaUninitialized: table missing (42P01) or no applied rows
//   - other (incl. context deadline): surfaced as db_unreachable to /readyz
func (c *PoolSchemaChecker) AppliedVersion(ctx context.Context) (int64, error) {
	qctx, cancel := context.WithTimeout(ctx, schemaCheckerQueryTimeout)
	defer cancel()

	const q = `
WITH latest_per_version AS (
    SELECT DISTINCT ON (version_id) version_id, is_applied
    FROM goose_db_version
    ORDER BY version_id, id DESC
)
SELECT MAX(version_id) FROM latest_per_version WHERE is_applied = true
`
	var version *int64
	err := c.pool.QueryRow(qctx, q).Scan(&version)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == pgUndefinedTable {
			return 0, api.ErrSchemaUninitialized
		}
		if errors.Is(err, pgx.ErrNoRows) {
			return 0, api.ErrSchemaUninitialized
		}
		return 0, fmt.Errorf("query goose_db_version: %w", err)
	}
	if version == nil {
		return 0, api.ErrSchemaUninitialized
	}
	return *version, nil
}
