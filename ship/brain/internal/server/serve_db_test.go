package server_test

import (
	"context"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/collibra/finch/internal/config"
	"github.com/collibra/finch/internal/server"
	"github.com/collibra/finch/internal/testdbsupport"
)

// waitForAutoMigrateComplete blocks until buf contains the "auto-migrate
// complete" slog line emitted by server.go immediately after MigrateUpWithPool
// returns. That line is a strict post-Up() barrier: goose's final
// getDBMaxVersion call (provider_run.go:189) has already returned by the time
// server.go writes it, so calling cancel() after this helper returns is
// race-free.
//
// Returns true if the line appeared before deadline, false otherwise (caller
// should t.Fatal). Polls every 25ms; also drains errCh so a premature Run
// exit is detected and reported immediately instead of timing out.
func waitForAutoMigrateComplete(t *testing.T, buf *syncBuffer, errCh <-chan error, deadline time.Duration) bool {
	t.Helper()
	end := time.Now().Add(deadline)
	for time.Now().Before(end) {
		if strings.Contains(buf.String(), "auto-migrate complete") {
			return true
		}
		select {
		case err := <-errCh:
			t.Fatalf("server.Run returned before auto-migrate complete: %v", err)
		case <-time.After(testPollInterval):
		}
	}
	return false
}

func withFreshServeDB(t *testing.T, fn func(connString string)) {
	t.Helper()
	testdbsupport.WithFreshDB(t, "brain_srv_test", fn)
}

// TestRun_FailsOnBadDatabaseURL verifies that server.Run returns an error
// before binding when BRAIN_DATABASE_URL points at an unreachable database.
// The loopback/secret guards pass; the pool ping must catch the bad URL.
func TestRun_FailsOnBadDatabaseURL(t *testing.T) {
	t.Parallel()

	// Port 9 (discard) is unreachable as a Postgres server — connection will
	// be refused or immediately closed before a ping can succeed.
	cfg := &config.Config{
		Addr:                  "127.0.0.1:0",
		DatabaseURL:           "postgres://finch:finch@localhost:9/brain?sslmode=disable&connect_timeout=1",
		BirdBrainSharedSecret: "test-secret-with-enough-bytes",
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	err := server.Run(ctx, cfg, slog.New(slog.NewTextHandler(io.Discard, nil)))
	if err == nil {
		t.Fatal("Run: expected error for unreachable database, got nil")
	}
}

// TestRun_AutoMigrate verifies that when cfg.AutoMigrate is true, server.Run
// applies all pending migrations before starting the HTTP listener. The test
// waits for the "auto-migrate complete" slog line (emitted by server.go
// immediately after MigrateUpWithPool returns) before cancelling the server
// context. This is a strict post-Up() barrier: goose's final getDBMaxVersion
// call is complete by the time that line is written, so cancel() cannot race
// it (fixes sauce-chf).
//
// Skips when Postgres is unreachable — same pattern as migrations_test.go.
func TestRun_AutoMigrate(t *testing.T) {
	t.Parallel()
	withFreshServeDB(t, func(connString string) {
		cfg := &config.Config{
			// Use a free OS port so the listener doesn't conflict.
			Addr:                  "127.0.0.1:0",
			DatabaseURL:           connString,
			AutoMigrate:           true,
			BirdBrainSharedSecret: "test-secret-with-enough-bytes",
		}

		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()

		// Capture slog output so waitForAutoMigrateComplete can scan for
		// the "auto-migrate complete" barrier line.
		logBuf := &syncBuffer{}
		logger := slog.New(slog.NewTextHandler(logBuf, nil))

		errCh := make(chan error, 1)
		go func() {
			errCh <- server.Run(ctx, cfg, logger)
		}()

		// Wait for the post-migration log line before cancelling. This
		// ensures we do not race goose's final getDBMaxVersion query.
		if !waitForAutoMigrateComplete(t, logBuf, errCh, testAutoMigrateDeadline) {
			cancel()
			<-errCh
			t.Fatalf("never observed 'auto-migrate complete' log within %s; output:\n%s", testAutoMigrateDeadline, logBuf.String())
		}

		// Migration confirmed complete; tear the server down cleanly.
		cancel()
		if err := <-errCh; err != nil {
			t.Fatalf("Run: unexpected error: %v", err)
		}
	})
}

// TestRun_AutoMigrate_NoCancelRaceWithGooseFinalQuery pins the corrected
// synchronization contract for tests that bring up server.Run with
// AutoMigrate=true.
//
// Bug being guarded against (sauce-chf):
//
// goose v3.27.0 unconditionally invokes getDBMaxVersion(ctx, conn) at the very
// end of provider_run.go's Up() loop, AFTER all migration tx.Commit() calls
// complete (provider_run.go:189-198). That final query is logging-only — its
// result is just emitted via the goose logger — but the call is still gated by
// the live ctx and is reachable on every successful Up().
//
// The previous TestRun_AutoMigrate cancelled the server context as soon as
// goose_db_version rows became visible (committed). Rows commit on the inner
// tx.Commit(); they appear well before goose's outer getDBMaxVersion runs.
// So cancel() landed inside that final query ~1 in 3 full-parallel runs, and
// surfaced as `auto-migrate: failed to get latest version: context canceled`
// from server.Run.
//
// The fix is to gate cancellation on a signal that fires strictly AFTER
// MigrateUpWithPool returns — i.e., after Up()'s outer call (and thus the
// final getDBMaxVersion) is complete. server.go logs "auto-migrate complete"
// on the very next line after MigrateUpWithPool returns, which makes that
// log line a perfect post-Up() barrier. The HTTP listener bind on the next
// line is an even later barrier, but waiting on the listener requires a
// reachable port and an HTTP probe; the log-line approach is simpler and
// still race-free.
//
// This test runs the full Run -> auto-migrate -> cancel cycle multiple times
// in a tight loop on a single fresh database. Re-running with t.Parallel
// elsewhere amplifies any residual race. The contract: no iteration may
// produce a `context canceled` error from auto-migrate.
//
// Skips when Postgres is unreachable — same pattern as migrations_test.go.
func TestRun_AutoMigrate_NoCancelRaceWithGooseFinalQuery(t *testing.T) {
	t.Parallel()

	const iterations = 5

	// Inner subtests run sequentially (no t.Parallel inside) — this is
	// intentional. The fix is a log-line synchronization barrier, not a
	// timing-sensitive race window, so sequential iterations are sufficient to
	// verify the contract: each iteration waits deterministically on the
	// "auto-migrate complete" line before cancelling, making concurrency
	// unnecessary to amplify any residual race.
	for i := 0; i < iterations; i++ {
		i := i
		t.Run("iter", func(t *testing.T) {
			withFreshServeDB(t, func(connString string) {
				cfg := &config.Config{
					Addr:                  "127.0.0.1:0",
					DatabaseURL:           connString,
					AutoMigrate:           true,
					BirdBrainSharedSecret: "test-secret-with-enough-bytes",
				}

				ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
				defer cancel()

				// Capture the slog output so we can wait for the
				// "auto-migrate complete" log line — emitted by server.go
				// on the line immediately after MigrateUpWithPool returns.
				// That message is a strict post-Up() barrier: by the time
				// the line is written, goose's final getDBMaxVersion has
				// already returned. Using it as the cancel trigger removes
				// the race window where cancel landed inside that final
				// query under the previous goose-row-poll approach.
				logBuf := &syncBuffer{}
				logger := slog.New(slog.NewTextHandler(logBuf, nil))

				errCh := make(chan error, 1)
				go func() {
					errCh <- server.Run(ctx, cfg, logger)
				}()

				// Poll for the post-migration log line via the shared
				// helper. If GREEN regresses the sync mechanism (e.g. by
				// re-introducing a cancel that fires before
				// MigrateUpWithPool returns), this barrier stops working
				// and the assertion below catches the race.
				if !waitForAutoMigrateComplete(t, logBuf, errCh, testAutoMigrateDeadline) {
					cancel()
					<-errCh
					t.Fatalf("iter %d: never observed 'auto-migrate complete' log within %s; output:\n%s", i, testAutoMigrateDeadline, logBuf.String())
				}

				// Migration is complete; safe to cancel without racing
				// goose's final getDBMaxVersion query.
				cancel()
				if err := <-errCh; err != nil {
					t.Fatalf("iter %d: server.Run returned unexpected error after migration complete: %v", i, err)
				}

				// Defensive — the bug surfaced as exactly this string from
				// goose dialects.go:138's wrap of GetLatestVersion. If a
				// future regression re-introduces that race, the captured
				// log will contain it; pin against that fingerprint.
				if got := logBuf.String(); strings.Contains(got, "failed to get latest version: context canceled") {
					t.Fatalf("iter %d: detected goose getDBMaxVersion race fingerprint in logs:\n%s", i, got)
				}
			})
		})
	}
}
