package db_test

// mcp_logs_test.go — DB-level tests for ListMCPCallLog.
// These tests pin the cursor-resolution project_id scope and the
// OutputSize byte semantics. They require a real Postgres instance.

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
)

// insertCallLog inserts an mcp_call_log row with an explicit created_at,
// returning the new row's id. We bypass WriteMCPCallLog because the store
// API does not surface created_at, and these tests need deterministic
// interleaved timestamps across two projects.
func insertCallLog(
	ctx context.Context,
	t *testing.T,
	pool *pgxpool.Pool,
	projectID uuid.UUID,
	serverID, toolName string,
	output any,
	createdAt time.Time,
) uuid.UUID {
	t.Helper()
	var id uuid.UUID
	err := pool.QueryRow(ctx,
		`INSERT INTO mcp_call_log
		   (project_id, server_id, tool_name, input, output, created_at)
		 VALUES ($1, $2, $3, $4::jsonb, $5::jsonb, $6)
		 RETURNING id`,
		projectID, serverID, toolName, `{}`, output, createdAt,
	).Scan(&id)
	if err != nil {
		t.Fatalf("insert mcp_call_log: %v", err)
	}
	return id
}

// TestMCPCallLogStore_ListMCPCallLog_CrossProjectCursorIgnored is the
// regression guard for cross-project cursor leakage. The cursor PK lookup MUST scope by
// project_id — passing a `before` UUID belonging to a different project
// must return an empty page and a nil cursor, not bleed rows from the
// queried project starting at the wrong keyset position.
//
// Setup:
//
//	tenant T, projects A and B (different IDs)
//	5 rows in A, 5 rows in B; created_at values interleaved so neither
//	project's rows are contiguous in time.
//
// Steps:
//  1. List(A, limit=3) → expect 3 rows from A and a non-nil cursor.
//  2. List(A, limit=3, before=cursor-from-A) → expect more rows, all
//     belonging to A. (Sanity: same-project cursor still works.)
//  3. List(A, limit=3, before=<id from B>) → expect empty slice, nil
//     cursor, no error. (The bug: returns rows from A starting at B's
//     keyset position.)
func TestMCPCallLogStore_ListMCPCallLog_CrossProjectCursorIgnored(t *testing.T) {
	newMCPPool(t, "brain_mcp_logs_xproj_cursor", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		projA, err := ps.Create(ctx, tenant, "proj-a", "", "")
		if err != nil {
			t.Fatalf("create project A: %v", err)
		}
		projB, err := ps.Create(ctx, tenant, "proj-b", "", "")
		if err != nil {
			t.Fatalf("create project B: %v", err)
		}

		// Interleaved timestamps. Most-recent first when ordered DESC:
		//   t=10 A4   t=9  B4   t=8  A3   t=7  B3   t=6  A2
		//   t=5  B2   t=4  A1   t=3  B1   t=2  A0   t=1  B0
		base := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
		bIDs := make([]uuid.UUID, 0, 5)
		for i := 0; i < 5; i++ {
			// A row at slot 2*i+2, B row at slot 2*i+1.
			insertCallLog(ctx, t, pool, projA.ID, "explore", "search_notes",
				`{}`, base.Add(time.Duration(2*i+2)*time.Second))
			bID := insertCallLog(ctx, t, pool, projB.ID, "explore", "get_note",
				`{}`, base.Add(time.Duration(2*i+1)*time.Second))
			bIDs = append(bIDs, bID)
		}

		// Step 1: page 1 of A.
		page1, cursorA, err := cs.ListMCPCallLog(ctx, projA.ID, tenant, api.MCPLogListOpts{Limit: 3})
		if err != nil {
			t.Fatalf("List(A) page 1: %v", err)
		}
		if len(page1) != 3 {
			t.Fatalf("List(A) page 1: got %d rows, want 3", len(page1))
		}
		if cursorA == nil {
			t.Fatalf("List(A) page 1: cursor is nil, want non-nil (more rows remain)")
		}
		for _, e := range page1 {
			if e.ProjectID != projA.ID {
				t.Errorf("List(A) page 1: row has ProjectID %s, want %s", e.ProjectID, projA.ID)
			}
		}

		// Step 2: same-project cursor still works (sanity).
		page2, _, err := cs.ListMCPCallLog(ctx, projA.ID, tenant, api.MCPLogListOpts{Limit: 3, Before: cursorA})
		if err != nil {
			t.Fatalf("List(A) page 2: %v", err)
		}
		if len(page2) == 0 {
			t.Fatalf("List(A) page 2: got 0 rows, want >0 (5 A rows total, 3 on page 1, 2 expected on page 2)")
		}
		for _, e := range page2 {
			if e.ProjectID != projA.ID {
				t.Errorf("List(A) page 2: row has ProjectID %s, want %s", e.ProjectID, projA.ID)
			}
		}

		// Step 3: cross-project cursor — `before` is a row id from B,
		// query is scoped to A. The cursor PK lookup must reject this
		// (no matching row when scoped by project_id), yielding an empty
		// page and nil cursor. The bug: lookup ignores project_id, finds
		// B's row, and applies its created_at as a keyset bound against
		// A's rows — producing leaked results.
		bCursor := bIDs[2] // arbitrary B row in the middle
		leak, leakCursor, err := cs.ListMCPCallLog(ctx, projA.ID, tenant, api.MCPLogListOpts{Limit: 3, Before: &bCursor})
		if err != nil {
			t.Fatalf("List(A) cross-project cursor: %v", err)
		}
		if len(leak) != 0 {
			// Diagnostic: which projects did the leaked rows come from?
			projects := make(map[uuid.UUID]int)
			for _, e := range leak {
				projects[e.ProjectID]++
			}
			t.Fatalf("List(A) cross-project cursor: got %d rows, want 0 (cursor belongs to project B = %s; rows came from %v)", len(leak), projB.ID, projects)
		}
		if leakCursor != nil {
			t.Errorf("List(A) cross-project cursor: cursor is %s, want nil", leakCursor)
		}
		// Defense-in-depth: even if step 3's len check is later relaxed,
		// no returned row should belong to projB.
		for _, e := range leak {
			if e.ProjectID == projB.ID {
				t.Errorf("List(A) cross-project cursor: leaked projB row id=%s", e.ID)
			}
		}
	})
}

// TestMCPCallLogStore_ListMCPCallLog_OutputSizeCoalesceUsesLength pins the
// semantics of the OutputSize column. The list query
// uses COALESCE(octet_length(output::text), 0); this test asserts the
// returned OutputSize matches the byte length of the JSON output as
// stored. A future refactor that swaps to a different size measure (e.g.
// pg_column_size, or the raw input byte count) would change this number
// and must update or remove this test consciously.
//
// NOTE: Postgres JSONB normalises whitespace on output. Casting JSONB
// `{"key":"value"}` back to text yields `{"key": "value"}` (16 bytes).
// The expected value below reflects the JSONB-normalised text form,
// which is what octet_length(output::text) actually measures.
func TestMCPCallLogStore_ListMCPCallLog_OutputSizeCoalesceUsesLength(t *testing.T) {
	newMCPPool(t, "brain_mcp_logs_outsize", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "outsize-proj", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Compact JSON written to JSONB. We assert against the
		// JSONB-normalised text form.
		const compact = `{"key":"value"}`
		const jsonbNormalised = `{"key": "value"}` // 16 bytes
		insertCallLog(ctx, t, pool, proj.ID, "explore", "search_notes",
			compact, time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC))

		rows, _, err := cs.ListMCPCallLog(ctx, proj.ID, tenant, api.MCPLogListOpts{Limit: 10})
		if err != nil {
			t.Fatalf("List: %v", err)
		}
		if len(rows) != 1 {
			t.Fatalf("List: got %d rows, want 1", len(rows))
		}
		want := len([]byte(jsonbNormalised))
		if rows[0].OutputSize != want {
			t.Errorf("OutputSize: got %d, want %d (octet_length of JSONB-normalised text %q)",
				rows[0].OutputSize, want, jsonbNormalised)
		}
		// Also assert the SQL itself agrees, so a future refactor that
		// drops octet_length but keeps the same number is caught.
		var dbLen int
		if err := pool.QueryRow(ctx,
			`SELECT octet_length(output::text) FROM mcp_call_log WHERE project_id = $1`,
			proj.ID,
		).Scan(&dbLen); err != nil {
			t.Fatalf("octet_length probe: %v", err)
		}
		if rows[0].OutputSize != dbLen {
			t.Errorf("OutputSize (%d) != octet_length(output::text) (%d) — store no longer uses octet_length",
				rows[0].OutputSize, dbLen)
		}
	})
}

// TestMCPCallLogStore_ListMCPCallLog_UnknownProject_ReturnsEmpty pins the
// production behaviour that motivates the listMCPLogs pre-flight. The JOIN
// through projects produces zero rows for
// an unknown / cross-tenant projectID, so the store returns
// (empty slice, nil cursor, nil error) — NOT ErrMCPLogNotFound. That is
// why the handler MUST call ProjectExistsForTenant before consulting the
// store; otherwise it cannot distinguish "project unknown" (must 404) from
// "project exists but has no rows" (must 200 + []).
//
// This test seeds rows for project A and then calls ListMCPCallLog with
// projectB (a brand-new UUID never inserted), asserting the empty-success
// shape. A future refactor that surfaces ErrMCPLogNotFound from the List
// path would change this contract and must update or remove this test
// consciously — and the handler's pre-flight along with it.
func TestMCPCallLogStore_ListMCPCallLog_UnknownProject_ReturnsEmpty(t *testing.T) {
	newMCPPool(t, "brain_mcp_logs_unknown_proj", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		projA, err := ps.Create(ctx, tenant, "proj-a-known", "", "")
		if err != nil {
			t.Fatalf("create project A: %v", err)
		}
		// Seed a row so we know the table is non-empty — proves the empty
		// result for projB is due to project scoping, not an empty table.
		insertCallLog(ctx, t, pool, projA.ID, "explore", "search_notes",
			`{}`, time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC))

		// Sanity: A has rows under tenant.
		aRows, _, err := cs.ListMCPCallLog(ctx, projA.ID, tenant, api.MCPLogListOpts{Limit: 10})
		if err != nil {
			t.Fatalf("List(A) sanity: %v", err)
		}
		if len(aRows) != 1 {
			t.Fatalf("List(A) sanity: got %d rows, want 1", len(aRows))
		}

		// Unknown project — never inserted, no projects row, no mcp_call_log
		// rows. The JOIN through projects yields zero rows.
		projB := uuid.New()
		bRows, bCursor, err := cs.ListMCPCallLog(ctx, projB, tenant, api.MCPLogListOpts{Limit: 10})
		if err != nil {
			t.Fatalf("List(unknown projB): err=%v, want nil (production must NOT return an error for unknown project)", err)
		}
		if len(bRows) != 0 {
			t.Errorf("List(unknown projB): got %d rows, want 0 (unknown project must yield empty slice — pre-flight in handler is the gate)", len(bRows))
		}
		if bCursor != nil {
			t.Errorf("List(unknown projB): cursor %s, want nil", bCursor)
		}
	})
}

// TestMCPCallLogStore_GetMCPCallLog_NullOutput pins the read-side semantics
// for SQL NULL in the output column: the returned MCPCallLogDetail.Output
// must be a nil json.RawMessage, NOT an empty JSON object / array / the
// 4-byte literal `null` bytes. The list-row OutputSize, COALESCEd to 0,
// is asserted as a sanity check on the same row.
func TestMCPCallLogStore_GetMCPCallLog_NullOutput(t *testing.T) {
	newMCPPool(t, "brain_mcp_logs_get_nullout", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "nullout-proj", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Seed a row with output = SQL NULL. Using insertCallLog passes nil
		// through the $5::jsonb cast, which pgx encodes as NULL.
		var id uuid.UUID
		err = pool.QueryRow(ctx,
			`INSERT INTO mcp_call_log
			   (project_id, server_id, tool_name, input, output, created_at)
			 VALUES ($1, $2, $3, $4::jsonb, NULL, $5)
			 RETURNING id`,
			proj.ID, "explore", "search_notes", `{}`,
			time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC),
		).Scan(&id)
		if err != nil {
			t.Fatalf("insert NULL-output row: %v", err)
		}

		// Sanity: output is actually SQL NULL in the DB.
		var outputIsNull bool
		if err := pool.QueryRow(ctx,
			`SELECT output IS NULL FROM mcp_call_log WHERE id = $1`, id,
		).Scan(&outputIsNull); err != nil {
			t.Fatalf("probe output IS NULL: %v", err)
		}
		if !outputIsNull {
			t.Fatalf("seed: expected output IS NULL, got NOT NULL")
		}

		detail, err := cs.GetMCPCallLog(ctx, id, proj.ID, tenant)
		if err != nil {
			t.Fatalf("GetMCPCallLog: %v", err)
		}
		if detail.Output != nil {
			t.Errorf("Output: got %q (len=%d), want nil json.RawMessage for SQL NULL",
				string(detail.Output), len(detail.Output))
		}
		// COALESCE(octet_length(output::text), 0) -> 0 for NULL.
		if detail.OutputSize != 0 {
			t.Errorf("OutputSize: got %d, want 0 for NULL output", detail.OutputSize)
		}
	})
}

// TestMCPCallLogStore_ListMCPCallLog_PopulatesTenantID pins the
// Phase 3b/McpLog chain D1 contract (sauce-lsly): every entry returned
// by ListMCPCallLog must carry TenantID equal to the input tenantID
// argument, sourced from the existing JOIN on projects.tenant_id (NOT
// from a new column on mcp_call_log — JOIN-based per design memo).
//
// Bird's mcp_logs_controller.rb:39 calls
// `authorize! BrainResource::McpLog.new(... tenant_id: log["tenant_id"])`
// and renders 404 when tenant_id is nil. Without this field on the wire,
// the index page is broken end-to-end. The DB layer is the source of the
// value — GREEN extends the SELECT to project `p.tenant_id` and Scan into
// `e.TenantID`.
func TestMCPCallLogStore_ListMCPCallLog_PopulatesTenantID(t *testing.T) {
	newMCPPool(t, "brain_mcp_logs_list_tenantid", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "tenantid-list-proj", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}
		// Seed 3 rows so we verify EVERY entry carries TenantID — a
		// regression that only stamped the first row would slip past a
		// single-row test.
		base := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
		for i := 0; i < 3; i++ {
			insertCallLog(ctx, t, pool, proj.ID, "explore", "search_notes",
				`{}`, base.Add(time.Duration(i)*time.Second))
		}

		rows, _, err := cs.ListMCPCallLog(ctx, proj.ID, tenant, api.MCPLogListOpts{Limit: 10})
		if err != nil {
			t.Fatalf("List: %v", err)
		}
		if len(rows) != 3 {
			t.Fatalf("List: got %d rows, want 3", len(rows))
		}
		for i, e := range rows {
			if e.TenantID != tenant {
				t.Errorf("rows[%d].TenantID: got %s, want %s", i, e.TenantID, tenant)
			}
		}
	})
}

// TestMCPCallLogStore_GetMCPCallLog_PopulatesTenantID is the detail-row
// counterpart to the list test above. The returned MCPCallLogDetail must
// carry TenantID equal to the input tenantID — embedded via
// MCPCallLogEntry.TenantID (do NOT duplicate the field on Detail; would
// create a Go ambiguous-selector trap).
func TestMCPCallLogStore_GetMCPCallLog_PopulatesTenantID(t *testing.T) {
	newMCPPool(t, "brain_mcp_logs_get_tenantid", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "tenantid-get-proj", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}
		id := insertCallLog(ctx, t, pool, proj.ID, "explore", "search_notes",
			`{"k":"v"}`, time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC))

		detail, err := cs.GetMCPCallLog(ctx, id, proj.ID, tenant)
		if err != nil {
			t.Fatalf("GetMCPCallLog: %v", err)
		}
		if detail.TenantID != tenant {
			t.Errorf("detail.TenantID: got %s, want %s", detail.TenantID, tenant)
		}
	})
}
