package db_test

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
)

// TestNoteStore_ListReferencesFrom_TenantIsolation: tenant A asking for
// tenant B's note returns ErrNoteNotFound (uniform with rest of API).
// Mutation: removing the projects.tenant_id filter would leak edges.
func TestNoteStore_ListReferencesFrom_TenantIsolation(t *testing.T) {
	newNotesPool(t, "brain_refs_xt", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		pB, _ := ps.Create(ctx, tenantB, "pB", "", "")
		fromB, _ := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: pB.ID, Title: "fromB", Body: "x"})
		toB, _ := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: pB.ID, Title: "toB", Body: "y"})
		if _, err := ns.Link(ctx, tenantB, fromB.ID, toB.ID, "ce:references"); err != nil {
			t.Fatalf("seed link: %v", err)
		}

		_, err := ns.ListReferencesFrom(ctx, tenantA, fromB.ID)
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("cross-tenant ListReferencesFrom: got %v, want ErrNoteNotFound", err)
		}
	})
}

// TestNoteStore_ListReferencesFrom_OnlyOutbound: a note that is only a
// to_note (inbound) must NOT appear when we list its outbound refs.
func TestNoteStore_ListReferencesFrom_OnlyOutbound(t *testing.T) {
	newNotesPool(t, "brain_refs_outbound", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		a, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "A", Body: "x"})
		b, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "B", Body: "y"})
		c, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "C", Body: "z"})

		// A -> B, A -> C. B has only inbound edges.
		if _, err := ns.Link(ctx, tenant, a.ID, b.ID, "ce:references"); err != nil {
			t.Fatalf("link AB: %v", err)
		}
		if _, err := ns.Link(ctx, tenant, a.ID, c.ID, "ce:references"); err != nil {
			t.Fatalf("link AC: %v", err)
		}

		// References-from B should be empty (B has no outbound edges).
		out, err := ns.ListReferencesFrom(ctx, tenant, b.ID)
		if err != nil {
			t.Fatalf("ListReferencesFrom B: %v", err)
		}
		if len(out) != 0 {
			t.Errorf("References-from B: got %d, want 0 (no outbound edges, only inbound)", len(out))
		}

		// References-from A should be exactly 2.
		out, err = ns.ListReferencesFrom(ctx, tenant, a.ID)
		if err != nil {
			t.Fatalf("ListReferencesFrom A: %v", err)
		}
		if len(out) != 2 {
			t.Fatalf("References-from A: got %d, want 2", len(out))
		}
		for _, e := range out {
			if e.FromNote != a.ID {
				t.Errorf("from_note: got %s, want %s", e.FromNote, a.ID)
			}
		}
	})
}

// TestNoteStore_ListReferencesFrom_OnlyReferencesRelType: edges with a
// rel_type other than 'ce:references' must NOT appear in the outbound list.
// The /references endpoint is semantically scoped to ce:references; returning
// other relation types would leak future relation-type semantics.
func TestNoteStore_ListReferencesFrom_OnlyReferencesRelType(t *testing.T) {
	newNotesPool(t, "brain_refs_reltype", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		from, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "from", Body: "x"})
		to, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "to", Body: "y"})

		// Insert a ce:references edge (visible) and a ce:related edge (must be filtered).
		if _, err := ns.Link(ctx, tenant, from.ID, to.ID, "ce:references"); err != nil {
			t.Fatalf("link ce:references: %v", err)
		}
		// Insert the non-ce:references edge directly via SQL — the API only creates ce:references edges.
		if _, err := pool.Exec(ctx,
			`INSERT INTO edges (id, project_id, from_note, to_note, rel_type)
			 VALUES (gen_random_uuid(), $1, $2, $3, 'ce:related')`,
			proj.ID, from.ID, to.ID,
		); err != nil {
			t.Fatalf("seed ce:related edge: %v", err)
		}

		out, err := ns.ListReferencesFrom(ctx, tenant, from.ID)
		if err != nil {
			t.Fatalf("ListReferencesFrom: %v", err)
		}
		if len(out) != 1 {
			t.Fatalf("got %d edges, want 1 (only ce:references)", len(out))
		}
		if out[0].RelType != "ce:references" {
			t.Errorf("rel_type: got %q, want ce:references", out[0].RelType)
		}
	})
}

// TestNoteStore_ListReferencesFrom_HardCap500: if a single note has more
// than 500 outbound edges, the response must be capped at 500.
func TestNoteStore_ListReferencesFrom_HardCap500(t *testing.T) {
	newNotesPool(t, "brain_refs_cap", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		from, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "from", Body: "x"})

		// Create 510 distinct to-notes and link from->each.
		for i := 0; i < 510; i++ {
			to, err := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "to", Body: "y"})
			if err != nil {
				t.Fatalf("seed to[%d]: %v", i, err)
			}
			if _, err := ns.Link(ctx, tenant, from.ID, to.ID, "ce:references"); err != nil {
				t.Fatalf("link[%d]: %v", i, err)
			}
		}

		out, err := ns.ListReferencesFrom(ctx, tenant, from.ID)
		if err != nil {
			t.Fatalf("ListReferencesFrom: %v", err)
		}
		if len(out) != 500 {
			t.Errorf("hard cap: got %d, want 500", len(out))
		}
	})
}
