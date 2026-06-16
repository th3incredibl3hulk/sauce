// Package db provides goose migration helpers for the Brain.
//
// The schema itself is owned by a separate bead (sauce-2bp). This package
// just wires goose against the embedded migrations/ filesystem so that
// `brain migrate up|down` works once SQL files land there.
package db

import (
	"context"
	"database/sql"
	"fmt"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"

	"github.com/collibra/finch/migrations"
)

// MigrateUp applies all pending migrations using a fresh connection — used by
// the `brain migrate up` CLI when no pool exists yet.
func MigrateUp(ctx context.Context, connString string) error {
	return withFreshConn(connString, func(p *goose.Provider) error {
		_, err := p.Up(ctx)
		return err
	})
}

// MigrateDown rolls back the most recent migration using a fresh connection.
func MigrateDown(ctx context.Context, connString string) error {
	return withFreshConn(connString, func(p *goose.Provider) error {
		_, err := p.Down(ctx)
		return err
	})
}

// MigrateUpWithPool applies pending migrations through an already-open pgxpool.
// `brain serve` uses this when BRAIN_AUTO_MIGRATE is enabled so the startup ping
// success and the migration share the same connection path — no second dial,
// no second TLS handshake, and pool credentials don't surface twice.
//
// stdlib.OpenDBFromPool returns a *sql.DB that hands out connections from the
// underlying pgxpool. Closing the returned *sql.DB only releases the wrapper;
// the pool itself stays open and continues serving handler traffic.
func MigrateUpWithPool(ctx context.Context, pool *pgxpool.Pool) error {
	db := stdlib.OpenDBFromPool(pool)
	defer func() { _ = db.Close() }()
	return runProvider(db, func(p *goose.Provider) error {
		_, err := p.Up(ctx)
		return err
	})
}

func withFreshConn(connString string, fn func(*goose.Provider) error) error {
	conn, err := sql.Open("pgx", connString)
	if err != nil {
		return fmt.Errorf("open migration connection: %w", err)
	}
	defer func() { _ = conn.Close() }()
	return runProvider(conn, fn)
}

func runProvider(db *sql.DB, fn func(*goose.Provider) error) error {
	provider, err := goose.NewProvider(goose.DialectPostgres, db, migrations.FS)
	if err != nil {
		return fmt.Errorf("create goose provider: %w", err)
	}
	return fn(provider)
}

// MigrationCount returns the number of SQL migration files embedded in this
// binary. Use this instead of a hardcoded literal in tests so that adding a
// new migration doesn't require a separate test update.
func MigrationCount() int {
	entries, _ := migrations.FS.ReadDir(".")
	n := 0
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".sql") {
			n++
		}
	}
	return n
}
