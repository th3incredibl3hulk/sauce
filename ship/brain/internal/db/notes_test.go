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

// helper: spin up a fresh DB, migrate, return a pool + cleanup. All db_test
// tests in this file follow this pattern.
func newNotesPool(t *testing.T, prefix string, fn func(ctx context.Context, pool *pgxpool.Pool, projectStore *db.ProjectStore, noteStore *db.NoteStore)) {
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
		fn(ctx, pool, db.NewProjectStore(pool), db.NewNoteStore(pool))
	})
}

func TestNoteStore_RoundTrip(t *testing.T) {
	newNotesPool(t, "brain_notes_rt", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		// Compile-time assertion that *db.NoteStore satisfies api.NoteStore.
		var _ api.NoteStore = ns

		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p1", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}

		in := api.NoteInput{
			ProjectID:   proj.ID,
			Type:        "ce:Note",
			Title:       "hello",
			Body:        "world",
			Aliases:     []string{"alpha", "beta"},
			Frontmatter: map[string]any{"tags": []any{"x"}},
		}
		created, err := ns.Create(ctx, tenant, in)
		if err != nil {
			t.Fatalf("Create: %v", err)
		}
		if created.ID == (uuid.UUID{}) {
			t.Fatal("Create: zero ID")
		}
		if created.TenantID != tenant {
			t.Errorf("Create: tenant got %s, want %s", created.TenantID, tenant)
		}
		if created.Title != "hello" || created.Body != "world" {
			t.Errorf("Create: title/body got %q/%q", created.Title, created.Body)
		}
		if len(created.Aliases) != 2 {
			t.Errorf("Create: aliases got %v, want 2", created.Aliases)
		}
		if created.CreatedAt.IsZero() {
			t.Error("Create: created_at zero")
		}

		// Round-trip via Get.
		got, err := ns.Get(ctx, tenant, created.ID)
		if err != nil {
			t.Fatalf("Get: %v", err)
		}
		if got.ID != created.ID || got.Title != created.Title || got.Body != created.Body {
			t.Errorf("Get round-trip mismatch: got %+v want %+v", got, created)
		}
		if len(got.Aliases) != 2 {
			t.Errorf("Get aliases: got %v, want 2", got.Aliases)
		}
		if _, ok := got.Frontmatter["tags"]; !ok {
			t.Errorf("Get frontmatter missing 'tags': %v", got.Frontmatter)
		}
	})
}

func TestNoteStore_Create_CrossTenantProjectReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_notes_xt_create", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		// Project owned by B.
		bProj, err := ps.Create(ctx, tenantB, "b-proj", "", "")
		if err != nil {
			t.Fatalf("seed: %v", err)
		}
		// Tenant A tries to create under B's project — must fail with NotFound,
		// never with a successful insert (cross-tenant write).
		_, err = ns.Create(ctx, tenantA, api.NoteInput{ProjectID: bProj.ID, Title: "intruder", Body: "x"})
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("Create cross-tenant: got %v, want ErrNoteNotFound", err)
		}
	})
}

func TestNoteStore_Get_CrossTenantReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_notes_xt_get", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		bProj, _ := ps.Create(ctx, tenantB, "b-proj", "", "")
		bNote, err := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: bProj.ID, Title: "B", Body: "x"})
		if err != nil {
			t.Fatalf("seed note: %v", err)
		}
		_, err = ns.Get(ctx, tenantA, bNote.ID)
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("Get cross-tenant: got %v, want ErrNoteNotFound", err)
		}
	})
}

func TestNoteStore_Delete_CrossTenantIsNoOp(t *testing.T) {
	newNotesPool(t, "brain_notes_xt_delete", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		bProj, _ := ps.Create(ctx, tenantB, "b-proj", "", "")
		bNote, err := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: bProj.ID, Title: "B", Body: "x"})
		if err != nil {
			t.Fatalf("seed: %v", err)
		}

		err = ns.Delete(ctx, tenantA, bNote.ID)
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("Delete cross-tenant: got %v, want ErrNoteNotFound", err)
		}
		// Note still exists for B.
		if _, err := ns.Get(ctx, tenantB, bNote.ID); err != nil {
			t.Errorf("note deleted across tenants: %v", err)
		}
	})
}

func TestNoteStore_Update_RoundTrip(t *testing.T) {
	newNotesPool(t, "brain_notes_update", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		n, err := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "old", Body: "old"})
		if err != nil {
			t.Fatalf("seed: %v", err)
		}

		_, err = ns.Update(ctx, tenant, n.ID, api.NoteInput{
			ProjectID: proj.ID, Type: "ce:Note", Title: "new", Body: "new body",
		})
		if err != nil {
			t.Fatalf("Update: %v", err)
		}
		got, _ := ns.Get(ctx, tenant, n.ID)
		if got.Title != "new" || got.Body != "new body" {
			t.Errorf("Update mismatch: got %+v", got)
		}
		if !got.UpdatedAt.After(got.CreatedAt) && !got.UpdatedAt.Equal(got.CreatedAt) {
			t.Errorf("UpdatedAt before CreatedAt: %v vs %v", got.UpdatedAt, got.CreatedAt)
		}
	})
}

// Cross-tenant Update must NOT mutate the row — the JOIN-via-projects guard
// is what enforces this. Mutation: flipping `p.tenant_id = $2` to a no-op
// would let tenant A overwrite tenant B's notes.
func TestNoteStore_Update_CrossTenantReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_notes_xt_update", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		bProj, _ := ps.Create(ctx, tenantB, "b-proj", "", "")
		bNote, err := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: bProj.ID, Title: "B-original", Body: "x"})
		if err != nil {
			t.Fatalf("seed: %v", err)
		}

		_, err = ns.Update(ctx, tenantA, bNote.ID, api.NoteInput{Title: "A-overwrite", Body: "intruder"})
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("Update cross-tenant: got %v, want ErrNoteNotFound", err)
		}
		// Confirm the row was not mutated under tenant B's view.
		got, err := ns.Get(ctx, tenantB, bNote.ID)
		if err != nil {
			t.Fatalf("Get after failed cross-tenant Update: %v", err)
		}
		if got.Title != "B-original" || got.Body != "x" {
			t.Errorf("row mutated cross-tenant: got %+v", got)
		}
	})
}

func TestNoteStore_List_FiltersByProjectAndType(t *testing.T) {
	newNotesPool(t, "brain_notes_list", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		p1, _ := ps.Create(ctx, tenant, "p1", "", "")
		p2, _ := ps.Create(ctx, tenant, "p2", "", "")
		_, _ = ns.Create(ctx, tenant, api.NoteInput{ProjectID: p1.ID, Type: "ce:Note", Title: "n1", Body: "x"})
		_, _ = ns.Create(ctx, tenant, api.NoteInput{ProjectID: p1.ID, Type: "ce:Bookmark", Title: "n2", Body: "x"})
		_, _ = ns.Create(ctx, tenant, api.NoteInput{ProjectID: p2.ID, Type: "ce:Note", Title: "other-project", Body: "x"})

		all, err := ns.ListByProject(ctx, tenant, p1.ID, api.NoteFilter{})
		if err != nil {
			t.Fatalf("ListByProject(no filter): %v", err)
		}
		if len(all) != 2 {
			t.Errorf("List p1 no-filter: got %d, want 2", len(all))
		}

		justNotes, err := ns.ListByProject(ctx, tenant, p1.ID, api.NoteFilter{Type: "ce:Note"})
		if err != nil {
			t.Fatalf("ListByProject(type): %v", err)
		}
		if len(justNotes) != 1 {
			t.Errorf("List p1 type=ce:Note: got %d, want 1", len(justNotes))
		}
		if len(justNotes) > 0 && justNotes[0].Title != "n1" {
			t.Errorf("filtered title: got %q, want n1", justNotes[0].Title)
		}
	})
}

// Cross-tenant ListByProject must return zero rows — never the foreign
// tenant's notes.
func TestNoteStore_List_CrossTenantReturnsEmpty(t *testing.T) {
	newNotesPool(t, "brain_notes_list_xt", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		bProj, _ := ps.Create(ctx, tenantB, "b-proj", "", "")
		_, _ = ns.Create(ctx, tenantB, api.NoteInput{ProjectID: bProj.ID, Title: "secret", Body: "x"})

		out, err := ns.ListByProject(ctx, tenantA, bProj.ID, api.NoteFilter{})
		if err != nil && !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("ListByProject cross-tenant: unexpected err %v", err)
		}
		if len(out) != 0 {
			t.Errorf("cross-tenant List leaked %d notes", len(out))
		}
	})
}

func TestNoteStore_Link_HappyAndDuplicate(t *testing.T) {
	newNotesPool(t, "brain_notes_link", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		from, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "from", Body: "x"})
		to, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "to", Body: "y"})

		e, err := ns.Link(ctx, tenant, from.ID, to.ID, "ce:references")
		if err != nil {
			t.Fatalf("Link: %v", err)
		}
		if e.FromNote != from.ID || e.ToNote != to.ID {
			t.Errorf("Link: got %+v", e)
		}
		if e.RelType != "ce:references" {
			t.Errorf("rel_type: got %q, want ce:references", e.RelType)
		}

		// Duplicate must hit the UNIQUE(from_note, to_note, rel_type) constraint
		// and be reported as ErrEdgeAlreadyExists.
		_, err = ns.Link(ctx, tenant, from.ID, to.ID, "ce:references")
		if !errors.Is(err, api.ErrEdgeAlreadyExists) {
			t.Fatalf("duplicate Link: got %v, want ErrEdgeAlreadyExists", err)
		}
	})
}

func TestNoteStore_Link_CrossTenantToNoteReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_notes_link_xt", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		pA, _ := ps.Create(ctx, tenantA, "pA", "", "")
		pB, _ := ps.Create(ctx, tenantB, "pB", "", "")
		fromA, _ := ns.Create(ctx, tenantA, api.NoteInput{ProjectID: pA.ID, Title: "fromA", Body: "x"})
		toB, _ := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: pB.ID, Title: "toB", Body: "y"})

		_, err := ns.Link(ctx, tenantA, fromA.ID, toB.ID, "ce:references")
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("Link cross-tenant to_note: got %v, want ErrNoteNotFound", err)
		}
	})
}

// ProjectExistsForTenant returns true for the owner tenant and false for
// another tenant — used by the list handler to distinguish 404 from 200+[].
func TestNoteStore_ProjectExistsForTenant(t *testing.T) {
	newNotesPool(t, "brain_notes_proj_exists", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		proj, _ := ps.Create(ctx, tenantA, "p", "", "")

		exists, err := ns.ProjectExistsForTenant(ctx, tenantA, proj.ID)
		if err != nil {
			t.Fatalf("ProjectExistsForTenant(owner): %v", err)
		}
		if !exists {
			t.Error("ProjectExistsForTenant: got false, want true for owner tenant")
		}

		exists, err = ns.ProjectExistsForTenant(ctx, tenantB, proj.ID)
		if err != nil {
			t.Fatalf("ProjectExistsForTenant(non-owner): %v", err)
		}
		if exists {
			t.Error("ProjectExistsForTenant: got true, want false for non-owner tenant")
		}
	})
}

// ListByProject must return at most 500 rows regardless of how many notes
// exist. This pins the hard cap added to prevent unbounded result sets.
func TestNoteStore_ListByProject_HardLimit500(t *testing.T) {
	newNotesPool(t, "brain_notes_limit500", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")

		// Insert 600 rows in a single batch via raw SQL for speed.
		_, err := pool.Exec(ctx, `
			INSERT INTO notes (project_id, type, title, body, frontmatter, aliases)
			SELECT $1, 'ce:Note', 'note-' || g, '', '{}'::jsonb, '{}'::text[]
			FROM generate_series(1, 600) g
		`, proj.ID)
		if err != nil {
			t.Fatalf("bulk insert: %v", err)
		}

		got, err := ns.ListByProject(ctx, tenant, proj.ID, api.NoteFilter{})
		if err != nil {
			t.Fatalf("ListByProject: %v", err)
		}
		if len(got) != 500 {
			t.Errorf("ListByProject with 600 rows: got %d, want 500 (hard cap)", len(got))
		}
	})
}

// Link between notes in different projects (same tenant) must return
// ErrNoteNotFound — cross-project edges are not permitted.
func TestNoteStore_Link_CrossProjectReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_notes_link_xproj", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		p1, _ := ps.Create(ctx, tenant, "p1", "", "")
		p2, _ := ps.Create(ctx, tenant, "p2", "", "")
		from, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: p1.ID, Title: "from", Body: "x"})
		to, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: p2.ID, Title: "to", Body: "y"})

		_, err := ns.Link(ctx, tenant, from.ID, to.ID, "ce:references")
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("Link cross-project: got %v, want ErrNoteNotFound", err)
		}
	})
}

// DB-layer self-link guard: Link(ctx, tenant, id, id, relType) must return
// ErrNoteSelfLink before ever hitting the database. Defense-in-depth against
// removing the handler-layer check.
func TestNoteStore_Link_SelfLink(t *testing.T) {
	newNotesPool(t, "brain_notes_link_self", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		n, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "self", Body: "x"})

		_, err := ns.Link(ctx, tenant, n.ID, n.ID, "ce:references")
		if !errors.Is(err, api.ErrNoteSelfLink) {
			t.Fatalf("Link self: got %v, want ErrNoteSelfLink", err)
		}
	})
}

// ProjectStore.Delete must cascade-delete notes (covered by existing
// projects test), and now also edges referencing those notes. This is a
// schema-level guarantee but worth pinning so a future migration doesn't
// regress it.
func TestNoteStore_ProjectDelete_CascadesEdges(t *testing.T) {
	newNotesPool(t, "brain_notes_cascade_edges", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		from, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "f", Body: "x"})
		to, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "t", Body: "y"})
		if _, err := ns.Link(ctx, tenant, from.ID, to.ID, "ce:references"); err != nil {
			t.Fatalf("Link: %v", err)
		}

		// Pre: 1 edge.
		var n int
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM edges WHERE project_id=$1`, proj.ID).Scan(&n); err != nil {
			t.Fatalf("count edges pre: %v", err)
		}
		if n != 1 {
			t.Fatalf("edges pre-delete: got %d, want 1", n)
		}

		if err := ps.Delete(ctx, tenant, proj.ID); err != nil {
			t.Fatalf("project Delete: %v", err)
		}

		if err := pool.QueryRow(ctx, `SELECT count(*) FROM edges WHERE project_id=$1`, proj.ID).Scan(&n); err != nil {
			t.Fatalf("count edges post: %v", err)
		}
		if n != 0 {
			t.Errorf("edges post-delete: got %d, want 0 (ON DELETE CASCADE)", n)
		}
	})
}

// ListByProject must apply f.Limit and f.Offset (sauce-qll). With three rows
// inserted in known order, Limit=1 returns one row and Offset=1 skips the
// first. Pins the SQL contract against a mutation that drops LIMIT/OFFSET.
func TestNoteStore_ListByProject_LimitAndOffset(t *testing.T) {
	newNotesPool(t, "brain_notes_limit_offset", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		// Insert sequentially so created_at differs (timestamp resolution is
		// microseconds; sequential inserts inside a single test give
		// monotonically increasing values).
		for i := 0; i < 3; i++ {
			if _, err := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "n", Body: ""}); err != nil {
				t.Fatalf("seed %d: %v", i, err)
			}
		}

		one, err := ns.ListByProject(ctx, tenant, proj.ID, api.NoteFilter{Limit: 1})
		if err != nil {
			t.Fatalf("ListByProject limit=1: %v", err)
		}
		if len(one) != 1 {
			t.Errorf("limit=1: got %d rows, want 1", len(one))
		}

		offset := api.NoteFilter{Limit: 5, Offset: 1}
		skipped, err := ns.ListByProject(ctx, tenant, proj.ID, offset)
		if err != nil {
			t.Fatalf("ListByProject offset=1: %v", err)
		}
		if len(skipped) != 2 {
			t.Errorf("offset=1 limit=5 of 3 rows: got %d, want 2", len(skipped))
		}
	})
}

// DeleteInProject must succeed only when the note belongs to projectID
// within tenantID. Three negative cases all produce ErrNoteNotFound and the
// note must still exist after the rejected delete — pins the tenant
// subselect and project_id gate at the SQL layer.
func TestNoteStore_DeleteInProject_TenantAndProjectGated(t *testing.T) {
	newNotesPool(t, "brain_notes_del_in_proj", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		pA, _ := ps.Create(ctx, tenantA, "pA", "", "")
		pAOther, _ := ps.Create(ctx, tenantA, "pAOther", "", "")
		pB, _ := ps.Create(ctx, tenantB, "pB", "", "")
		nA, _ := ns.Create(ctx, tenantA, api.NoteInput{ProjectID: pA.ID, Title: "A", Body: "x"})
		nB, _ := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: pB.ID, Title: "B", Body: "y"})

		// Cross-tenant: tenantB cannot delete a tenantA note even via the
		// correct project_id.
		if err := ns.DeleteInProject(ctx, tenantB, pA.ID, nA.ID); !errors.Is(err, api.ErrNoteNotFound) {
			t.Errorf("cross-tenant delete: got %v, want ErrNoteNotFound", err)
		}
		// Cross-project (same tenant): note belongs to pA but caller passes pAOther.
		if err := ns.DeleteInProject(ctx, tenantA, pAOther.ID, nA.ID); !errors.Is(err, api.ErrNoteNotFound) {
			t.Errorf("cross-project delete: got %v, want ErrNoteNotFound", err)
		}
		// Cross-tenant where caller blindly passes the foreign tenant's
		// project — must still not delete.
		if err := ns.DeleteInProject(ctx, tenantA, pB.ID, nB.ID); !errors.Is(err, api.ErrNoteNotFound) {
			t.Errorf("foreign-tenant project delete: got %v, want ErrNoteNotFound", err)
		}

		// All three rejected deletes must have left the rows intact.
		var count int
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM notes WHERE id IN ($1,$2)`, nA.ID, nB.ID).Scan(&count); err != nil {
			t.Fatalf("count: %v", err)
		}
		if count != 2 {
			t.Errorf("rejected deletes mutated DB: surviving rows %d, want 2", count)
		}

		// Sanity: the correct-tenant + correct-project delete succeeds.
		if err := ns.DeleteInProject(ctx, tenantA, pA.ID, nA.ID); err != nil {
			t.Errorf("happy-path DeleteInProject: %v", err)
		}
	})
}

// LinkInProject must reject self-links, cross-tenant endpoints, and
// cross-project endpoints. Successful links round-trip the rel_type. Pins
// every branch of the SQL contract against ANY/COUNT mutations.
func TestNoteStore_LinkInProject_GuardsAndHappyPath(t *testing.T) {
	newNotesPool(t, "brain_notes_link_in_proj", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		pA, _ := ps.Create(ctx, tenantA, "pA", "", "")
		pAOther, _ := ps.Create(ctx, tenantA, "pAOther", "", "")
		pB, _ := ps.Create(ctx, tenantB, "pB", "", "")
		from, _ := ns.Create(ctx, tenantA, api.NoteInput{ProjectID: pA.ID, Title: "from", Body: "x"})
		to, _ := ns.Create(ctx, tenantA, api.NoteInput{ProjectID: pA.ID, Title: "to", Body: "y"})
		other, _ := ns.Create(ctx, tenantA, api.NoteInput{ProjectID: pAOther.ID, Title: "other", Body: "z"})
		foreign, _ := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: pB.ID, Title: "foreign", Body: "w"})

		// Self-link.
		if _, err := ns.LinkInProject(ctx, tenantA, pA.ID, from.ID, from.ID, "ce:references"); !errors.Is(err, api.ErrNoteSelfLink) {
			t.Errorf("self-link: got %v, want ErrNoteSelfLink", err)
		}
		// Cross-project (to lives in pAOther).
		if _, err := ns.LinkInProject(ctx, tenantA, pA.ID, from.ID, other.ID, "ce:references"); !errors.Is(err, api.ErrNoteNotFound) {
			t.Errorf("cross-project to: got %v, want ErrNoteNotFound", err)
		}
		// Cross-tenant (to lives in tenantB).
		if _, err := ns.LinkInProject(ctx, tenantA, pA.ID, from.ID, foreign.ID, "ce:references"); !errors.Is(err, api.ErrNoteNotFound) {
			t.Errorf("cross-tenant to: got %v, want ErrNoteNotFound", err)
		}
		// Wrong tenant trying to link two notes that genuinely live in pA.
		if _, err := ns.LinkInProject(ctx, tenantB, pA.ID, from.ID, to.ID, "ce:references"); !errors.Is(err, api.ErrNoteNotFound) {
			t.Errorf("foreign-tenant link of pA notes: got %v, want ErrNoteNotFound", err)
		}

		// Happy path with explicit rel_type.
		e, err := ns.LinkInProject(ctx, tenantA, pA.ID, from.ID, to.ID, "ce:references")
		if err != nil {
			t.Fatalf("happy LinkInProject: %v", err)
		}
		if e.RelType != "ce:references" || e.FromNote != from.ID || e.ToNote != to.ID || e.ProjectID != pA.ID {
			t.Errorf("happy LinkInProject row: got %+v", e)
		}
		// Duplicate must surface as ErrEdgeAlreadyExists.
		if _, err := ns.LinkInProject(ctx, tenantA, pA.ID, from.ID, to.ID, "ce:references"); !errors.Is(err, api.ErrEdgeAlreadyExists) {
			t.Errorf("duplicate LinkInProject: got %v, want ErrEdgeAlreadyExists", err)
		}
	})
}

// LinkInProject defaults rel_type to "ce:references" when the caller passes
// the empty string. Pins the default-value branch in the DB layer.
func TestNoteStore_LinkInProject_DefaultRelType(t *testing.T) {
	newNotesPool(t, "brain_notes_link_default_rel", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")
		from, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "f", Body: "x"})
		to, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: proj.ID, Title: "t", Body: "y"})

		e, err := ns.LinkInProject(ctx, tenant, proj.ID, from.ID, to.ID, "")
		if err != nil {
			t.Fatalf("LinkInProject empty rel_type: %v", err)
		}
		if e.RelType != "ce:references" {
			t.Errorf("default rel_type: got %q, want ce:references", e.RelType)
		}
	})
}

// TestNoteStore_LinkInProject_FromCrossProject: symmetric to the existing
// cross-project TO test. The FROM note belongs to a different project; the
// link must be rejected with ErrNoteNotFound.
func TestNoteStore_LinkInProject_FromCrossProject(t *testing.T) {
	newNotesPool(t, "brain_notes_link_from_xproj", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		pA, _ := ps.Create(ctx, tenant, "pA", "", "")
		pB, _ := ps.Create(ctx, tenant, "pB", "", "")
		fromInB, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: pB.ID, Title: "from-b", Body: "x"})
		toInA, _ := ns.Create(ctx, tenant, api.NoteInput{ProjectID: pA.ID, Title: "to-a", Body: "y"})

		// from is in pB; linking via pA must fail (cross-project FROM).
		_, err := ns.LinkInProject(ctx, tenant, pA.ID, fromInB.ID, toInA.ID, "ce:references")
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("LinkInProject cross-project from: got %v, want ErrNoteNotFound", err)
		}
	})
}

// TestNoteStore_AuthorFields_RoundTrip is the SQL-level mutation guard for
// sauce-pvqv. It exercises the real Postgres path so that scanNote's column
// order, every SELECT's column list, and the Create INSERT/RETURNING SQL are
// all locked. The api-package tests cover the handler/store interface using
// the in-memory fake, but the fake cannot detect e.g. swapping the
// author_type/author_id scan args or dropping author_id from a SELECT —
// those mutations only manifest against a real DB.
//
// Three rows are created to cover the full COALESCE(NULLIF(...)) matrix:
//   - explicit AgentAuthor + non-empty AuthorID
//   - explicit empty strings (the "" sentinel that should fall through to
//     the column default for author_type and SQL NULL for author_id)
//   - omitted entirely (zero-valued NoteInput fields, same defaults expected)
//
// Each row is then read back via Get and ListByProject so a column-list
// mutation on either path fails the test.
func TestNoteStore_AuthorFields_RoundTrip(t *testing.T) {
	newNotesPool(t, "brain_notes_author_rt", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}

		extractorID := "finch-extractor:claude-haiku-4-5:1.0.0"
		agentNote, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID:  proj.ID,
			Title:      "agent",
			Body:       "x",
			AuthorType: "ce:AgentAuthor",
			AuthorID:   &extractorID,
		})
		if err != nil {
			t.Fatalf("Create agent: %v", err)
		}
		if agentNote.AuthorType != "ce:AgentAuthor" {
			t.Errorf("agent AuthorType after Create: got %q, want ce:AgentAuthor", agentNote.AuthorType)
		}
		if agentNote.AuthorID == nil || *agentNote.AuthorID != extractorID {
			t.Errorf("agent AuthorID after Create: got %v, want %q", agentNote.AuthorID, extractorID)
		}

		empty := ""
		emptyNote, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID:  proj.ID,
			Title:      "empty",
			Body:       "y",
			AuthorType: "",     // exercises NULLIF($N,'') -> COALESCE -> default
			AuthorID:   &empty, // *string("") flattened by store; NULLIF($N,'') -> NULL
		})
		if err != nil {
			t.Fatalf("Create empty: %v", err)
		}
		if emptyNote.AuthorType != "ce:HumanAuthor" {
			t.Errorf("empty AuthorType: got %q, want default ce:HumanAuthor", emptyNote.AuthorType)
		}
		if emptyNote.AuthorID != nil {
			t.Errorf("empty AuthorID: got %v, want nil", emptyNote.AuthorID)
		}

		omittedNote, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID,
			Title:     "omitted",
			Body:      "z",
			// AuthorType and AuthorID left zero-valued.
		})
		if err != nil {
			t.Fatalf("Create omitted: %v", err)
		}
		if omittedNote.AuthorType != "ce:HumanAuthor" {
			t.Errorf("omitted AuthorType: got %q, want default ce:HumanAuthor", omittedNote.AuthorType)
		}
		if omittedNote.AuthorID != nil {
			t.Errorf("omitted AuthorID: got %v, want nil", omittedNote.AuthorID)
		}

		// Get round-trip: locks the column order in Get's SELECT.
		gotAgent, err := ns.Get(ctx, tenant, agentNote.ID)
		if err != nil {
			t.Fatalf("Get agent: %v", err)
		}
		if gotAgent.AuthorType != "ce:AgentAuthor" {
			t.Errorf("Get agent AuthorType: got %q, want ce:AgentAuthor", gotAgent.AuthorType)
		}
		if gotAgent.AuthorID == nil || *gotAgent.AuthorID != extractorID {
			t.Errorf("Get agent AuthorID: got %v, want %q", gotAgent.AuthorID, extractorID)
		}
		gotOmitted, err := ns.Get(ctx, tenant, omittedNote.ID)
		if err != nil {
			t.Fatalf("Get omitted: %v", err)
		}
		if gotOmitted.AuthorType != "ce:HumanAuthor" || gotOmitted.AuthorID != nil {
			t.Errorf("Get omitted: got type=%q id=%v, want ce:HumanAuthor + nil", gotOmitted.AuthorType, gotOmitted.AuthorID)
		}

		// ListByProject round-trip: locks the column order in List's SELECT.
		listed, err := ns.ListByProject(ctx, tenant, proj.ID, api.NoteFilter{})
		if err != nil {
			t.Fatalf("ListByProject: %v", err)
		}
		if len(listed) != 3 {
			t.Fatalf("ListByProject: got %d rows, want 3", len(listed))
		}
		byID := map[uuid.UUID]api.Note{}
		for _, n := range listed {
			byID[n.ID] = n
		}
		if got := byID[agentNote.ID]; got.AuthorType != "ce:AgentAuthor" || got.AuthorID == nil || *got.AuthorID != extractorID {
			t.Errorf("List agent row: got type=%q id=%v, want AgentAuthor + %q", got.AuthorType, got.AuthorID, extractorID)
		}
		if got := byID[omittedNote.ID]; got.AuthorType != "ce:HumanAuthor" || got.AuthorID != nil {
			t.Errorf("List omitted row: got type=%q id=%v, want HumanAuthor + nil", got.AuthorType, got.AuthorID)
		}
	})
}

// TestNoteStore_AuthorFields_UpdatePreserves locks the SQL contract that
// Update's SET clause omits author_type / author_id (sauce-pvqv C1). The sibling
// RoundTrip test exercises Create -> Get -> ListByProject but never calls
// Update — which means the Update RETURNING column list (modified to include
// author fields so the unchanged values are returned to the caller) has no
// regression coverage at the SQL layer. A column-order swap or a dropped
// author_id from RETURNING would slip past the in-memory fake (which never
// touches SQL) and past every other db test.
//
// Pinned:
//   - Create with explicit AgentAuthor + non-empty AuthorID.
//   - Update with NoteInput that omits author fields entirely (Type / Title /
//     Body / ProjectID only). The store's SET clause must NOT touch
//     author_type / author_id; the RETURNING clause must read them back.
//   - The returned Note from Update carries the original author fields.
//   - A subsequent Get confirms DB persistence (not just the RETURNING shape).
func TestNoteStore_AuthorFields_UpdatePreserves(t *testing.T) {
	newNotesPool(t, "brain_notes_author_upd", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}

		extractorID := "test-agent-2"
		created, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID:  proj.ID,
			Title:      "original",
			Body:       "original body",
			AuthorType: "ce:AgentAuthor",
			AuthorID:   &extractorID,
		})
		if err != nil {
			t.Fatalf("Create: %v", err)
		}

		// PUT-equivalent Update: full-replace shape with no author fields. The
		// store's SET clause must leave author_type / author_id untouched, and
		// RETURNING must read the unchanged values back into the api.Note.
		updated, err := ns.Update(ctx, tenant, created.ID, api.NoteInput{
			ProjectID: proj.ID,
			Type:      "ce:Note",
			Title:     "new",
			Body:      "new body",
		})
		if err != nil {
			t.Fatalf("Update: %v", err)
		}
		if updated.Title != "new" || updated.Body != "new body" {
			t.Errorf("Update mutable fields: title=%q body=%q, want new/new body", updated.Title, updated.Body)
		}
		if updated.AuthorType != "ce:AgentAuthor" {
			t.Errorf("Update returned AuthorType: got %q, want ce:AgentAuthor (immutable)", updated.AuthorType)
		}
		if updated.AuthorID == nil || *updated.AuthorID != extractorID {
			t.Errorf("Update returned AuthorID: got %v, want %q (immutable)", updated.AuthorID, extractorID)
		}

		// Get confirms the row in the DB still carries the original author
		// fields — guards against a RETURNING-shape coincidence that
		// silently masks a bad SET clause.
		got, err := ns.Get(ctx, tenant, created.ID)
		if err != nil {
			t.Fatalf("Get after Update: %v", err)
		}
		if got.AuthorType != "ce:AgentAuthor" {
			t.Errorf("Get AuthorType after Update: got %q, want ce:AgentAuthor", got.AuthorType)
		}
		if got.AuthorID == nil || *got.AuthorID != extractorID {
			t.Errorf("Get AuthorID after Update: got %v, want %q", got.AuthorID, extractorID)
		}
	})
}
