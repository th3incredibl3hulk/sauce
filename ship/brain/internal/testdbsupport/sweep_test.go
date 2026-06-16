package testdbsupport_test

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"testing"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/collibra/finch/internal/testdbsupport"
)

// adminDBOrSkip opens an admin connection or skips the test if Postgres is
// unreachable. Mirrors the WithFreshDB skip-on-unreachable pattern.
func adminDBOrSkip(t *testing.T) *sql.DB {
	t.Helper()
	admin, err := sql.Open("pgx", testdbsupport.AdminURL())
	if err != nil {
		t.Skipf("postgres unreachable (open): %v", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := admin.PingContext(ctx); err != nil {
		_ = admin.Close()
		t.Skipf("postgres unreachable (ping): %v", err)
	}
	t.Cleanup(func() { _ = admin.Close() })
	return admin
}

// createDB creates a database via admin and registers a t.Cleanup drop. The
// returned name is the database name.
func createDB(t *testing.T, admin *sql.DB, name string) {
	t.Helper()
	if _, err := admin.ExecContext(context.Background(),
		fmt.Sprintf(`CREATE DATABASE %q`, name)); err != nil {
		t.Fatalf("create db %q: %v", name, err)
	}
	t.Cleanup(func() {
		_, _ = admin.ExecContext(context.Background(),
			fmt.Sprintf(`DROP DATABASE IF EXISTS %q WITH (FORCE)`, name))
	})
}

// dbExists reports whether the named DB exists.
func dbExists(t *testing.T, admin *sql.DB, name string) bool {
	t.Helper()
	var exists bool
	err := admin.QueryRowContext(context.Background(),
		`SELECT EXISTS(SELECT 1 FROM pg_database WHERE datname = $1)`, name).Scan(&exists)
	if err != nil {
		t.Fatalf("check db exists %q: %v", name, err)
	}
	return exists
}

// TestSweepOrphanDBs_DropsOldLeavesRecent pins the core contract: SweepOrphanDBs
// drops brain_* DBs whose encoded unixnano portion is older than maxAge, and
// leaves recent ones alone. The returned count matches drops.
//
// RED: testdbsupport.SweepOrphanDBs does not yet exist — this should
// compile-fail with "undefined: testdbsupport.SweepOrphanDBs".
func TestSweepOrphanDBs_DropsOldLeavesRecent(t *testing.T) {
	admin := adminDBOrSkip(t)

	// "Old" — unixnano 2 hours ago. Counter values are arbitrary but unique
	// across the test to avoid colliding with any real swept name.
	oldNS := time.Now().Add(-2 * time.Hour).UnixNano()
	recentNS := time.Now().UnixNano()

	oldName := helperBuildMarkerName("brain_sweep_old_test", oldNS, 1001)
	recentName := helperBuildMarkerName("brain_sweep_recent_test", recentNS, 1002)

	createDB(t, admin, oldName)
	createDB(t, admin, recentName)

	dropped, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour)
	if err != nil {
		t.Fatalf("SweepOrphanDBs: %v", err)
	}
	// Report the count for diagnostics but do not gate the test on it — other
	// pre-existing orphans on a shared cluster can inflate the count without
	// indicating a bug. The existence checks below are the authoritative
	// assertions: oldName must be gone, recentName must remain.
	t.Logf("SweepOrphanDBs dropped %d database(s)", dropped)

	if dbExists(t, admin, oldName) {
		t.Errorf("old DB %q still exists after sweep", oldName)
	}
	if !dbExists(t, admin, recentName) {
		t.Errorf("recent DB %q was dropped — sweep was too aggressive", recentName)
	}
}

// TestSweepOrphanDBs_OnlyBrainPrefix pins that the sweep ignores DBs not
// matching the brain_* prefix, even when their name's encoded timestamp is
// ancient. This guards against accidental nukes of e.g. the "postgres" DB
// or app-owned databases that happen to live on the same cluster.
func TestSweepOrphanDBs_OnlyBrainPrefix(t *testing.T) {
	admin := adminDBOrSkip(t)

	// Non-brain_* prefix; encoded timestamp ancient. Should be untouched.
	oldNS := time.Now().Add(-2 * time.Hour).UnixNano()
	otherName := helperBuildName("notbrain_sweep_test", oldNS, 2001)
	createDB(t, admin, otherName)

	if _, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour); err != nil {
		t.Fatalf("SweepOrphanDBs: %v", err)
	}

	if !dbExists(t, admin, otherName) {
		t.Errorf("non-brain DB %q was dropped — sweep ignored prefix filter", otherName)
	}
}

// TestSweepOrphanDBs_BestEffortOnUndroppable pins that the sweep is
// best-effort: if one DB cannot be dropped (e.g. due to an active
// connection — though FORCE should evict, we test resilience to a malformed
// or otherwise-stuck name by holding open a session against an orphan that's
// then targeted), the sweep continues past it and still drops the others.
//
// We cannot easily inject a true "undroppable" DB on Postgres ≥13 with
// WITH (FORCE) — that's the whole point. Instead, we assert the weaker
// observable contract: when given a mix of old DBs, the sweep does not
// abort early on any single failure; it returns the count of successful
// drops. To exercise the failure-tolerance code path without requiring a
// stuck DB, we seed two old orphans and assert both are dropped. A future
// fault-injection hook can extend this; for RED, the contract being pinned
// is "returns count, no error, drops what it can."
func TestSweepOrphanDBs_BestEffortReturnsCount(t *testing.T) {
	admin := adminDBOrSkip(t)

	oldNS1 := time.Now().Add(-3 * time.Hour).UnixNano()
	oldNS2 := time.Now().Add(-4 * time.Hour).UnixNano()
	a := helperBuildMarkerName("brain_sweep_be_a_test", oldNS1, 3001)
	b := helperBuildMarkerName("brain_sweep_be_b_test", oldNS2, 3002)
	createDB(t, admin, a)
	createDB(t, admin, b)

	dropped, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour)
	if err != nil {
		t.Fatalf("SweepOrphanDBs returned error (must be best-effort): %v", err)
	}
	if dropped < 2 {
		t.Fatalf("expected at least 2 drops, got %d", dropped)
	}
	if dbExists(t, admin, a) {
		t.Errorf("orphan %q not dropped", a)
	}
	if dbExists(t, admin, b) {
		t.Errorf("orphan %q not dropped", b)
	}
}

// TestSweepOrphanDBs_LeavesUnparseableNames pins that DBs whose name matches
// brain_* but does not match the expected "<prefix>_<pid>_<unixnano>_<counter>"
// shape are LEFT ALONE rather than being dropped indiscriminately. This is a
// safety contract: the sweep relies on parsing the unixnano portion to decide
// "old," so it must refuse to drop names it cannot age-check.
func TestSweepOrphanDBs_LeavesUnparseableNames(t *testing.T) {
	admin := adminDBOrSkip(t)

	// brain_-prefixed but not the expected shape (no numeric tail).
	weird := "brain_unparseable_human_named_test"
	createDB(t, admin, weird)

	if _, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour); err != nil {
		t.Fatalf("SweepOrphanDBs: %v", err)
	}

	if !dbExists(t, admin, weird) {
		t.Errorf("brain_*-prefixed but unparseable DB %q was dropped — sweep should leave names it cannot age-check", weird)
	}
}

// TestSweepOrphanDBs_LeavesNonMarkerBrainDBs pins the marker-segment safety
// property: a brain_*-prefixed DB whose name has the right underscore-shape
// (4+ segments, age-ok int64 in the unixnano slot) but lacks the "finchtest"
// sentinel marker must NOT be swept. This guards developer-local DBs and
// future feature DBs whose name shape might collide with the legacy contract.
//
// Concrete scenario: a developer running `brain` locally with a parallel DB
// like "brain_dev_dump_<old_unixnano>_v1" would, under the old contract, be
// silently dropped on the next TestMain sweep — the loopback guardrail does
// not help because loopback is exactly where dev DBs live.
//
// RED: today parseUnixNano accepts any 4+-segment name with a parseable
// year-2000+ int64 in the second-to-last slot. This test creates such a name
// (built via the legacy helperBuildName, which produces no marker) with an
// ancient timestamp and asserts the sweep leaves it alone. It will FAIL today
// because the current parseUnixNano happily age-checks and the sweep drops it.
func TestSweepOrphanDBs_LeavesNonMarkerBrainDBs(t *testing.T) {
	admin := adminDBOrSkip(t)

	// Brain-prefixed, 4 underscore-segments after the prefix, with an
	// age-ok int64 in the unixnano slot — but built via helperBuildName so
	// it lacks the "finchtest" marker. Counter chosen to avoid collisions
	// with other tests' synthesized names.
	oldNS := time.Now().Add(-2 * time.Hour).UnixNano()
	nonMarkerName := helperBuildName("brain_dev_dump", oldNS, 4001)

	// Sanity-check: the name must NOT contain the marker — otherwise this
	// test does not exercise the negative path.
	if strings.Contains(nonMarkerName, "_finchtest_") {
		t.Fatalf("test setup error: non-marker name unexpectedly contains marker: %q", nonMarkerName)
	}
	createDB(t, admin, nonMarkerName)

	if _, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour); err != nil {
		t.Fatalf("SweepOrphanDBs: %v", err)
	}

	if !dbExists(t, admin, nonMarkerName) {
		t.Errorf("non-marker brain DB %q was dropped — sweep must leave names that lack the %q sentinel marker (safety: developer-local DBs may collide with the legacy shape)",
			nonMarkerName, "finchtest")
	}
}

// TestSweepOrphanDBs_LeavesWrongCaseMarker pins case-sensitivity of the marker
// check: a brain_* DB whose name has the right underscore-shape but an
// incorrectly-cased marker (e.g. "finchTEST" or "FINCHTEST") must NOT be swept.
// This guards against the mutation of lowercasing the constant in sweep.go while
// leaving the format string in testdb.go intact (or vice-versa) — which would
// silently widen the sweep to incorrectly-cased names.
func TestSweepOrphanDBs_LeavesWrongCaseMarker(t *testing.T) {
	admin := adminDBOrSkip(t)

	oldNS := time.Now().Add(-2 * time.Hour).UnixNano()
	// Build a name that has the right shape but a wrong-case marker.
	wrongCaseName := fmt.Sprintf("brain_wrongcase_%s_%d_%d_%d", "finchTEST", 1, oldNS, 5001)

	// Sanity: must not accidentally contain the real marker.
	if strings.Contains(wrongCaseName, "_finchtest_") {
		t.Fatalf("test setup error: name unexpectedly contains lowercase marker: %q", wrongCaseName)
	}
	createDB(t, admin, wrongCaseName)

	if _, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour); err != nil {
		t.Fatalf("SweepOrphanDBs: %v", err)
	}

	if !dbExists(t, admin, wrongCaseName) {
		t.Errorf("wrong-case-marker brain DB %q was dropped — marker check must be case-sensitive (lowercase %q only)", wrongCaseName, "finchtest")
	}
}

// TestSweepOrphanDBs_LeavesMarkerInWrongPosition pins positional enforcement of
// the marker: the sentinel must appear at len(parts)-4, not elsewhere. A name
// like "brain_finchtest_x_<pid>_<unixnano>_<counter>" has the marker one
// position too early (at len-5), so it must be left alone.
func TestSweepOrphanDBs_LeavesMarkerInWrongPosition(t *testing.T) {
	admin := adminDBOrSkip(t)

	oldNS := time.Now().Add(-2 * time.Hour).UnixNano()
	// marker is one slot too early: prefix_finchtest_extra_pid_unixnano_counter
	// len(parts) = 7, len-4 = parts[3] = "1" (pid), not "finchtest".
	wrongPosnName := fmt.Sprintf("brain_finchtest_extra_%d_%d_%d", 1, oldNS, 6001)

	if !strings.Contains(wrongPosnName, "_finchtest_") {
		t.Fatalf("test setup error: name does not contain marker at all: %q", wrongPosnName)
	}
	createDB(t, admin, wrongPosnName)

	if _, err := testdbsupport.SweepOrphanDBs(testdbsupport.AdminURL(), 1*time.Hour); err != nil {
		t.Fatalf("SweepOrphanDBs: %v", err)
	}

	if !dbExists(t, admin, wrongPosnName) {
		t.Errorf("wrong-position-marker brain DB %q was dropped — marker must be at exactly position len(parts)-4, not earlier", wrongPosnName)
	}
}

// TestSweepOrphanDBs_GuardRejectsNonLoopback pins the production-cluster
// safety guardrail: SweepOrphanDBs must return an error when the DSN host is
// not localhost or 127.0.0.1 and FINCH_TEST_ALLOW_SWEEP is not set.
func TestSweepOrphanDBs_GuardRejectsNonLoopback(t *testing.T) {
	t.Setenv("FINCH_TEST_ALLOW_SWEEP", "")

	nonLoopbackDSN := "postgres://finch:finch@db.staging.example.com:5432/postgres?sslmode=disable"
	n, err := testdbsupport.SweepOrphanDBs(nonLoopbackDSN, 1*time.Hour)
	if err == nil {
		t.Fatal("SweepOrphanDBs: expected error for non-loopback host, got nil")
	}
	if n != 0 {
		t.Errorf("SweepOrphanDBs: expected 0 dropped on guard rejection, got %d", n)
	}
	// Error message should name the offending host and the opt-in env var.
	if !strings.Contains(err.Error(), "db.staging.example.com") {
		t.Errorf("error should name the offending host; got: %v", err)
	}
	if !strings.Contains(err.Error(), "FINCH_TEST_ALLOW_SWEEP") {
		t.Errorf("error should mention FINCH_TEST_ALLOW_SWEEP; got: %v", err)
	}
}

// TestSweepOrphanDBs_GuardAllowsNonLoopbackWithEnvVar pins that setting
// FINCH_TEST_ALLOW_SWEEP=1 bypasses the host check and allows the sweep to
// proceed (it will fail to connect to the fake host, but the guard itself
// must not be the cause of failure).
func TestSweepOrphanDBs_GuardAllowsNonLoopbackWithEnvVar(t *testing.T) {
	t.Setenv("FINCH_TEST_ALLOW_SWEEP", "1")

	nonLoopbackDSN := "postgres://finch:finch@db.staging.example.com:5432/postgres?sslmode=disable"
	// The sweep will fail to connect, but the error must NOT be the guard
	// rejection — it must be a connection/network error (guard was bypassed).
	_, err := testdbsupport.SweepOrphanDBs(nonLoopbackDSN, 1*time.Hour)
	if err != nil && strings.Contains(err.Error(), "FINCH_TEST_ALLOW_SWEEP") {
		t.Errorf("guard rejection fired despite FINCH_TEST_ALLOW_SWEEP=1; got: %v", err)
	}
	// err may be non-nil (connection refused / DNS failure) — that is fine;
	// the test only asserts the guard itself did not fire.
}

// TestSweepOrphanDBs_GuardLoopbackVariants pins that the host guard accepts
// all loopback representations: IPv4 (127.0.0.1), IPv6 (::1), and
// case-variant spellings of "localhost". Operators on IPv6-only rigs or with
// case-variant DSN typos must not be forced to disable the guard via
// FINCH_TEST_ALLOW_SWEEP=1.
func TestSweepOrphanDBs_GuardLoopbackVariants(t *testing.T) {
	t.Setenv("FINCH_TEST_ALLOW_SWEEP", "")

	loopbackDSNs := []string{
		"postgres://finch:finch@127.0.0.1:5432/postgres",
		"postgres://finch:finch@[::1]:5432/postgres",
		"postgres://finch:finch@LOCALHOST:5432/postgres",
	}
	for _, dsn := range loopbackDSNs {
		dsn := dsn
		t.Run(dsn, func(t *testing.T) {
			// The sweep will fail to connect, but the guard must not reject it.
			_, err := testdbsupport.SweepOrphanDBs(dsn, 1*time.Hour)
			if err != nil && strings.Contains(err.Error(), "refusing to sweep") {
				t.Errorf("guard rejected loopback DSN %q; got: %v", dsn, err)
			}
			// err may be non-nil (connection refused) — that is fine; only
			// guard rejections are forbidden here.
		})
	}
}
