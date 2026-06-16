package db_test

import (
	"context"
	"errors"
	"io/fs"
	"regexp"
	"strconv"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/testdbsupport"
	"github.com/collibra/finch/migrations"
)

// expectedFromFS scans migrations.FS for files matching ^(\d+)_.*\.sql$ and
// returns the maximum numeric prefix. Mirrors the helper used by the api
// package's readyz_test so the schema-checker tests can pin to the same
// authoritative source of truth.
func expectedFromFS(t *testing.T) int64 {
	t.Helper()
	re := regexp.MustCompile(`^(\d+)_.*\.sql$`)
	var max int64
	err := fs.WalkDir(migrations.FS, ".", func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		m := re.FindStringSubmatch(d.Name())
		if m == nil {
			return nil
		}
		n, perr := strconv.ParseInt(m[1], 10, 64)
		if perr != nil {
			return perr
		}
		if n > max {
			max = n
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walk migrations.FS: %v", err)
	}
	if max == 0 {
		t.Fatal("expectedFromFS: no migrations found in migrations.FS")
	}
	return max
}

// TestPoolSchemaChecker_AppliedVersion_AfterMigrate runs MigrateUp on a
// fresh DB then asserts that AppliedVersion returns the highest version_id
// from goose_db_version. The exact value is read from the migrations FS so
// the test does not need updating each time a migration is added.
func TestPoolSchemaChecker_AppliedVersion_AfterMigrate(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_schemachk_after", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		c := db.NewPoolSchemaChecker(pool)
		got, err := c.AppliedVersion(ctx)
		if err != nil {
			t.Fatalf("AppliedVersion: %v", err)
		}
		// Tightened: assert the exact head version derived from the embedded
		// migrations.FS. A loose `> 0` assertion would silently pass even if
		// the checker mis-reads the table (e.g. picks an applied=false row
		// after a `goose down`). The whole point of the probe is that
		// applied == expected, so the unit test must pin to that semantics.
		want := expectedFromFS(t)
		if got != want {
			t.Fatalf("AppliedVersion: got %d, want %d (head of migrations.FS)", got, want)
		}
	})
}

// TestPoolSchemaChecker_AfterGooseDown captures the round-2 critique finding:
// after `goose down` from head→head-1, the goose_db_version table contains a
// row (head, is_applied=false) appended after the original (head, true) entry.
// The current implementation runs `MAX(version_id) WHERE is_applied=true` which
// returns `head` even though the schema is actually at `head-1`.
//
// Goose's own GetDBVersion semantics are: latest row by id; if is_applied is
// true the version_id is current, else the schema is at the previous applied
// row. The checker must mirror that — failing to do so means /readyz reports
// "ok" against a schema that is one migration behind expected.
func TestPoolSchemaChecker_AfterGooseDown(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_schemachk_after_down", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		if err := db.MigrateDown(ctx, connString); err != nil {
			t.Fatalf("migrate down: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		c := db.NewPoolSchemaChecker(pool)
		got, err := c.AppliedVersion(ctx)
		if err != nil {
			t.Fatalf("AppliedVersion: %v", err)
		}
		head := expectedFromFS(t)
		if head < 2 {
			t.Skip("need at least 2 migrations to exercise goose-down semantics")
		}
		want := head - 1
		if got != want {
			t.Fatalf("after goose down: AppliedVersion=%d, want %d (head-1). The checker is using MAX(version_id) WHERE is_applied=true and incorrectly returning the head version even though it was rolled back.", got, want)
		}
	})
}

// TestPoolSchemaChecker_AppliedVersion_EmptyTable exercises the path where the
// goose_db_version table exists (so the pgUndefinedTable code does NOT fire)
// but contains zero rows. MAX over an empty set returns NULL → *int64 stays
// nil → the checker must surface ErrSchemaUninitialized so /readyz can render
// reason="schema_uninitialized" rather than a generic db_unreachable.
func TestPoolSchemaChecker_AppliedVersion_EmptyTable(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_schemachk_empty_tbl", func(connString string) {
		ctx := context.Background()
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		// Create the goose_db_version table with goose's exact shape but
		// insert no rows.
		if _, err := pool.Exec(ctx, `CREATE TABLE goose_db_version (
			id bigserial PRIMARY KEY,
			version_id bigint NOT NULL,
			is_applied boolean NOT NULL,
			tstamp timestamp DEFAULT now()
		)`); err != nil {
			t.Fatalf("create goose_db_version: %v", err)
		}

		c := db.NewPoolSchemaChecker(pool)
		_, err = c.AppliedVersion(ctx)
		if !errors.Is(err, api.ErrSchemaUninitialized) {
			t.Fatalf("AppliedVersion err: got %v, want ErrSchemaUninitialized (table exists, zero rows)", err)
		}
	})
}

// TestPoolSchemaChecker_AppliedVersion_HonorsContextDeadline asserts that the
// checker propagates context cancellation/deadline rather than blocking on a
// slow DB. The GREEN phase will introduce a per-query timeout (~2.5s); this
// test pre-cancels the context so we exercise the deadline path without
// needing wall-clock time.
//
// A canceled context must yield a non-nil error that is NOT
// api.ErrSchemaUninitialized — /readyz uses the "is this schema uninitialized
// or just unreachable?" distinction to choose its reason code, and a deadline
// must surface as db_unreachable, never as schema_uninitialized.
func TestPoolSchemaChecker_AppliedVersion_HonorsContextDeadline(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_schemachk_ctx", func(connString string) {
		baseCtx := context.Background()
		if err := db.MigrateUp(baseCtx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(baseCtx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		// Context already past its deadline.
		ctx, cancel := context.WithDeadline(baseCtx, time.Now().Add(-time.Second))
		defer cancel()

		c := db.NewPoolSchemaChecker(pool)
		start := time.Now()
		_, err = c.AppliedVersion(ctx)
		elapsed := time.Since(start)

		if err == nil {
			t.Fatalf("AppliedVersion with expired ctx: got nil err; want non-nil deadline error")
		}
		if errors.Is(err, api.ErrSchemaUninitialized) {
			t.Fatalf("AppliedVersion: deadline must not surface as ErrSchemaUninitialized; got %v", err)
		}
		// The function must return promptly when the deadline is already
		// past — anything beyond a few seconds means the per-query timeout
		// (or context plumbing) is broken.
		if elapsed > 3*time.Second {
			t.Fatalf("AppliedVersion took %v with already-expired ctx; expected prompt return", elapsed)
		}
		// TODO(green): once the per-query timeout lands, add a test that
		// proves AppliedVersion enforces ~2.5s even when the caller-supplied
		// context has no deadline. Mock-pool not available today; the
		// behavioral assertion above is the closest we can get without one.
	})
}

// TestPoolSchemaChecker_AppliedVersion_Uninitialized exercises the error
// path: a fresh DB with no goose_db_version table must return
// api.ErrSchemaUninitialized so /readyz can render reason="schema_uninitialized".
func TestPoolSchemaChecker_AppliedVersion_Uninitialized(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_schemachk_empty", func(connString string) {
		ctx := context.Background()
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		c := db.NewPoolSchemaChecker(pool)
		_, err = c.AppliedVersion(ctx)
		if !errors.Is(err, api.ErrSchemaUninitialized) {
			t.Fatalf("AppliedVersion err: got %v, want ErrSchemaUninitialized", err)
		}
	})
}
