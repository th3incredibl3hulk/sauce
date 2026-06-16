package db

import (
	"context"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// PoolConfig holds optional pgxpool tunable overrides. Zero values mean
// "don't override" — pgxpool's own defaults are preserved for any field
// that is left at its zero value.
type PoolConfig struct {
	// MaxConns is the maximum number of connections in the pool.
	// Zero means use pgxpool's default (max(4, runtime.NumCPU)).
	MaxConns int32

	// MaxConnLifetime is the maximum total lifetime of a connection.
	// Zero means use pgxpool's default (1h).
	MaxConnLifetime time.Duration

	// MaxConnIdleTime is the maximum idle time of a connection.
	// Zero means use pgxpool's default (30m).
	MaxConnIdleTime time.Duration
}

// NewPool opens a *pgxpool.Pool against connString and pings the database to
// confirm connectivity. The ping uses a short timeout (5 s) so a misconfigured
// BRAIN_DATABASE_URL causes `brain serve` to fail fast — before the HTTP
// listener binds — rather than succeeding silently and then erroring on the
// first query.
//
// Callers must call Pool.Close() when done (server.Run does this on shutdown).
// NewPool is a thin wrapper over NewPoolWithConfig with a zero-value PoolConfig
// (preserves pgxpool defaults).
func NewPool(ctx context.Context, connString string) (*pgxpool.Pool, error) {
	return NewPoolWithConfig(ctx, connString, PoolConfig{})
}

// NewPoolWithConfig opens a *pgxpool.Pool against connString, applies any
// non-zero fields from cfg, and pings the database to confirm connectivity.
// Zero-value fields in cfg are left at pgxpool's own defaults.
func NewPoolWithConfig(ctx context.Context, connString string, cfg PoolConfig) (*pgxpool.Pool, error) {
	parsed, err := pgxpool.ParseConfig(connString)
	if err != nil {
		return nil, fmt.Errorf("parse pool config: %w", err)
	}

	if cfg.MaxConns > 0 {
		parsed.MaxConns = cfg.MaxConns
	}
	if cfg.MaxConnLifetime > 0 {
		parsed.MaxConnLifetime = cfg.MaxConnLifetime
	}
	if cfg.MaxConnIdleTime > 0 {
		parsed.MaxConnIdleTime = cfg.MaxConnIdleTime
	}

	pool, err := pgxpool.NewWithConfig(ctx, parsed)
	if err != nil {
		return nil, fmt.Errorf("open pool: %w", err)
	}

	pingCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := pool.Ping(pingCtx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("ping database: %w", err)
	}

	return pool, nil
}
