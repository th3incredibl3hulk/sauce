package db_test

import (
	"context"
	"runtime"
	"testing"
	"time"

	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/testdbsupport"
)

// sauce-tkh CONTRACT (RED phase):
//
// Brain must accept three pgxpool tunables, each surfaced via a caller-prefixed
// env var on config.Config (see config_test.go for env-binding tests):
//
//   - BRAIN_DB_MAX_CONNS          int           default 25
//   - BRAIN_DB_MAX_CONN_LIFETIME  time.Duration default 1h
//   - BRAIN_DB_MAX_CONN_IDLE_TIME time.Duration default 30m
//
// db package contract:
//
//   - A new exported struct db.PoolConfig with fields:
//       MaxConns        int32
//       MaxConnLifetime time.Duration
//       MaxConnIdleTime time.Duration
//   - A new constructor db.NewPoolWithConfig(ctx, connString, db.PoolConfig)
//     that calls pgxpool.ParseConfig, applies any non-zero PoolConfig fields,
//     and returns *pgxpool.Pool whose Config() reflects the applied values.
//   - The existing db.NewPool(ctx, connString) signature is preserved as a thin
//     wrapper that calls NewPoolWithConfig with a zero-value PoolConfig
//     (i.e. pgx defaults). This keeps the diff to in-tree call sites minimal —
//     server/server.go is the only production caller that needs to plumb the
//     real PoolConfig through; existing db tests that call db.NewPool keep
//     working unchanged.
//
// Signature decision recorded here so GREEN doesn't drift: keep NewPool as a
// wrapper, add NewPoolWithConfig + PoolConfig.

// TestNewPool_PingFailure verifies that NewPool returns an error when the
// database is unreachable. It uses a syntactically valid but unreachable
// connection string so pgxpool.New succeeds but Ping times out.
//
// This test does NOT skip on Postgres unavailability — it expects Postgres to
// be unreachable on the synthetic address. If a real Postgres were running on
// port 9 (discard), the test would still fail the ping because port 9 does not
// speak the Postgres wire protocol.
func TestNewPool_PingFailure(t *testing.T) {
	t.Parallel()

	// Port 9 is the "discard" port — connections are accepted and immediately
	// closed by the OS. This guarantees a fast, deterministic ping failure
	// without depending on network availability.
	const unreachable = "postgres://finch:finch@localhost:9/brain?sslmode=disable&connect_timeout=1"

	_, err := db.NewPool(context.Background(), unreachable)
	if err == nil {
		t.Fatal("NewPool: expected error for unreachable database, got nil")
	}
}

// TestNewPool_OpenAndClose verifies that NewPool succeeds against a real
// Postgres instance and that the pool can be closed without error.
// Skips when Postgres is unreachable — same pattern as migrations_test.go.
func TestNewPool_OpenAndClose(t *testing.T) {
	t.Parallel()

	testdbsupport.WithFreshDB(t, "brain_pool_test", func(connString string) {
		pool, err := db.NewPool(context.Background(), connString)
		if err != nil {
			t.Fatalf("NewPool: %v", err)
		}
		pool.Close() // must not panic or block
	})
}

// TestNewPoolWithConfig_AppliesTunables verifies that PoolConfig fields are
// faithfully passed through to the underlying *pgxpool.Pool.Config().
//
// Uses real Postgres because pgxpool.NewWithConfig opens connections eagerly
// to validate the config; testdbsupport skips when Postgres is unreachable.
func TestNewPoolWithConfig_AppliesTunables(t *testing.T) {
	t.Parallel()

	testdbsupport.WithFreshDB(t, "brain_pool_tunables_test", func(connString string) {
		const wantMaxConns int32 = 7
		const wantLifetime = 2 * time.Minute
		const wantIdle = 1 * time.Minute

		cfg := db.PoolConfig{
			MaxConns:        wantMaxConns,
			MaxConnLifetime: wantLifetime,
			MaxConnIdleTime: wantIdle,
		}

		pool, err := db.NewPoolWithConfig(context.Background(), connString, cfg)
		if err != nil {
			t.Fatalf("NewPoolWithConfig: %v", err)
		}
		defer pool.Close()

		got := pool.Config()
		if got.MaxConns != wantMaxConns {
			t.Errorf("MaxConns: got %d, want %d", got.MaxConns, wantMaxConns)
		}
		if got.MaxConnLifetime != wantLifetime {
			t.Errorf("MaxConnLifetime: got %v, want %v", got.MaxConnLifetime, wantLifetime)
		}
		if got.MaxConnIdleTime != wantIdle {
			t.Errorf("MaxConnIdleTime: got %v, want %v", got.MaxConnIdleTime, wantIdle)
		}
	})
}

// TestNewPoolWithConfig_ZeroValuePreservesPgxDefaults verifies that a
// zero-value PoolConfig leaves pgxpool's own defaults intact rather than
// stomping them with zeros (a zero MaxConns would be invalid; a zero lifetime
// disables the cap entirely).
//
// Concretely: if a caller passes PoolConfig{}, the resulting pool.Config()
// must report the same MaxConns that pgxpool.ParseConfig produces by default
// (i.e. max(4, runtime.NumCPU)). Tests assert "non-zero and matches default"
// rather than hardcoding the value, since NumCPU varies by host.
func TestNewPoolWithConfig_ZeroValuePreservesPgxDefaults(t *testing.T) {
	t.Parallel()

	testdbsupport.WithFreshDB(t, "brain_pool_zero_test", func(connString string) {
		pool, err := db.NewPoolWithConfig(context.Background(), connString, db.PoolConfig{})
		if err != nil {
			t.Fatalf("NewPoolWithConfig zero: %v", err)
		}
		defer pool.Close()

		got := pool.Config()
		if got.MaxConns <= 0 {
			t.Errorf("MaxConns: got %d, want pgx default (>0)", got.MaxConns)
		}
		// pgx's default for both lifetime/idle is non-zero — the package sets
		// MaxConnLifetime=1h and MaxConnIdleTime=30m in ParseConfig. A zero
		// here would mean we accidentally clobbered them.
		if got.MaxConnLifetime <= 0 {
			t.Errorf("MaxConnLifetime: got %v, want pgx default (>0)", got.MaxConnLifetime)
		}
		if got.MaxConnIdleTime <= 0 {
			t.Errorf("MaxConnIdleTime: got %v, want pgx default (>0)", got.MaxConnIdleTime)
		}
	})
}

// TestNewPoolWithConfig_ZeroValueExactPgxDefaults pins the exact pgxpool
// default values rather than just "non-zero". The sibling test
// TestNewPoolWithConfig_ZeroValuePreservesPgxDefaults only asserts > 0, which
// would silently pass if a future implementation set, say,
// MaxConnLifetime = 1 * time.Nanosecond or MaxConnIdleTime = 1 * time.Second.
// That bug would still preserve the cap "in name only" while making conns
// unusable in practice.
//
// pgxpool's defaults are hardcoded in pgxpool/pool.go:21-22:
//
//	defaultMaxConnLifetime = time.Hour
//	defaultMaxConnIdleTime = 30 * time.Minute
//
// MaxConns default is computed at ParseConfig time as max(4, runtime.NumCPU())
// (pgxpool/pool.go:331-334). NumCPU varies by host, so we assert the formula
// rather than a fixed number.
//
// Mutation guard: a refactor that hard-codes any of these to a different
// constant must fail this test.
func TestNewPoolWithConfig_ZeroValueExactPgxDefaults(t *testing.T) {
	t.Parallel()

	testdbsupport.WithFreshDB(t, "brain_pool_zero_exact_test", func(connString string) {
		pool, err := db.NewPoolWithConfig(context.Background(), connString, db.PoolConfig{})
		if err != nil {
			t.Fatalf("NewPoolWithConfig zero: %v", err)
		}
		defer pool.Close()

		got := pool.Config()

		// Lifetime: pgxpool defaultMaxConnLifetime is exactly time.Hour.
		if got.MaxConnLifetime != time.Hour {
			t.Errorf("MaxConnLifetime: got %v, want exactly %v (pgxpool defaultMaxConnLifetime)",
				got.MaxConnLifetime, time.Hour)
		}

		// Idle: pgxpool defaultMaxConnIdleTime is exactly 30 * time.Minute.
		if got.MaxConnIdleTime != 30*time.Minute {
			t.Errorf("MaxConnIdleTime: got %v, want exactly %v (pgxpool defaultMaxConnIdleTime)",
				got.MaxConnIdleTime, 30*time.Minute)
		}

		// MaxConns: pgxpool's formula at ParseConfig time is max(4, NumCPU()).
		// We compute the same expression so the test is host-independent.
		var wantMax int32 = 4
		if numCPU := int32(runtime.NumCPU()); numCPU > wantMax {
			wantMax = numCPU
		}
		if got.MaxConns != wantMax {
			t.Errorf("MaxConns: got %d, want %d (max(4, NumCPU=%d))",
				got.MaxConns, wantMax, runtime.NumCPU())
		}
	})
}

// TestNewPool_BackwardCompatible verifies the legacy db.NewPool signature
// keeps working — it must remain a thin wrapper over NewPoolWithConfig with
// a zero-value PoolConfig. Existing in-tree test callers (e.g. the
// TestNewPool_OpenAndClose case above) rely on this.
//
// The assertion is intentionally minimal: we just need a working pool back.
// The deeper config-application contract is exercised by the WithConfig tests.
func TestNewPool_BackwardCompatible(t *testing.T) {
	t.Parallel()

	testdbsupport.WithFreshDB(t, "brain_pool_compat_test", func(connString string) {
		pool, err := db.NewPool(context.Background(), connString)
		if err != nil {
			t.Fatalf("NewPool: %v", err)
		}
		defer pool.Close()

		// Sanity check the wrapper produced a usable pool whose config exists.
		if pool.Config() == nil {
			t.Fatal("NewPool: Config() returned nil; wrapper did not initialize pool")
		}
	})
}
