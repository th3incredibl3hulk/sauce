package store

import (
	"context"
	"embed"
	"fmt"
	"io/fs"
	"log/slog"
	"sort"
	"strings"
)

//go:embed migrations/*.sql
var migrationsFS embed.FS

// RunMigrations applies all pending SQL migrations from the embedded
// migrations/ directory. It creates a schema_migrations tracking table if one
// doesn't exist, then executes each unapplied migration in filename-sorted
// order.
//
// Migration files may contain their own BEGIN/COMMIT blocks, so the runner
// executes each file directly on the pool rather than wrapping it in an
// additional transaction. The tracking record is inserted after successful
// execution.
func (s *PostgresStore) RunMigrations(ctx context.Context) error {
	// Ensure the tracking table exists.
	_, err := s.pool.Exec(ctx,
		`CREATE TABLE IF NOT EXISTS schema_migrations (
			filename   TEXT PRIMARY KEY,
			applied_at TIMESTAMPTZ DEFAULT NOW()
		)`)
	if err != nil {
		return fmt.Errorf("create schema_migrations table: %w", err)
	}

	// Read all .sql files from the embedded directory.
	entries, err := fs.ReadDir(migrationsFS, "migrations")
	if err != nil {
		return fmt.Errorf("read migrations dir: %w", err)
	}

	// Collect and sort filenames.
	var filenames []string
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".sql") {
			continue
		}
		filenames = append(filenames, e.Name())
	}
	sort.Strings(filenames)

	// Apply each migration that hasn't been recorded yet.
	for _, name := range filenames {
		var exists bool
		err := s.pool.QueryRow(ctx,
			`SELECT EXISTS(SELECT 1 FROM schema_migrations WHERE filename = $1)`,
			name).Scan(&exists)
		if err != nil {
			return fmt.Errorf("check migration %s: %w", name, err)
		}
		if exists {
			continue
		}

		sql, err := migrationsFS.ReadFile("migrations/" + name)
		if err != nil {
			return fmt.Errorf("read migration %s: %w", name, err)
		}

		slog.Info("applying migration", "file", name)

		// Execute the migration SQL directly on the pool. Many migration files
		// contain their own BEGIN/COMMIT, so we must not wrap them in another
		// transaction (Postgres treats a nested BEGIN as a no-op but COMMIT
		// would end the outer tx prematurely).
		if _, err := s.pool.Exec(ctx, string(sql)); err != nil {
			return fmt.Errorf("execute migration %s: %w", name, err)
		}

		// Record successful application.
		if _, err := s.pool.Exec(ctx,
			`INSERT INTO schema_migrations (filename) VALUES ($1)`, name); err != nil {
			return fmt.Errorf("record migration %s: %w", name, err)
		}

		slog.Info("migration applied", "file", name)
	}

	return nil
}
