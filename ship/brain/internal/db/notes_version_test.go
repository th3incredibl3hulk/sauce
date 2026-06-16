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

// TestNoteStore_Version_FreshNoteIsOne creates a note and asserts that the
// returned Version field is 1. Pins the DEFAULT 1 clause on the version column
// and the scanNote column order change that adds version.
func TestNoteStore_Version_FreshNoteIsOne(t *testing.T) {
	newNotesPool(t, "brain_notes_ver_fresh", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}
		n, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID,
			Title:     "fresh",
			Body:      "body",
		})
		if err != nil {
			t.Fatalf("Create: %v", err)
		}
		if n.Version != 1 {
			t.Errorf("fresh note Version: got %d, want 1", n.Version)
		}
	})
}

// TestNoteStore_Version_IncrementsOnUpdate creates a note (version=1), calls
// Update, and asserts the returned note has version=2. A second Get must also
// return version=2, confirming the increment is persisted.
func TestNoteStore_Version_IncrementsOnUpdate(t *testing.T) {
	newNotesPool(t, "brain_notes_ver_incr", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}
		created, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID,
			Title:     "v1",
			Body:      "body",
		})
		if err != nil {
			t.Fatalf("Create: %v", err)
		}
		if created.Version != 1 {
			t.Fatalf("seed note version: got %d, want 1", created.Version)
		}

		updated, err := ns.Update(ctx, tenant, created.ID, api.NoteInput{
			ProjectID: proj.ID,
			Type:      "ce:Note",
			Title:     "v2",
			Body:      "body2",
		})
		if err != nil {
			t.Fatalf("Update: %v", err)
		}
		if updated.Version != 2 {
			t.Errorf("updated note Version (returned): got %d, want 2", updated.Version)
		}

		got, err := ns.Get(ctx, tenant, created.ID)
		if err != nil {
			t.Fatalf("Get after Update: %v", err)
		}
		if got.Version != 2 {
			t.Errorf("Get after Update Version: got %d, want 2 (persisted)", got.Version)
		}
	})
}

// TestNoteStore_Version_MismatchReturnsConflict creates a note at version 1,
// then calls Update with Version=2 (wrong). The store must return
// api.ErrVersionConflict, not api.ErrNoteNotFound or nil.
func TestNoteStore_Version_MismatchReturnsConflict(t *testing.T) {
	newNotesPool(t, "brain_notes_ver_mismatch", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}
		created, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID,
			Title:     "original",
			Body:      "body",
		})
		if err != nil {
			t.Fatalf("Create: %v", err)
		}

		// Note is at version 1; pass version=2 (wrong) — must get conflict.
		_, err = ns.Update(ctx, tenant, created.ID, api.NoteInput{
			ProjectID: proj.ID,
			Type:      "ce:Note",
			Title:     "conflicting edit",
			Body:      "body",
			Version:   2,
		})
		if !errors.Is(err, api.ErrVersionConflict) {
			t.Fatalf("Update with wrong version: got %v, want api.ErrVersionConflict", err)
		}

		// The row must not have been mutated.
		got, err := ns.Get(ctx, tenant, created.ID)
		if err != nil {
			t.Fatalf("Get after failed update: %v", err)
		}
		if got.Title != "original" {
			t.Errorf("row mutated despite version mismatch: title=%q", got.Title)
		}
		if got.Version != 1 {
			t.Errorf("version mutated despite conflict: got %d, want 1", got.Version)
		}
	})
}

// TestNoteStore_Version_ZeroBypassesCheck creates a note at version 1, then
// calls Update with Version=0. The zero sentinel means "no version check" and
// the update must succeed.
func TestNoteStore_Version_ZeroBypassesCheck(t *testing.T) {
	newNotesPool(t, "brain_notes_ver_bypass", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "p", "", "")
		if err != nil {
			t.Fatalf("seed project: %v", err)
		}
		created, err := ns.Create(ctx, tenant, api.NoteInput{
			ProjectID: proj.ID,
			Title:     "original",
			Body:      "body",
		})
		if err != nil {
			t.Fatalf("Create: %v", err)
		}

		updated, err := ns.Update(ctx, tenant, created.ID, api.NoteInput{
			ProjectID: proj.ID,
			Type:      "ce:Note",
			Title:     "bypassed",
			Body:      "body",
			Version:   0, // zero = no check
		})
		if err != nil {
			t.Fatalf("Update with Version=0: got %v, want nil (version bypass)", err)
		}
		if updated.Title != "bypassed" {
			t.Errorf("Update title: got %q, want bypassed", updated.Title)
		}
	})
}

// TestNoteStore_Version_NotFoundIsNotConflict asserts that when the note does
// not exist the store returns api.ErrNoteNotFound, not api.ErrVersionConflict.
// The error-disambiguation contract: existence failure and version failure must
// be distinguishable so the handler can produce 404 vs 412.
func TestNoteStore_Version_NotFoundIsNotConflict(t *testing.T) {
	newNotesPool(t, "brain_notes_ver_notfound", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		missingID := uuid.New()

		_, err := ns.Update(ctx, tenant, missingID, api.NoteInput{
			Type:    "ce:Note",
			Title:   "ghost",
			Body:    "body",
			Version: 1,
		})
		if errors.Is(err, api.ErrVersionConflict) {
			t.Fatal("non-existent note returned ErrVersionConflict; want ErrNoteNotFound")
		}
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("non-existent note: got %v, want api.ErrNoteNotFound", err)
		}
	})
}
