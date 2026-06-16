package db_test

import (
	"context"
	"database/sql"
	"testing"

	_ "github.com/jackc/pgx/v5/stdlib"

	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/testdbsupport"
)

func TestMigrationsApplyAndRollBack(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_mig_test", func(connString string) {
		ctx := context.Background()

		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}

		conn, err := sql.Open("pgx", connString)
		if err != nil {
			t.Fatalf("open: %v", err)
		}
		defer conn.Close()

		assertTablesExist(t, conn, []string{
			"projects", "notes", "edges", "sources", "mcp_servers", "mcp_call_log",
		})
		assertExtension(t, conn, "vector")
		assertGINIndexOnNotes(t, conn)
		assertEdgesUnique(t, conn)
		assertMCPServersCompositePK(t, conn)
		assertProjectsTenantIDHasNoFK(t, conn)
		assertMCPServersServerIDCheck(t, conn)
		assertGooseVersion(t, conn, int64(db.MigrationCount()))

		// Roll all the way back. Each Down() reverses one migration.
		for i := 0; i < db.MigrationCount(); i++ {
			if err := db.MigrateDown(ctx, connString); err != nil {
				t.Fatalf("migrate down %d: %v", i, err)
			}
		}

		assertTablesAbsent(t, conn, []string{
			"projects", "notes", "edges", "sources", "mcp_servers", "mcp_call_log",
		})
	})
}

// ---------- assertions ----------

func assertTablesExist(t *testing.T, conn *sql.DB, names []string) {
	t.Helper()
	for _, name := range names {
		var got string
		err := conn.QueryRow(`
			SELECT table_name
			FROM information_schema.tables
			WHERE table_schema='public' AND table_name=$1`, name).Scan(&got)
		if err != nil {
			t.Errorf("table %q missing: %v", name, err)
		}
	}
}

func assertTablesAbsent(t *testing.T, conn *sql.DB, names []string) {
	t.Helper()
	for _, name := range names {
		var got string
		err := conn.QueryRow(`
			SELECT table_name
			FROM information_schema.tables
			WHERE table_schema='public' AND table_name=$1`, name).Scan(&got)
		if err != sql.ErrNoRows {
			t.Errorf("table %q still present after migrate down all (err=%v)", name, err)
		}
	}
}

func assertExtension(t *testing.T, conn *sql.DB, name string) {
	t.Helper()
	var got string
	err := conn.QueryRow(`SELECT extname FROM pg_extension WHERE extname=$1`, name).Scan(&got)
	if err != nil {
		t.Errorf("extension %q missing: %v", name, err)
	}
}

func assertGINIndexOnNotes(t *testing.T, conn *sql.DB) {
	t.Helper()
	var found bool
	err := conn.QueryRow(`
		SELECT EXISTS(
			SELECT 1 FROM pg_indexes
			WHERE schemaname='public'
			  AND tablename='notes'
			  AND indexdef ILIKE '%using gin%to_tsvector%'
		)`).Scan(&found)
	if err != nil || !found {
		t.Errorf("notes GIN tsvector index missing (found=%v err=%v)", found, err)
	}
}

func assertEdgesUnique(t *testing.T, conn *sql.DB) {
	t.Helper()
	// pg_constraint conkey lists column attnums; we check the constraint type
	// and the named columns directly via information_schema.
	var n int
	err := conn.QueryRow(`
		SELECT COUNT(*)
		FROM information_schema.table_constraints tc
		JOIN information_schema.constraint_column_usage ccu USING (constraint_name)
		WHERE tc.table_name='edges'
		  AND tc.constraint_type='UNIQUE'
		  AND ccu.column_name IN ('from_note','to_note','rel_type')`).Scan(&n)
	if err != nil || n != 3 {
		t.Errorf("edges UNIQUE(from_note,to_note,rel_type) missing: n=%d err=%v", n, err)
	}
}

func assertMCPServersCompositePK(t *testing.T, conn *sql.DB) {
	t.Helper()
	var n int
	err := conn.QueryRow(`
		SELECT COUNT(*)
		FROM information_schema.table_constraints tc
		JOIN information_schema.key_column_usage kcu USING (constraint_name)
		WHERE tc.table_name='mcp_servers'
		  AND tc.constraint_type='PRIMARY KEY'
		  AND kcu.column_name IN ('project_id','server_id')`).Scan(&n)
	if err != nil || n != 2 {
		t.Errorf("mcp_servers composite PK missing: n=%d err=%v", n, err)
	}
}

// projects.tenant_id must NOT have a FK constraint per ADR-003 (opaque
// Bird-minted handle, no cross-DB references possible anyway).
func assertProjectsTenantIDHasNoFK(t *testing.T, conn *sql.DB) {
	t.Helper()
	var n int
	err := conn.QueryRow(`
		SELECT COUNT(*)
		FROM information_schema.key_column_usage kcu
		JOIN information_schema.table_constraints tc USING (constraint_name)
		WHERE kcu.table_name='projects'
		  AND kcu.column_name='tenant_id'
		  AND tc.constraint_type='FOREIGN KEY'`).Scan(&n)
	if err != nil {
		t.Fatalf("introspect projects.tenant_id FKs: %v", err)
	}
	if n != 0 {
		t.Errorf("projects.tenant_id has %d FK constraint(s); ADR-003 requires zero", n)
	}
}

func assertMCPServersServerIDCheck(t *testing.T, conn *sql.DB) {
	t.Helper()
	var n int
	err := conn.QueryRow(`
		SELECT COUNT(*)
		FROM information_schema.table_constraints
		WHERE table_name='mcp_servers'
		  AND constraint_name='mcp_servers_server_id_check'
		  AND constraint_type='CHECK'`).Scan(&n)
	if err != nil || n != 1 {
		t.Errorf("mcp_servers_server_id_check constraint missing: n=%d err=%v", n, err)
	}
}

func assertGooseVersion(t *testing.T, conn *sql.DB, want int64) {
	t.Helper()
	var got int64
	err := conn.QueryRow(`SELECT MAX(version_id) FROM goose_db_version`).Scan(&got)
	if err != nil {
		t.Fatalf("read goose_db_version: %v", err)
	}
	if got != want {
		t.Errorf("goose version: got %d want %d", got, want)
	}
}
