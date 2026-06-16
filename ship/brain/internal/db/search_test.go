package db_test

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
)

// TestNoteStore_Search_TenantIsolation: a tenant must never see another
// tenant's notes via search, even when sharing the same projectID input.
// Mutation: dropping the projects-JOIN tenant filter would leak rows.
func TestNoteStore_Search_TenantIsolation(t *testing.T) {
	newNotesPool(t, "brain_notes_search_xt", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()
		pA, _ := ps.Create(ctx, tenantA, "pA", "", "")
		pB, _ := ps.Create(ctx, tenantB, "pB", "", "")
		if _, err := ns.Create(ctx, tenantA, api.NoteInput{ProjectID: pA.ID, Title: "alpha", Body: "secret content"}); err != nil {
			t.Fatalf("seed A: %v", err)
		}
		if _, err := ns.Create(ctx, tenantB, api.NoteInput{ProjectID: pB.ID, Title: "beta", Body: "secret content"}); err != nil {
			t.Fatalf("seed B: %v", err)
		}

		// Tenant A asks for B's project — must be empty (or ErrNoteNotFound), never B's rows.
		out, err := ns.Search(ctx, tenantA, pB.ID, api.SearchOptions{Query: "secret", Limit: 10})
		if err == nil {
			if len(out) != 0 {
				t.Fatalf("cross-tenant search leaked %d rows", len(out))
			}
		}
		// Tenant A asking for own project finds A's row.
		out, err = ns.Search(ctx, tenantA, pA.ID, api.SearchOptions{Query: "secret", Limit: 10})
		if err != nil {
			t.Fatalf("Search own: %v", err)
		}
		if len(out) != 1 {
			t.Fatalf("Search own: got %d, want 1", len(out))
		}
		if out[0].Title != "alpha" {
			t.Errorf("Search title: got %q, want alpha", out[0].Title)
		}
	})
}

// TestNoteStore_Search_TypeFilter: seeding two notes with different types and
// searching with Type="ce:Note" must return only the matching note.
// Mutation: removing the $4 type filter in the SQL would return both notes.
func TestNoteStore_Search_TypeFilter(t *testing.T) {
	newNotesPool(t, "brain_notes_search_type", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")

		if _, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID, Title: "alpha note", Body: "search content", Type: "ce:Note",
		}); err != nil {
			t.Fatalf("seed ce:Note: %v", err)
		}
		if _, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID, Title: "beta term", Body: "search content", Type: "ce:Term",
		}); err != nil {
			t.Fatalf("seed ce:Term: %v", err)
		}

		out, err := ns.Search(ctx, tenant, proj.ID, api.SearchOptions{Query: "search", Type: "ce:Note", Limit: 10})
		if err != nil {
			t.Fatalf("Search: %v", err)
		}
		if len(out) != 1 {
			t.Fatalf("Search with type filter: got %d results, want 1", len(out))
		}
		if out[0].Title != "alpha note" {
			t.Errorf("Search type filter: got title %q, want %q", out[0].Title, "alpha note")
		}
	})
}

// TestNoteStore_Search_AliasesRoundTrip: aliases set at ingest must appear on
// every SearchResult. Mutation: removing n.aliases from the SELECT clause would
// return nil/empty aliases, breaking the Wave 13 canonical-id contract.
func TestNoteStore_Search_AliasesRoundTrip(t *testing.T) {
	newNotesPool(t, "brain_notes_search_aliases", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")

		if _, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID,
			Title:     "specific yield",
			Body:      "solar panel efficiency metric",
			Aliases:   []string{"kb-0", "kb-00-specific-yield", "running inefficiently"},
		}); err != nil {
			t.Fatalf("seed: %v", err)
		}

		out, err := ns.Search(ctx, tenant, proj.ID, api.SearchOptions{Query: "solar panel", Limit: 10})
		if err != nil {
			t.Fatalf("Search: %v", err)
		}
		if len(out) != 1 {
			t.Fatalf("Search: got %d results, want 1", len(out))
		}
		got := out[0].Aliases
		if len(got) != 3 {
			t.Fatalf("Aliases: got %v (len %d), want 3 items", got, len(got))
		}
		if got[0] != "kb-0" {
			t.Errorf("Aliases[0]: got %q, want %q", got[0], "kb-0")
		}
		if got[1] != "kb-00-specific-yield" {
			t.Errorf("Aliases[1]: got %q, want %q", got[1], "kb-00-specific-yield")
		}
	})
}

// TestNoteStore_Search_RankingOrder: ts_rank_cd descending, with created_at
// DESC tiebreaker. The denser-keyword note must come back first.
func TestNoteStore_Search_RankingOrder(t *testing.T) {
	newNotesPool(t, "brain_notes_search_rank", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, _ := ps.Create(ctx, tenant, "p", "", "")

		// "frog" appears once in note A's body, three times in note B's body.
		// ts_rank_cd should rank B above A.
		if _, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID, Title: "A title", Body: "the frog jumped",
		}); err != nil {
			t.Fatalf("seed A: %v", err)
		}
		if _, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID, Title: "B title frog", Body: "frog frog frog",
		}); err != nil {
			t.Fatalf("seed B: %v", err)
		}

		out, err := ns.Search(ctx, tenant, proj.ID, api.SearchOptions{Query: "frog", Limit: 10})
		if err != nil {
			t.Fatalf("Search: %v", err)
		}
		if len(out) != 2 {
			t.Fatalf("Search: got %d, want 2", len(out))
		}
		if out[0].Title != "B title frog" {
			t.Errorf("rank order: first=%q, want %q (denser match)", out[0].Title, "B title frog")
		}
		if out[0].Score < out[1].Score {
			t.Errorf("scores not desc: %v then %v", out[0].Score, out[1].Score)
		}
	})
}
