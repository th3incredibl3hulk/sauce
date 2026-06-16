package server_test

import (
	"context"
	"io"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/collibra/finch/internal/config"
	"github.com/collibra/finch/internal/server"
	"github.com/collibra/finch/internal/testdbsupport"
)

// CRITIC FINDINGS 3 & 4 (RED phase) — integration coverage between env vars,
// config.Load(), and the live pgxpool.Pool that server.Run constructs.
//
// The existing tests are independent: config_test.go verifies env -> Config
// fields; pool_test.go verifies PoolConfig -> *pgxpool.Pool. Nothing today
// catches a regression that drops a field at the boundary in server.go where
// config.Config -> db.PoolConfig is constructed (server.go:55-58). A refactor
// that, say, forgets to copy MaxConnIdleTime onto the PoolConfig literal
// would still pass every existing test in CI.
//
// These tests close that loop: drive env -> Load -> Run -> live pool, then
// assert the pool's Config() reflects the env values. They also verify the
// pool sizes are logged at startup (Finding 4) so an operator can see what
// the running process actually applied — including catching misnamed
// env vars (e.g. BRAIN_DB_MAXCONNS=50 typo) which would silently use the
// default with no log evidence today.

// poolObserver is the test-side handle for observing the *pgxpool.Pool that
// server.Run opens. GREEN will need to expose a way to capture this
// (e.g. a package-level test hook server.SetTestPoolHook(fn), or an optional
// callback on Run, or extracting a server.OpenPool helper that Run calls).
//
// The exact mechanism is a GREEN decision; this test asserts the contract:
// the pool used by Run must be observable from a test, and its Config() must
// reflect the env-var-driven values.
type poolObserver struct {
	mu   sync.Mutex
	pool *pgxpool.Pool
}

func (po *poolObserver) capture(p *pgxpool.Pool) {
	po.mu.Lock()
	defer po.mu.Unlock()
	po.pool = p
}

func (po *poolObserver) get() *pgxpool.Pool {
	po.mu.Lock()
	defer po.mu.Unlock()
	return po.pool
}

// TestRun_PoolReflectsEnvVars exercises the env -> Load() -> Run -> live pool
// path. With BRAIN_DB_MAX_CONNS=7 / BRAIN_DB_MAX_CONN_LIFETIME=2m /
// BRAIN_DB_MAX_CONN_IDLE_TIME=1m set in the environment, the pool that Run
// constructs MUST report those exact values from pool.Config().
//
// This is the "did the env var actually reach the pool?" check that nothing
// in the suite covers today.
func TestRun_PoolReflectsEnvVars(t *testing.T) {
	// t.Setenv forbids parallel; that's fine — env mutation is process-global.
	testdbsupport.WithFreshDB(t, "brain_run_pool_env_test", func(connString string) {
		// Force the pool sizes via the same env vars an operator would use.
		t.Setenv("FINCH_BRAIN_ADDR", "127.0.0.1:0")
		t.Setenv("BRAIN_DATABASE_URL", connString)
		t.Setenv("BIRD_BRAIN_SHARED_SECRET", "test-secret-with-enough-bytes")
		t.Setenv("BRAIN_DB_MAX_CONNS", "7")
		t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", "2m")
		t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "1m")

		cfg, err := config.Load()
		if err != nil {
			t.Fatalf("config.Load: %v", err)
		}

		// Set up the pool observer. GREEN will plumb this through; the exact
		// API is open. Using a package-level hook keeps the production
		// signature unchanged and matches the "test seam" pattern used in
		// other Go projects.
		obs := &poolObserver{}
		prev := server.SetTestPoolHook(obs.capture)
		t.Cleanup(func() { server.SetTestPoolHook(prev) })

		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()

		errCh := make(chan error, 1)
		go func() {
			errCh <- server.Run(ctx, cfg, slog.New(slog.NewTextHandler(io.Discard, nil)))
		}()

		// Wait for the hook to fire (pool opened) before inspecting.
		// Use a select-based poll so a premature Run exit is caught
		// immediately rather than waiting out the full 10s deadline.
		deadline := time.Now().Add(10 * time.Second)
		var pool *pgxpool.Pool
		for time.Now().Before(deadline) {
			if pool = obs.get(); pool != nil {
				break
			}
			select {
			case err := <-errCh:
				t.Fatalf("server.Run returned before pool hook fired: %v", err)
			case <-time.After(testPollInterval):
			}
		}
		if pool == nil {
			cancel()
			<-errCh
			t.Fatal("server.Run did not invoke the pool hook within 10s; cannot inspect live pool")
		}

		got := pool.Config()
		if got.MaxConns != 7 {
			t.Errorf("live pool MaxConns: got %d, want 7 (from BRAIN_DB_MAX_CONNS)", got.MaxConns)
		}
		if got.MaxConnLifetime != 2*time.Minute {
			t.Errorf("live pool MaxConnLifetime: got %v, want %v (from BRAIN_DB_MAX_CONN_LIFETIME)",
				got.MaxConnLifetime, 2*time.Minute)
		}
		if got.MaxConnIdleTime != 1*time.Minute {
			t.Errorf("live pool MaxConnIdleTime: got %v, want %v (from BRAIN_DB_MAX_CONN_IDLE_TIME)",
				got.MaxConnIdleTime, 1*time.Minute)
		}

		// Tear down cleanly so the deferred Close runs.
		cancel()
		if err := <-errCh; err != nil {
			t.Fatalf("server.Run: unexpected error: %v", err)
		}
	})
}

// TestRun_LogsConfiguredPoolSizes verifies the operator can confirm the
// running process's actual pool config from logs. This is the diagnostic
// for misnamed env vars (e.g. BRAIN_DB_MAXCONNS=50 typo silently using the
// default) — without a startup log line, the operator has no in-process
// confirmation of what value the pool applied.
//
// Asserts a log line that names "max_conns", "max_conn_lifetime", and
// "max_conn_idle_time" keys (matching the field names; mirroring slog's
// snake-case-from-Go-camelCase convention used elsewhere in the codebase).
// The exact level/message is left to GREEN; this test only asserts the
// keys appear and the configured values are emitted as the corresponding
// values, not the defaults.
func TestRun_LogsConfiguredPoolSizes(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_run_pool_log_test", func(connString string) {
		t.Setenv("FINCH_BRAIN_ADDR", "127.0.0.1:0")
		t.Setenv("BRAIN_DATABASE_URL", connString)
		t.Setenv("BIRD_BRAIN_SHARED_SECRET", "test-secret-with-enough-bytes")
		t.Setenv("BRAIN_DB_MAX_CONNS", "9")
		t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", "3m")
		t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "90s")
		t.Setenv("FINCH_LOG_FORMAT", "json")

		cfg, err := config.Load()
		if err != nil {
			t.Fatalf("config.Load: %v", err)
		}

		// Capture log output via a buffer-backed JSON handler. Use a mutex
		// because slog handlers may be called concurrently from goroutines
		// inside Run (request handlers, background tasks).
		buf := &syncBuffer{}
		logger := slog.New(slog.NewJSONHandler(buf, &slog.HandlerOptions{Level: slog.LevelDebug}))

		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()

		errCh := make(chan error, 1)
		go func() {
			errCh <- server.Run(ctx, cfg, logger)
		}()

		// Poll the buffer until the pool-config log line shows up. We expect
		// it shortly after the pool opens, well before the listener binds.
		// Use a select-based poll so a premature Run exit is caught
		// immediately rather than waiting out the full 5s deadline.
		deadline := time.Now().Add(5 * time.Second)
		for time.Now().Before(deadline) {
			if output := buf.String(); strings.Contains(output, "max_conns") &&
				strings.Contains(output, "max_conn_lifetime") &&
				strings.Contains(output, "max_conn_idle_time") {
				break
			}
			select {
			case err := <-errCh:
				t.Fatalf("server.Run returned before pool-config log line appeared: %v", err)
			case <-time.After(testPollInterval):
			}
		}

		// Tear down before asserting so a missed log doesn't leak the goroutine.
		cancel()
		// Capture the Run error for diagnostics before asserting on log content.
		if err := <-errCh; err != nil {
			t.Logf("server.Run returned (may be benign cancel): %v", err)
		}

		// Re-read the buffer after Run has fully exited to capture any log
		// lines written between the last poll iteration and server shutdown.
		output := buf.String()

		if !strings.Contains(output, "max_conns") {
			t.Errorf("log output missing 'max_conns' key; got:\n%s", output)
		}
		if !strings.Contains(output, "max_conn_lifetime") {
			t.Errorf("log output missing 'max_conn_lifetime' key; got:\n%s", output)
		}
		if !strings.Contains(output, "max_conn_idle_time") {
			t.Errorf("log output missing 'max_conn_idle_time' key; got:\n%s", output)
		}
		// The log must reflect the CONFIGURED values, not defaults — this is
		// what catches the BRAIN_DB_MAXCONNS typo case where the operator's
		// intent silently fell back to the default.
		if !strings.Contains(output, `"max_conns":9`) {
			t.Errorf("log output should record max_conns=9 (the configured value); got:\n%s", output)
		}
		// Assert the configured duration values are also emitted — mutations to
		// max_conn_lifetime or max_conn_idle_time log emission would slip past
		// without these checks. slog encodes time.Duration as nanoseconds (int64)
		// in JSON: 3m = 180000000000 ns, 90s = 90000000000 ns.
		if !strings.Contains(output, `"max_conn_lifetime":180000000000`) {
			t.Errorf("log output should record max_conn_lifetime=180000000000ns (3m, from BRAIN_DB_MAX_CONN_LIFETIME=3m); got:\n%s", output)
		}
		if !strings.Contains(output, `"max_conn_idle_time":90000000000`) {
			t.Errorf("log output should record max_conn_idle_time=90000000000ns (90s, from BRAIN_DB_MAX_CONN_IDLE_TIME=90s); got:\n%s", output)
		}
	})
}
