// Package testdbsupport provides a shared helper for tests that need a
// fresh, ephemeral Postgres database. It centralizes the "create unique DB,
// run fn against it, drop on cleanup, skip if Postgres is unreachable"
// pattern previously duplicated in db_test and server_test.
package testdbsupport

import (
	"context"
	"database/sql"
	"fmt"
	"net/url"
	"os"
	"sync/atomic"
	"testing"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
)

var dbNameCounter atomic.Uint64

// NewDBName builds a DB name with shape
// "<prefix>_<marker>_<pid>_<unixnano>_<counter>" where marker is the
// package-private dbNameMarker sentinel (defined in sweep.go). The marker
// lets SweepOrphanDBs distinguish test-minted DBs from any other brain_* DB
// on the cluster (e.g. developer-local DBs whose underscore shape might
// otherwise match the legacy format). Uniqueness within a single test binary
// is guaranteed by the counter; pid + unixnano keep names unique across
// binaries and readable for debugging.
func NewDBName(prefix string) string {
	return fmt.Sprintf("%s_%s_%d_%d_%d",
		prefix,
		dbNameMarker,
		os.Getpid(),
		time.Now().UnixNano(),
		dbNameCounter.Add(1),
	)
}

// defaultAdminURL points at the shared Finch Postgres cluster's `postgres`
// database. Override via BRAIN_TEST_ADMIN_URL.
const defaultAdminURL = "postgres://finch:finch@localhost:5432/postgres?sslmode=disable"

// AdminURL returns BRAIN_TEST_ADMIN_URL if set, else the localhost default.
func AdminURL() string {
	if v := os.Getenv("BRAIN_TEST_ADMIN_URL"); v != "" {
		return v
	}
	return defaultAdminURL
}

// WithFreshDB creates a uniquely-named database (see NewDBName for the name
// shape), invokes fn with its connection string, and drops it on cleanup.
// Skips the test with a clear message if Postgres is unreachable.
//
// The connection string is derived from AdminURL so a non-default
// BRAIN_TEST_ADMIN_URL (CI, remote Postgres) routes per-test DBs to the same
// host as the admin connection.
func WithFreshDB(t *testing.T, prefix string, fn func(connString string)) {
	t.Helper()

	admin, err := sql.Open("pgx", AdminURL())
	if err != nil {
		t.Skipf("postgres unreachable (open): %v", err)
	}
	defer func() { _ = admin.Close() }()

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := admin.PingContext(ctx); err != nil {
		t.Skipf("postgres unreachable (ping): %v", err)
	}

	dbName := NewDBName(prefix)

	if _, err := admin.ExecContext(context.Background(),
		fmt.Sprintf(`CREATE DATABASE %q`, dbName)); err != nil {
		t.Fatalf("create test db: %v", err)
	}
	t.Cleanup(func() {
		_, _ = admin.ExecContext(context.Background(),
			fmt.Sprintf(`DROP DATABASE IF EXISTS %q WITH (FORCE)`, dbName))
	})

	fn(deriveTestDBURL(AdminURL(), dbName))
}

// deriveTestDBURL returns adminURL with its database path replaced by dbName.
// Falls back to a localhost default if the admin URL is unparseable.
func deriveTestDBURL(adminURL, dbName string) string {
	u, err := url.Parse(adminURL)
	if err != nil {
		return fmt.Sprintf("postgres://finch:finch@localhost:5432/%s?sslmode=disable", dbName)
	}
	u.Path = "/" + dbName
	return u.String()
}
