package db_test

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/testdbsupport"
)

// TestProjectStore_RoundTrip exercises Create, Get, List, Delete against a
// real (ephemeral) Postgres. Skips automatically if Postgres is unreachable.
//
// The concrete type is *db.ProjectStore (constructor: db.NewProjectStore(pool)).
// The Store satisfies api.ProjectStore — tested via interface assignment below.
func TestProjectStore_RoundTrip(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		// Compile-time assertion that *db.ProjectStore satisfies api.ProjectStore.
		var _ api.ProjectStore = store

		tenantA := uuid.New()

		created, err := store.Create(ctx, tenantA, "alpha", "the alpha proj", "")
		if err != nil {
			t.Fatalf("Create: %v", err)
		}
		if created.ID == (uuid.UUID{}) {
			t.Fatal("Create: returned project has zero ID")
		}
		if created.TenantID != tenantA {
			t.Errorf("Create: tenant_id got %s, want %s", created.TenantID, tenantA)
		}
		if created.Name != "alpha" {
			t.Errorf("Create: name got %q, want alpha", created.Name)
		}
		if created.Description != "the alpha proj" {
			t.Errorf("Create: description got %q, want %q", created.Description, "the alpha proj")
		}
		if created.CreatedAt.IsZero() {
			t.Error("Create: created_at is zero")
		}
		if created.UpdatedAt.IsZero() {
			t.Error("Create: updated_at is zero")
		}

		// Round-trip via Get.
		got, err := store.Get(ctx, tenantA, created.ID)
		if err != nil {
			t.Fatalf("Get: %v", err)
		}
		if got.ID != created.ID || got.Name != created.Name || got.Description != created.Description {
			t.Errorf("Get: got %+v, want %+v", got, created)
		}
	})
}

func TestProjectStore_List_FiltersByTenant(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_list_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)

		tenantA := uuid.New()
		tenantB := uuid.New()

		if _, err := store.Create(ctx, tenantA, "a-1", "", ""); err != nil {
			t.Fatalf("seed a-1: %v", err)
		}
		if _, err := store.Create(ctx, tenantA, "a-2", "", ""); err != nil {
			t.Fatalf("seed a-2: %v", err)
		}
		if _, err := store.Create(ctx, tenantB, "b-1", "", ""); err != nil {
			t.Fatalf("seed b-1: %v", err)
		}

		listA, err := store.List(ctx, tenantA)
		if err != nil {
			t.Fatalf("List(A): %v", err)
		}
		if len(listA) != 2 {
			t.Fatalf("List(A): got %d, want 2", len(listA))
		}
		for _, p := range listA {
			if p.TenantID != tenantA {
				t.Errorf("List(A) returned project with tenant %s, want %s", p.TenantID, tenantA)
			}
		}

		listB, err := store.List(ctx, tenantB)
		if err != nil {
			t.Fatalf("List(B): %v", err)
		}
		if len(listB) != 1 {
			t.Fatalf("List(B): got %d, want 1", len(listB))
		}
		if listB[0].TenantID != tenantB {
			t.Errorf("List(B) returned project with tenant %s, want %s", listB[0].TenantID, tenantB)
		}
	})
}

func TestProjectStore_Get_DifferentTenantReturnsNotFound(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_isolation_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenantA := uuid.New()
		tenantB := uuid.New()

		// Created under tenant B.
		bProj, err := store.Create(ctx, tenantB, "b-proj", "", "")
		if err != nil {
			t.Fatalf("seed: %v", err)
		}

		// Tenant A asks for it -> ErrProjectNotFound (no leak).
		_, err = store.Get(ctx, tenantA, bProj.ID)
		if !errors.Is(err, api.ErrProjectNotFound) {
			t.Fatalf("Get cross-tenant: got %v, want ErrProjectNotFound", err)
		}

		// Bogus id -> also ErrProjectNotFound.
		_, err = store.Get(ctx, tenantA, uuid.New())
		if !errors.Is(err, api.ErrProjectNotFound) {
			t.Fatalf("Get bogus id: got %v, want ErrProjectNotFound", err)
		}
	})
}

func TestProjectStore_Delete_HappyAndCrossTenant(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_delete_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenantA := uuid.New()
		tenantB := uuid.New()

		aProj, err := store.Create(ctx, tenantA, "a-proj", "", "")
		if err != nil {
			t.Fatalf("seed A: %v", err)
		}
		bProj, err := store.Create(ctx, tenantB, "b-proj", "", "")
		if err != nil {
			t.Fatalf("seed B: %v", err)
		}

		// Tenant A deletes its own project — succeeds.
		if err := store.Delete(ctx, tenantA, aProj.ID); err != nil {
			t.Fatalf("Delete own: %v", err)
		}
		if _, err := store.Get(ctx, tenantA, aProj.ID); !errors.Is(err, api.ErrProjectNotFound) {
			t.Fatalf("Get after Delete: got %v, want ErrProjectNotFound", err)
		}

		// Tenant A tries to delete tenant B's project — ErrProjectNotFound, no-op.
		err = store.Delete(ctx, tenantA, bProj.ID)
		if !errors.Is(err, api.ErrProjectNotFound) {
			t.Fatalf("Delete cross-tenant: got %v, want ErrProjectNotFound", err)
		}
		// B's project still exists.
		if _, err := store.Get(ctx, tenantB, bProj.ID); err != nil {
			t.Fatalf("B's project deleted across tenants: %v", err)
		}
	})
}

// List orders by created_at ASC so consumers (CLI, UI) get a stable, oldest-
// first feed without re-sorting. Defending against an accidental DESC flip or
// dropped ORDER BY clause.
func TestProjectStore_List_OrdersByCreatedAtAsc(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_order_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		// Three projects, inserted in order. created_at defaults are clock-
		// driven so we use distinct names rather than relying on micro-second
		// collisions to differentiate.
		for _, name := range []string{"first", "second", "third"} {
			if _, err := store.Create(ctx, tenant, name, "", ""); err != nil {
				t.Fatalf("seed %s: %v", name, err)
			}
		}

		got, err := store.List(ctx, tenant)
		if err != nil {
			t.Fatalf("List: %v", err)
		}
		if len(got) != 3 {
			t.Fatalf("len: got %d, want 3", len(got))
		}
		want := []string{"first", "second", "third"}
		for i, p := range got {
			if p.Name != want[i] {
				t.Errorf("List[%d].Name: got %q, want %q (ORDER BY created_at ASC)", i, p.Name, want[i])
			}
		}
	})
}

// Cascade: deleting a project cascades to its child rows (notes, etc.) per
// the migrations' ON DELETE CASCADE FKs.
func TestProjectStore_Delete_CascadesToNotes(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_cascade_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()
		p, err := store.Create(ctx, tenant, "with-notes", "", "")
		if err != nil {
			t.Fatalf("seed: %v", err)
		}

		// Insert a notes row directly via the pool — notes is owned by other
		// beads but the FK behaviour belongs to the projects-store contract.
		// notes(title, body) are NOT NULL with no defaults; everything else
		// has a default per migration 00003.
		if _, err := pool.Exec(ctx,
			`INSERT INTO notes (project_id, title, body) VALUES ($1, $2, $3)`,
			p.ID, "t", "b",
		); err != nil {
			t.Fatalf("insert note: %v", err)
		}

		// Sanity: note exists.
		var n int
		if err := pool.QueryRow(ctx,
			`SELECT count(*) FROM notes WHERE project_id=$1`, p.ID).Scan(&n); err != nil {
			t.Fatalf("count notes pre: %v", err)
		}
		if n != 1 {
			t.Fatalf("notes pre-delete: got %d, want 1", n)
		}

		if err := store.Delete(ctx, tenant, p.ID); err != nil {
			t.Fatalf("Delete: %v", err)
		}

		if err := pool.QueryRow(ctx,
			`SELECT count(*) FROM notes WHERE project_id=$1`, p.ID).Scan(&n); err != nil {
			t.Fatalf("count notes post: %v", err)
		}
		if n != 0 {
			t.Errorf("notes post-delete: got %d, want 0 (ON DELETE CASCADE)", n)
		}
	})
}

// ---------- UNIQUE NAME CONSTRAINT (sauce-lsly D3) ----------
//
// The store layer must surface duplicate-name collisions as the sentinel
// api.ErrProjectNameTaken so the handler can map them to 409 Conflict. The
// uniqueness is enforced via a Postgres unique index on
// (tenant_id, lower(name)) — see migration
// 0000N+1_projects_unique_name.sql in GREEN. Until both the migration and the
// store-side PG-error mapping land, these tests are RED.

// Duplicate-same-case in the same tenant must return ErrProjectNameTaken.
func TestProjectStore_Create_DuplicateName_SameCase(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_dup_same_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		if _, err := store.Create(ctx, tenant, "Foo", "", ""); err != nil {
			t.Fatalf("seed Foo: %v", err)
		}
		_, err = store.Create(ctx, tenant, "Foo", "", "")
		if !errors.Is(err, api.ErrProjectNameTaken) {
			t.Fatalf("Create dup same-case: got %v, want ErrProjectNameTaken", err)
		}
	})
}

// Duplicate-mixed-case must also collide because the unique index is on
// lower(name). "foo" and "FOO" in the same tenant are the same project name.
func TestProjectStore_Create_DuplicateName_MixedCase(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_dup_mixed_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		if _, err := store.Create(ctx, tenant, "foo", "", ""); err != nil {
			t.Fatalf("seed foo: %v", err)
		}
		_, err = store.Create(ctx, tenant, "FOO", "", "")
		if !errors.Is(err, api.ErrProjectNameTaken) {
			t.Fatalf("Create dup mixed-case: got %v, want ErrProjectNameTaken", err)
		}
	})
}

// The unique constraint is scoped per-tenant: same name in different tenants
// must succeed. Guards against accidentally indexing on lower(name) alone.
func TestProjectStore_Create_DuplicateName_AcrossTenantsAllowed(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_dup_across_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenantA := uuid.New()
		tenantB := uuid.New()

		if _, err := store.Create(ctx, tenantA, "Foo", "", ""); err != nil {
			t.Fatalf("seed A: %v", err)
		}
		if _, err := store.Create(ctx, tenantB, "Foo", "", ""); err != nil {
			t.Fatalf("Create Foo in tenant B: got %v, want success (per-tenant unique)", err)
		}
	})
}

// After deleting the project, the name must be reusable. Guards against an
// accidental tombstone or "history-preserving" unique index.
func TestProjectStore_Create_DuplicateName_AllowedAfterDelete(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_dup_after_del_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		p, err := store.Create(ctx, tenant, "Foo", "", "")
		if err != nil {
			t.Fatalf("seed: %v", err)
		}
		if err := store.Delete(ctx, tenant, p.ID); err != nil {
			t.Fatalf("Delete: %v", err)
		}
		if _, err := store.Create(ctx, tenant, "Foo", "", ""); err != nil {
			t.Fatalf("recreate after delete: got %v, want success", err)
		}
	})
}

// ---------- UPDATE UNIQUE NAME CONSTRAINT (sauce-lsly C1a) ----------
//
// The symmetric 409 path for PATCH: Update must translate PG 23505 on the
// projects_tenant_id_lower_name_uidx index into api.ErrProjectNameTaken, just
// as Create does. Until that translation is added in GREEN, these tests are RED.

// Renaming a project to an exact-match duplicate in the same tenant must return
// ErrProjectNameTaken (not a raw pgx error or a generic store error).
func TestProjectsStore_Update_DuplicateNameSameCase_ReturnsErrProjectNameTaken(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_upd_dup_same_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		if _, err := store.Create(ctx, tenant, "Foo", "", ""); err != nil {
			t.Fatalf("seed Foo: %v", err)
		}
		bar, err := store.Create(ctx, tenant, "Bar", "", "")
		if err != nil {
			t.Fatalf("seed Bar: %v", err)
		}

		// Rename "Bar" → "Foo": collides with existing project in the same tenant.
		newName := "Foo"
		_, err = store.Update(ctx, tenant, bar.ID, api.ProjectUpdate{Name: &newName})
		if !errors.Is(err, api.ErrProjectNameTaken) {
			t.Fatalf("Update dup same-case: got %v, want ErrProjectNameTaken", err)
		}
	})
}

// Renaming to the same name with different casing must also collide because
// the unique index is on lower(name). "FOO" and "foo" are the same slot.
func TestProjectsStore_Update_DuplicateNameMixedCase_ReturnsErrProjectNameTaken(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_upd_dup_mixed_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		if _, err := store.Create(ctx, tenant, "foo", "", ""); err != nil {
			t.Fatalf("seed foo: %v", err)
		}
		bar, err := store.Create(ctx, tenant, "Bar", "", "")
		if err != nil {
			t.Fatalf("seed Bar: %v", err)
		}

		// Rename "Bar" → "FOO": lower("FOO") == "foo" which already exists.
		newName := "FOO"
		_, err = store.Update(ctx, tenant, bar.ID, api.ProjectUpdate{Name: &newName})
		if !errors.Is(err, api.ErrProjectNameTaken) {
			t.Fatalf("Update dup mixed-case: got %v, want ErrProjectNameTaken", err)
		}
	})
}

// Regression guard: renaming to a genuinely unique name in the same tenant
// must succeed without returning any error. Guards against over-broad 23505
// translation that might fire on unrelated unique violations.
func TestProjectsStore_Update_RenameToUniqueName_Succeeds(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_upd_unique_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenant := uuid.New()

		if _, err := store.Create(ctx, tenant, "Foo", "", ""); err != nil {
			t.Fatalf("seed Foo: %v", err)
		}
		bar, err := store.Create(ctx, tenant, "Bar", "", "")
		if err != nil {
			t.Fatalf("seed Bar: %v", err)
		}

		// Rename "Bar" → "Baz": no collision, must succeed.
		newName := "Baz"
		updated, err := store.Update(ctx, tenant, bar.ID, api.ProjectUpdate{Name: &newName})
		if err != nil {
			t.Fatalf("Update unique name: got %v, want nil", err)
		}
		if updated.Name != "Baz" {
			t.Errorf("Update returned name %q, want %q", updated.Name, "Baz")
		}
	})
}

// The unique constraint is scoped to (tenant_id, lower(name)): the same name
// in two different tenants must never collide. Guards against an accidentally
// global index.
func TestProjectsStore_Update_CrossTenant_AllowsSameName(t *testing.T) {
	testdbsupport.WithFreshDB(t, "brain_proj_upd_cross_tenant_test", func(connString string) {
		ctx := context.Background()
		if err := db.MigrateUp(ctx, connString); err != nil {
			t.Fatalf("migrate up: %v", err)
		}
		pool, err := pgxpool.New(ctx, connString)
		if err != nil {
			t.Fatalf("pgxpool.New: %v", err)
		}
		t.Cleanup(pool.Close)

		store := db.NewProjectStore(pool)
		tenantA := uuid.New()
		tenantB := uuid.New()

		// Tenant A already has "Foo".
		if _, err := store.Create(ctx, tenantA, "Foo", "", ""); err != nil {
			t.Fatalf("seed A/Foo: %v", err)
		}
		// Tenant B also has "Foo" — cross-tenant collision is allowed.
		t2Foo, err := store.Create(ctx, tenantB, "Foo", "", "")
		if err != nil {
			t.Fatalf("seed B/Foo: %v", err)
		}

		// Updating T2's "Foo" to "Bar" must succeed (no cross-tenant collision).
		newName := "Bar"
		updated, err := store.Update(ctx, tenantB, t2Foo.ID, api.ProjectUpdate{Name: &newName})
		if err != nil {
			t.Fatalf("Update B/Foo->Bar: got %v, want nil", err)
		}
		if updated.Name != "Bar" {
			t.Errorf("Update returned name %q, want %q", updated.Name, "Bar")
		}

		// Updating T2's "Bar" back to "Foo" must also succeed (T1's "Foo" is in a
		// different tenant and must not interfere).
		revertName := "Foo"
		_, err = store.Update(ctx, tenantB, t2Foo.ID, api.ProjectUpdate{Name: &revertName})
		if err != nil {
			t.Fatalf("Update B/Bar->Foo: got %v, want nil (cross-tenant Foo must not block)", err)
		}
	})
}
