// Package server runs the Brain HTTP listener.
package server

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/config"
	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/embed"
	"github.com/collibra/finch/internal/overlay"
)

// testPoolHook is a test-only seam. Production code must not set this.
// Installed via SetTestPoolHook; called once after the pool opens (and after
// auto-migrate completes when AutoMigrate=true).
var testPoolHook atomic.Pointer[func(*pgxpool.Pool)]

// SetTestPoolHook installs hook fn (or nil to clear) and returns the previous
// value, so callers can restore prior state via t.Cleanup. The atomic.Pointer
// guarantees individual Load/Store ops are race-free, but concurrent install
// callers can corrupt the prev-restore protocol — callers must externally
// serialize concurrent SetTestPoolHook usage (current callers do this via
// t.Setenv, which forbids t.Parallel).
//
// The hook fires after auto-migrate completes (when AutoMigrate=true) or
// immediately after pool open (when AutoMigrate=false). Either way, the schema
// is in its post-migration state when the hook runs.
//
// Callers should capture the previous value and restore it in t.Cleanup:
//
//	prev := server.SetTestPoolHook(myHook)
//	t.Cleanup(func() { server.SetTestPoolHook(prev) })
//
// Test-only seam — production code must not call this.
func SetTestPoolHook(fn func(*pgxpool.Pool)) func(*pgxpool.Pool) {
	var prev func(*pgxpool.Pool)
	if p := testPoolHook.Load(); p != nil {
		prev = *p
	}
	if fn == nil {
		testPoolHook.Store(nil)
	} else {
		testPoolHook.Store(&fn)
	}
	return prev
}

// Run starts the HTTP server, blocks until SIGINT/SIGTERM, then drains.
//
// Startup sequence (all steps happen before the HTTP listener binds):
//  1. Validate address (loopback only) and shared secret (non-empty).
//  2. Open a pgxpool.Pool against cfg.DatabaseURL and ping the database.
//     A bad BRAIN_DATABASE_URL causes a fast failure here rather than an error
//     on the first real query.
//  3. If cfg.AutoMigrate is true, run goose MigrateUp. This is off by default;
//     see Config.AutoMigrate for the rationale.
//  4. Bind the TCP listener and start serving.
//
// On shutdown (SIGINT/SIGTERM), the HTTP server drains in-flight requests
// (10 s grace), then the pool is closed.
func Run(ctx context.Context, cfg *config.Config, logger *slog.Logger) error {
	ctx, stop := signal.NotifyContext(ctx, syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	// Refuse to bind before any net.Listen call. Brain has no auth other
	// than the shared secret and must never bind to a non-loopback iface.
	if err := EnsureLoopbackAddr(cfg.Addr); err != nil {
		return err
	}
	if cfg.BirdBrainSharedSecret == "" {
		return fmt.Errorf("refusing to start: BIRD_BRAIN_SHARED_SECRET env var is empty; Brain has no other auth and will not bind unauthenticated")
	}

	// Open and ping the database pool. Fail fast so a misconfigured
	// BRAIN_DATABASE_URL is caught at startup, not on the first request.
	//
	// int32 cast: config.Load enforces 1 ≤ cfg.DBMaxConns ≤ math.MaxInt32 via
	// parseStrictPositiveInt, so the narrowing cast here is safe. Values
	// outside that range are rejected at load time with a named error before
	// this code is ever reached.
	pool, err := db.NewPoolWithConfig(ctx, cfg.DatabaseURL, db.PoolConfig{
		MaxConns:        int32(cfg.DBMaxConns), //nolint:gosec // Load bounds-checks [1, MaxInt32]
		MaxConnLifetime: cfg.DBMaxConnLifetime,
		MaxConnIdleTime: cfg.DBMaxConnIdleTime,
	})
	if err != nil {
		return fmt.Errorf("database: %w", err)
	}
	defer pool.Close()

	// Emit pool configuration at startup so operators can confirm the running
	// process applied the env-var-driven values (catches typos like
	// BRAIN_DB_MAXCONNS=50 that silently fall back to the default).
	poolCfg := pool.Config()
	logger.Info("pool configured",
		"max_conns", poolCfg.MaxConns,
		"max_conn_lifetime", poolCfg.MaxConnLifetime,
		"max_conn_idle_time", poolCfg.MaxConnIdleTime,
	)

	// Optional auto-migration. Off by default — see Config.AutoMigrate.
	// Production deploys should use `brain migrate up` as a pre-deploy step
	// to avoid races between multiple replicas migrating simultaneously.
	if cfg.AutoMigrate {
		// Reuse the open pool for migrations rather than opening a second
		// independent sql.DB — keeps connection paths and credential surface
		// to a single source.
		logger.Info("auto-migrate enabled; running MigrateUp")
		if err := db.MigrateUpWithPool(ctx, pool); err != nil {
			return fmt.Errorf("auto-migrate: %w", err)
		}
		// NOTE: "auto-migrate complete" is a load-bearing string — serve_db_test.go's
		// waitForAutoMigrateComplete scans for it as a post-Up() sync barrier
		// (sauce-chf). Do not rename or remove without updating the test.
		logger.Info("auto-migrate complete")
	}

	// Invoke the test seam if set. Runs after auto-migrate (when AutoMigrate=true)
	// so the schema is fully applied when the hook executes. Runs before the
	// listener binds so tests can inspect the live pool immediately.
	if p := testPoolHook.Load(); p != nil {
		(*p)(pool)
	}

	// Bind before logging so the "listening" line is a truthful readiness
	// signal — not an optimistic claim that races ListenAndServe's return.
	ln, err := net.Listen("tcp", cfg.Addr)
	if err != nil {
		return fmt.Errorf("bind %s: %w", cfg.Addr, err)
	}
	logger.Info("brain listening", "addr", ln.Addr().String())

	noteStore := db.NewNoteStore(pool)

	router := api.NewRouterWithSchemaChecker(cfg.BirdBrainSharedSecret, db.NewProjectStore(pool), noteStore, db.NewMCPServerStore(pool), db.NewMCPCallLogStore(pool), db.NewPoolSchemaChecker(pool))

	if cfg.AnthropicAPIKey != "" {
		adapted := &overlay.StoreAdapter{Inner: noteStore}
		embedAdapter := &overlay.EmbeddingStoreAdapter{Inner: noteStore}
		runner := overlay.NewRunner(adapted, db.NewProjectStore(pool), cfg.AnthropicAPIKey, logger)

		embedClient := embed.NewClient(cfg.EmbedURL)
		if embedClient.Healthy(ctx) {
			runner.SetEmbedder(embedClient, embedAdapter)
			logger.Info("embedding sidecar connected", "url", cfg.EmbedURL)
		} else {
			logger.Warn("embedding sidecar not reachable, concept relation discovery disabled", "url", cfg.EmbedURL)
		}

		router.Group(func(r chi.Router) {
			r.Use(api.RequireSharedSecret(cfg.BirdBrainSharedSecret))
			r.Use(api.RequireTenant)
			r.Post("/v1/projects/{pid}/notes/{nid}/distill", runner.Handler())
			r.Post("/v1/projects/{pid}/distill-batch", runner.BatchHandler())
			r.Post("/v1/projects/{pid}/dedup", runner.DedupHandler())
		})
		logger.Info("overlay extraction enabled")
	} else {
		logger.Warn("ANTHROPIC_API_KEY not set, overlay extraction disabled")
	}

	srv := &http.Server{
		Handler:           router,
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      300 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	errCh := make(chan error, 1)
	go func() {
		if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errCh <- err
			return
		}
		errCh <- nil
	}()

	select {
	case <-ctx.Done():
		logger.Info("shutdown signal received")
	case err := <-errCh:
		if err != nil {
			return err
		}
		return nil
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		logger.Error("shutdown", "error", err)
		return err
	}
	logger.Info("brain stopped")
	return nil
}
