package db_test

// mcp_servers_test.go — DB-level tests for ListMCPServers and
// UpdateMCPServer on *db.MCPServerStore.

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/testdbsupport"
)

// newMCPServersPool is the test harness for the mcp_servers store tests.
// It mirrors newMCPPool (mcp_explore_test.go) but is named separately so
// test DB names don't collide.
func newMCPServersPool(t *testing.T, prefix string, fn func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore)) {
	t.Helper()
	testdbsupport.WithFreshDB(t, prefix, func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)
		fn(ctx, pool, db.NewProjectStore(pool), db.NewMCPServerStore(pool))
	})
}

// ============================================================
// ListMCPServers synthesises defaults for a project with no rows
// ============================================================

func TestMCPServersStore_D1_SynthesisedDefaults(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d1", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d1-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		entries, err := ms.ListMCPServers(ctx, proj.ID, tenant)
		if err != nil {
			t.Fatalf("ListMCPServers: %v", err)
		}
		if len(entries) != 2 {
			t.Fatalf("D1: want 2 entries, got %d", len(entries))
		}
		for _, e := range entries {
			if e.Active {
				t.Errorf("D1: server %q: want active=false (default), got true", e.ServerID)
			}
			if e.Description != nil {
				t.Errorf("D1: server %q: want description=nil (default), got %q", e.ServerID, *e.Description)
			}
			if e.UpdatedAt != nil {
				t.Errorf("D1: server %q: want updated_at=nil (no DB row yet), got %v", e.ServerID, *e.UpdatedAt)
			}
		}
		if entries[0].ServerID != api.MCPServerIDExplore {
			t.Errorf("D1: want entries[0].server_id=%q, got %q", api.MCPServerIDExplore, entries[0].ServerID)
		}
		if entries[1].ServerID != api.MCPServerIDAdmin {
			t.Errorf("D1: want entries[1].server_id=%q, got %q", api.MCPServerIDAdmin, entries[1].ServerID)
		}
	})
}

// ============================================================
// ListMCPServers cross-tenant → ErrProjectNotFound
// (defense-in-depth: a regression that drops the SELECT 1 pre-flight
// would otherwise return synthesised defaults across tenants)
// ============================================================

func TestMCPServersStore_D1b_ListCrossTenant(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d1b", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()

		proj, err := ps.Create(ctx, tenantA, "d1b-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		_, err = ms.ListMCPServers(ctx, proj.ID, tenantB)
		if !errors.Is(err, api.ErrProjectNotFound) {
			t.Errorf("D1b: want ErrProjectNotFound for cross-tenant list, got %v", err)
		}
	})
}

// ============================================================
// ListMCPServers returns real rows when they exist
// ============================================================

func TestMCPServersStore_D2_RealRows(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d2", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d2-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Insert an explore row with active=true and a description.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active, description) VALUES ($1, $2, true, $3)`,
			proj.ID, "explore", "my explore",
		)
		if err != nil {
			t.Fatalf("insert explore row: %v", err)
		}
		// Insert an admin row with active=false and no description.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, false)`,
			proj.ID, "admin",
		)
		if err != nil {
			t.Fatalf("insert admin row: %v", err)
		}

		entries, err := ms.ListMCPServers(ctx, proj.ID, tenant)
		if err != nil {
			t.Fatalf("ListMCPServers: %v", err)
		}
		if len(entries) != 2 {
			t.Fatalf("D2: want 2 entries, got %d", len(entries))
		}

		// Stable order: explore first.
		explore := entries[0]
		if explore.ServerID != "explore" {
			t.Errorf("D2: entries[0].server_id: want explore, got %q", explore.ServerID)
		}
		if !explore.Active {
			t.Errorf("D2: explore active: want true, got false")
		}
		if explore.Description == nil || *explore.Description != "my explore" {
			t.Errorf("D2: explore description: want %q, got %v", "my explore", explore.Description)
		}
		admin := entries[1]
		if admin.ServerID != "admin" {
			t.Errorf("D2: entries[1].server_id: want admin, got %q", admin.ServerID)
		}
	})
}

// ============================================================
// UpdateMCPServer inserts a new row (no prior row) with active flag
// ============================================================

func TestMCPServersStore_D3_InsertNewRow(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d3", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d3-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		patch := api.MCPServerPatch{ActiveSet: true, Active: true}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		if err != nil {
			t.Fatalf("UpdateMCPServer: %v", err)
		}
		if !detail.Active {
			t.Errorf("D3: want active=true, got false")
		}
		if detail.ServerID != "explore" {
			t.Errorf("D3: want server_id=explore, got %q", detail.ServerID)
		}

		// Verify the row is in the DB.
		var dbActive bool
		err = pool.QueryRow(ctx,
			`SELECT active FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "explore",
		).Scan(&dbActive)
		if err != nil {
			t.Fatalf("D3: read back: %v", err)
		}
		if !dbActive {
			t.Errorf("D3: DB row active: want true, got false")
		}
	})
}

// ============================================================
// UpdateMCPServer updates existing row (active only, description unchanged)
// ============================================================

func TestMCPServersStore_D4_UpdateActiveOnly(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d4", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d4-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Insert with active=false and a description.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active, description) VALUES ($1, $2, false, $3)`,
			proj.ID, "explore", "existing desc",
		)
		if err != nil {
			t.Fatalf("insert initial row: %v", err)
		}

		// Patch only active=true; description absent → must stay "existing desc".
		patch := api.MCPServerPatch{ActiveSet: true, Active: true, DescSet: false}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		if err != nil {
			t.Fatalf("UpdateMCPServer: %v", err)
		}
		if !detail.Active {
			t.Errorf("D4: want active=true after patch")
		}
		if detail.Description == nil || *detail.Description != "existing desc" {
			t.Errorf("D4: want description=%q unchanged, got %v", "existing desc", detail.Description)
		}
	})
}

// ============================================================
// UpdateMCPServer clears description (null) without touching active
// ============================================================

func TestMCPServersStore_D5_ClearDescription(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d5", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d5-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active, description) VALUES ($1, $2, true, $3)`,
			proj.ID, "admin", "to be cleared",
		)
		if err != nil {
			t.Fatalf("insert row: %v", err)
		}

		// Patch description=null; active absent → stays true.
		patch := api.MCPServerPatch{DescSet: true, Desc: nil}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "admin", tenant, patch)
		if err != nil {
			t.Fatalf("UpdateMCPServer: %v", err)
		}
		if detail.Description != nil {
			t.Errorf("D5: want description=nil after clear, got %q", *detail.Description)
		}
		if !detail.Active {
			t.Errorf("D5: want active=true (unchanged), got false")
		}

		// Verify NULL in DB.
		var descIsNull bool
		err = pool.QueryRow(ctx,
			`SELECT description IS NULL FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "admin",
		).Scan(&descIsNull)
		if err != nil {
			t.Fatalf("D5: read back: %v", err)
		}
		if !descIsNull {
			t.Errorf("D5: DB description: expected SQL NULL, got NOT NULL")
		}
	})
}

// ============================================================
// UpdateMCPServer cross-tenant → returns ErrProjectNotFound
// ============================================================

func TestMCPServersStore_D6_CrossTenant(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d6", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()

		proj, err := ps.Create(ctx, tenantA, "d6-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Call UpdateMCPServer with tenantB (wrong tenant).
		patch := api.MCPServerPatch{ActiveSet: true, Active: true}
		_, err = ms.UpdateMCPServer(ctx, proj.ID, "explore", tenantB, patch)
		if !errors.Is(err, api.ErrProjectNotFound) {
			t.Errorf("D6: want ErrProjectNotFound for cross-tenant update, got %v", err)
		}
	})
}

// ============================================================
// updated_at advances on second update
// ============================================================

func TestMCPServersStore_D7_UpdatedAtAdvances(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d7", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d7-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		patch := api.MCPServerPatch{ActiveSet: true, Active: false}
		first, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		if err != nil {
			t.Fatalf("D7: first UpdateMCPServer: %v", err)
		}
		if first.UpdatedAt == nil {
			t.Fatal("D7: first updated_at is nil")
		}

		// Brief sleep to guarantee clock advances (20ms avoids false negatives under CI load).
		time.Sleep(20 * time.Millisecond)

		patch2 := api.MCPServerPatch{ActiveSet: true, Active: true}
		second, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch2)
		if err != nil {
			t.Fatalf("D7: second UpdateMCPServer: %v", err)
		}
		if second.UpdatedAt == nil {
			t.Fatal("D7: second updated_at is nil")
		}
		if !second.UpdatedAt.After(*first.UpdatedAt) {
			t.Errorf("D7: updated_at did not advance: first=%v, second=%v", first.UpdatedAt, second.UpdatedAt)
		}
	})
}

// ============================================================
// UpdateMCPServer with DescSet=true, ActiveSet=false and no prior row
// must return api.ErrServerNotConfigured. A description-only PATCH on a
// never-configured server is rejected: callers must include `active` to
// configure a server before setting a description (Option 3). The
// API handler maps ErrServerNotConfigured → HTTP 422.
// No DB row may be written.
// ============================================================

func TestMCPServersStore_D8_DescOnlyFreshInsert(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d8", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d8-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		desc := "hello"
		patch := api.MCPServerPatch{DescSet: true, Desc: &desc, ActiveSet: false}
		_, err = ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		// Description-only patch on a never-configured server is an error.
		if !errors.Is(err, api.ErrServerNotConfigured) {
			t.Fatalf("D8: want api.ErrServerNotConfigured, got %v", err)
		}

		// Confirm no row was written to the DB.
		var count int
		err = pool.QueryRow(ctx,
			`SELECT COUNT(*) FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "explore",
		).Scan(&count)
		if err != nil {
			t.Fatalf("D8: DB count query: %v", err)
		}
		if count != 0 {
			t.Errorf("D8: want 0 DB rows (no insert for desc-only patch), got %d", count)
		}
	})
}

// ============================================================
// Active-only patch preserves NULL description.
// An active-only update must not accidentally overwrite description=NULL
// with the bound-but-unset descVal parameter.
// ============================================================

func TestMCPServersStore_D9_NullDescPreservation(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_d9", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "d9-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Seed a row with active=true and description=NULL explicitly.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, true)`,
			proj.ID, "admin",
		)
		if err != nil {
			t.Fatalf("D9: insert seed row: %v", err)
		}

		// Patch only active (set active=false); DescSet=false means description must stay NULL.
		patch := api.MCPServerPatch{ActiveSet: true, Active: false, DescSet: false}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "admin", tenant, patch)
		if err != nil {
			t.Fatalf("D9: UpdateMCPServer: %v", err)
		}
		if detail.Active {
			t.Errorf("D9: want active=false after patch, got true")
		}
		if detail.Description != nil {
			t.Errorf("D9: want description=nil (NULL preserved), got %q", *detail.Description)
		}

		// Cross-check directly in DB.
		var descIsNull bool
		err = pool.QueryRow(ctx,
			`SELECT description IS NULL FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "admin",
		).Scan(&descIsNull)
		if err != nil {
			t.Fatalf("D9: read back from DB: %v", err)
		}
		if !descIsNull {
			t.Error("D9: DB description: expected SQL NULL after active-only patch, got NOT NULL")
		}
	})
}

// ============================================================
// C34 — UpdateMCPServer with DescSet=true, Desc=nil, no prior row
//       Must return api.ErrServerNotConfigured. A description-only PATCH
//       (clearing or setting) on a never-configured server is rejected per
//       Option 3 — callers must include `active` to configure a server
//       before touching its description. The API handler maps
//       ErrServerNotConfigured → HTTP 422. No DB row may be written.
// ============================================================

func TestMCPServersStore_C34_ClearDescOnFreshInsert(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_c34", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "c34-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// DescSet=true, Desc=nil, no prior row: must be rejected.
		patch := api.MCPServerPatch{DescSet: true, Desc: nil, ActiveSet: false}
		_, err = ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		if !errors.Is(err, api.ErrServerNotConfigured) {
			t.Fatalf("C34: want api.ErrServerNotConfigured, got %v", err)
		}

		// Confirm no row was written to the DB.
		var count int
		err = pool.QueryRow(ctx,
			`SELECT COUNT(*) FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "explore",
		).Scan(&count)
		if err != nil {
			t.Fatalf("C34: DB count query: %v", err)
		}
		if count != 0 {
			t.Errorf("C34: want 0 DB rows (INSERT suppressed for desc-only patch with no prior row), got %d", count)
		}
	})
}

// ============================================================
// C46 — Concurrent UpdateMCPServer calls on the same (project_id, server_id)
//       Postgres ON CONFLICT (project_id, server_id) DO UPDATE serialises the
//       two writers via row-level locks. Both calls must succeed without
//       error, and the final row must hold one of the two patched values
//       (no torn writes, no partial state).
// ============================================================

func TestMCPServersStore_C46_ConcurrentUpsert(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_c46", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "c46-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		descA := "writer-a"
		descB := "writer-b"

		type result struct {
			detail api.MCPServerDetail
			err    error
		}
		resCh := make(chan result, 2)

		// Two goroutines concurrently upsert the same (project_id, server_id).
		// Writer A sets active=true + descA; writer B sets active=false + descB.
		go func() {
			d, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant,
				api.MCPServerPatch{ActiveSet: true, Active: true, DescSet: true, Desc: &descA})
			resCh <- result{detail: d, err: err}
		}()
		go func() {
			d, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant,
				api.MCPServerPatch{ActiveSet: true, Active: false, DescSet: true, Desc: &descB})
			resCh <- result{detail: d, err: err}
		}()

		r1 := <-resCh
		r2 := <-resCh
		if r1.err != nil {
			t.Errorf("C46: writer 1 err: %v", r1.err)
		}
		if r2.err != nil {
			t.Errorf("C46: writer 2 err: %v", r2.err)
		}

		// Read back the final state from the DB. It must equal exactly one of
		// the two writer patches — never a torn combination of fields from
		// both writers (e.g. active=true with descB).
		var dbActive bool
		var dbDesc *string
		err = pool.QueryRow(ctx,
			`SELECT active, description FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "explore",
		).Scan(&dbActive, &dbDesc)
		if err != nil {
			t.Fatalf("C46: read back: %v", err)
		}
		if dbDesc == nil {
			t.Fatalf("C46: final description is NULL; want one of %q or %q", descA, descB)
		}
		matchesA := dbActive == true && *dbDesc == descA
		matchesB := dbActive == false && *dbDesc == descB
		if !matchesA && !matchesB {
			t.Errorf("C46: torn write detected: active=%v, description=%q; want either (true,%q) or (false,%q)",
				dbActive, *dbDesc, descA, descB)
		}
	})
}

// ============================================================
// #40 — UpdateMCPServer with an empty patch (neither ActiveSet nor DescSet)
//       must return errors.New("empty patch") without touching the DB.
//       This is the early-return guard at the top of UpdateMCPServer.
// ============================================================

func TestMCPServersStore_EmptyPatchGuard(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_emptypatch", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "emptypatch-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Both flags false → guard fires before any SQL is issued.
		_, err = ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, api.MCPServerPatch{})
		if err == nil {
			t.Fatal("empty patch: want non-nil error, got nil")
		}
		if err.Error() != "empty patch" {
			t.Errorf("empty patch: want error message %q, got %q", "empty patch", err.Error())
		}

		// Confirm no row was written: the guard must short-circuit before the
		// INSERT runs.
		var count int
		err = pool.QueryRow(ctx,
			`SELECT COUNT(*) FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "explore",
		).Scan(&count)
		if err != nil {
			t.Fatalf("DB count query: %v", err)
		}
		if count != 0 {
			t.Errorf("empty patch: want 0 DB rows (guard short-circuits), got %d", count)
		}
	})
}

// ============================================================
// #41 — Desc-only PATCH on an EXISTING row (success path).
//       The `$6 OR EXISTS (...)` guard in the WHERE clause permits a
//       description-only patch to succeed when a prior row exists. The
//       row's description must update while `active` remains unchanged.
// ============================================================

func TestMCPServersStore_DescOnlyPatchOnExistingRow(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_desconly_exists", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "desconly-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Seed an existing row: active=true, no description.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, true)`,
			proj.ID, "explore",
		)
		if err != nil {
			t.Fatalf("seed row: %v", err)
		}

		// Desc-only PATCH: DescSet=true with a new description, ActiveSet=false.
		newDesc := "new desc"
		patch := api.MCPServerPatch{DescSet: true, Desc: &newDesc, ActiveSet: false}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		if err != nil {
			t.Fatalf("UpdateMCPServer: %v", err)
		}
		if detail.Description == nil || *detail.Description != "new desc" {
			t.Errorf("description: want %q, got %v", "new desc", detail.Description)
		}
		if !detail.Active {
			t.Errorf("active: want true (unchanged by desc-only patch), got false")
		}

		// Read back from DB to confirm persistence.
		var dbActive bool
		var dbDesc *string
		err = pool.QueryRow(ctx,
			`SELECT active, description FROM mcp_servers WHERE project_id = $1 AND server_id = $2`,
			proj.ID, "explore",
		).Scan(&dbActive, &dbDesc)
		if err != nil {
			t.Fatalf("read back: %v", err)
		}
		if !dbActive {
			t.Errorf("DB active: want true (preserved), got false")
		}
		if dbDesc == nil || *dbDesc != "new desc" {
			t.Errorf("DB description: want %q, got %v", "new desc", dbDesc)
		}
	})
}

// ============================================================
// #43 — chkErr path in the disambiguation query.
//       After the main UpsertMCPServer query returns pgx.ErrNoRows on a
//       desc-only patch, UpdateMCPServer issues a secondary SELECT EXISTS
//       against `projects` to disambiguate "project missing" from "server
//       not configured". If that secondary query errors (chkErr != nil),
//       the function propagates the error verbatim.
//
//       Skipped: the disambiguation query uses a fresh
//       `context.WithTimeout(context.Background(), 5*time.Second)` rather
//       than the caller's context, so cancelling the handler context does
//       not propagate. Closing the pool before the call breaks the main
//       query first (the chkErr branch is never reached). Reliably driving
//       chkErr requires injecting a pool error specifically *after* the
//       main query has returned ErrNoRows, which is not possible without
//       a test-only seam in the production code.
// ============================================================

func TestMCPServersStore_ChkErrPath(t *testing.T) {
	t.Skip("chkErr path requires injecting a pool error after the main query returns " +
		"pgx.ErrNoRows on a desc-only patch. The disambiguation query uses a fresh " +
		"context.Background() with its own 5s timeout, so the handler context is not " +
		"propagated, and closing the pool ahead of the call fails the main query first " +
		"— never reaching the chkErr branch. Covering this would require a test-only " +
		"pool-seam in mcp_servers.go.")
}

// ============================================================
// sauce-lsly Phase 3b — MCPServerEntry.TenantID is populated on the
// synthesised-default branch of ListMCPServers (no DB rows yet). The
// list endpoint always returns one row per known server-id; when no
// DB row exists, the struct is synthesised from the input tenantID +
// projectID. Both synthesised entries must carry tenant_id == input
// tenantID so the Bird control plane's tenant-scoped authorize! call
// has a non-nil value.
// ============================================================

func TestMCPServersStore_TenantID_ListSynthesisedDefaults(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_tid_list_synth", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "tid-synth-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		entries, err := ms.ListMCPServers(ctx, proj.ID, tenant)
		if err != nil {
			t.Fatalf("ListMCPServers: %v", err)
		}
		if len(entries) != 2 {
			t.Fatalf("want 2 entries, got %d", len(entries))
		}
		for _, e := range entries {
			if e.TenantID == (uuid.UUID{}) {
				t.Errorf("server %q (synthesised default): want TenantID=%s, got zero UUID", e.ServerID, tenant)
			}
			if e.TenantID != tenant {
				t.Errorf("server %q (synthesised default): want TenantID=%s, got %s", e.ServerID, tenant, e.TenantID)
			}
		}
	})
}

// ============================================================
// sauce-lsly Phase 3b — MCPServerEntry.TenantID is populated on the
// real-row branch of ListMCPServers as well. Entries projected from
// actual mcp_servers rows must carry tenant_id == input tenantID
// (sourced via JOIN through projects.tenant_id).
// ============================================================

func TestMCPServersStore_TenantID_ListRealRows(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_tid_list_real", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "tid-real-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active, description) VALUES ($1, $2, true, $3)`,
			proj.ID, "explore", "tid explore",
		)
		if err != nil {
			t.Fatalf("insert explore row: %v", err)
		}
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, false)`,
			proj.ID, "admin",
		)
		if err != nil {
			t.Fatalf("insert admin row: %v", err)
		}

		entries, err := ms.ListMCPServers(ctx, proj.ID, tenant)
		if err != nil {
			t.Fatalf("ListMCPServers: %v", err)
		}
		if len(entries) != 2 {
			t.Fatalf("want 2 entries, got %d", len(entries))
		}
		for _, e := range entries {
			if e.TenantID != tenant {
				t.Errorf("server %q (real row): want TenantID=%s, got %s", e.ServerID, tenant, e.TenantID)
			}
		}
	})
}

// ============================================================
// sauce-lsly Phase 3b — MCPServerDetail.TenantID is populated on the
// fresh-INSERT path of UpdateMCPServer. The struct must carry the
// caller-supplied tenantID (populated after Scan; the RETURNING clause
// is NOT extended — the value is already in scope).
// ============================================================

func TestMCPServersStore_TenantID_UpdateInsertPath(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_tid_upd_insert", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "tid-upd-insert-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		patch := api.MCPServerPatch{ActiveSet: true, Active: true}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "explore", tenant, patch)
		if err != nil {
			t.Fatalf("UpdateMCPServer: %v", err)
		}
		if detail.TenantID != tenant {
			t.Errorf("fresh-insert path: want TenantID=%s, got %s", tenant, detail.TenantID)
		}
	})
}

// ============================================================
// sauce-lsly Phase 3b — MCPServerDetail.TenantID is populated on the
// ON CONFLICT update path of UpdateMCPServer as well. The struct
// must carry the caller-supplied tenantID on existing-row updates.
// ============================================================

func TestMCPServersStore_TenantID_UpdateExistingRow(t *testing.T) {
	t.Parallel()
	newMCPServersPool(t, "brain_mcpsvr_tid_upd_existing", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "tid-upd-existing-project", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Seed an existing row.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active, description) VALUES ($1, $2, false, $3)`,
			proj.ID, "admin", "existing",
		)
		if err != nil {
			t.Fatalf("seed row: %v", err)
		}

		patch := api.MCPServerPatch{ActiveSet: true, Active: true}
		detail, err := ms.UpdateMCPServer(ctx, proj.ID, "admin", tenant, patch)
		if err != nil {
			t.Fatalf("UpdateMCPServer: %v", err)
		}
		if detail.TenantID != tenant {
			t.Errorf("update-existing path: want TenantID=%s, got %s", tenant, detail.TenantID)
		}
	})
}

// ============================================================
// Compile-time assertion: *db.MCPServerStore satisfies the extended interface.
// ============================================================

func TestMCPServersStore_InterfaceCompliance(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_mcpsvr_iface", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)
		var _ api.MCPServerStore = db.NewMCPServerStore(pool)
	})
}
