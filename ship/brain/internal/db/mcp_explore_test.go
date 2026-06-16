package db_test

// mcp_explore_test.go — RED-phase DB-level tests for the MCP Explore
// store layer (sauce-2fm). These require a real Postgres instance.
// GREEN must implement:
//   - db.MCPServerStore  with IsMCPServerActive(ctx, projectID, serverID, tenantID) (bool, error)
//   - db.MCPCallLogStore with WriteMCPCallLog(ctx, api.MCPCallLogRow) error
//   - db.NewMCPServerStore(*pgxpool.Pool) *MCPServerStore
//   - db.NewMCPCallLogStore(*pgxpool.Pool) *MCPCallLogStore

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/finch/internal/api"
	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/testdbsupport"
)

// newMCPPool is the DB test harness for MCP store tests. Mirrors newNotesPool.
func newMCPPool(t *testing.T, prefix string, fn func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, cs *db.MCPCallLogStore)) {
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
		fn(ctx, pool, db.NewProjectStore(pool), db.NewMCPServerStore(pool), db.NewMCPCallLogStore(pool))
	})
}

// ============================================================
// MCPServerStore — active gate queries
// ============================================================

// TestMCPServerStore_IsMCPServerActive_MissingRow returns false (not error)
// when no mcp_servers row exists for the (project_id, server_id) pair.
func TestMCPServerStore_IsMCPServerActive_MissingRow(t *testing.T) {
	newMCPPool(t, "brain_mcp_gate_missing", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "gatetest", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		active, err := ms.IsMCPServerActive(ctx, proj.ID, "explore", tenant)
		if err != nil {
			t.Fatalf("IsMCPServerActive: %v", err)
		}
		if active {
			t.Errorf("missing row: got active=true, want false")
		}
	})
}

// TestMCPServerStore_IsMCPServerActive_ActiveFalse returns false when the row
// exists but active=false.
func TestMCPServerStore_IsMCPServerActive_ActiveFalse(t *testing.T) {
	newMCPPool(t, "brain_mcp_gate_inactive", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "gatetest2", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Insert a row with active=false.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, false)`,
			proj.ID, "explore",
		)
		if err != nil {
			t.Fatalf("insert mcp_servers row: %v", err)
		}

		active, err := ms.IsMCPServerActive(ctx, proj.ID, "explore", tenant)
		if err != nil {
			t.Fatalf("IsMCPServerActive: %v", err)
		}
		if active {
			t.Errorf("active=false row: got active=true, want false")
		}
	})
}

// TestMCPServerStore_IsMCPServerActive_ActiveTrue returns true when the row
// exists and active=true.
func TestMCPServerStore_IsMCPServerActive_ActiveTrue(t *testing.T) {
	newMCPPool(t, "brain_mcp_gate_active", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "gatetest3", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, true)`,
			proj.ID, "explore",
		)
		if err != nil {
			t.Fatalf("insert mcp_servers row: %v", err)
		}

		active, err := ms.IsMCPServerActive(ctx, proj.ID, "explore", tenant)
		if err != nil {
			t.Fatalf("IsMCPServerActive: %v", err)
		}
		if !active {
			t.Errorf("active=true row: got active=false, want true")
		}
	})
}

// TestMCPServerStore_IsMCPServerActive_WrongProjectID returns false when the
// project doesn't exist (no cross-project leakage).
func TestMCPServerStore_IsMCPServerActive_WrongProjectID(t *testing.T) {
	newMCPPool(t, "brain_mcp_gate_wrongpid", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "gatetest4", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}
		// Activate the real project.
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, true)`,
			proj.ID, "explore",
		)
		if err != nil {
			t.Fatalf("insert mcp_servers row: %v", err)
		}

		// Query with a different project UUID (but same tenant — cross-project only).
		other := uuid.New()
		active, err := ms.IsMCPServerActive(ctx, other, "explore", tenant)
		if err != nil {
			t.Fatalf("IsMCPServerActive wrong pid: %v", err)
		}
		if active {
			t.Errorf("wrong project_id: got active=true, want false")
		}
	})
}

// TestMCPServerStore_IsMCPServerActive_WrongTenant returns false when the
// project exists and is active but belongs to a different tenant.
// Validates the defense-in-depth JOIN through projects.
func TestMCPServerStore_IsMCPServerActive_WrongTenant(t *testing.T) {
	newMCPPool(t, "brain_mcp_gate_wrongtenant", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		tenantA := uuid.New()
		tenantB := uuid.New()

		// Create and activate a project for tenantA.
		projA, err := ps.Create(ctx, tenantA, "tenant-a-proj", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, true)`,
			projA.ID, "explore",
		)
		if err != nil {
			t.Fatalf("insert mcp_servers row: %v", err)
		}

		// Query with tenantB — should return false (cross-tenant blocked by JOIN).
		active, err := ms.IsMCPServerActive(ctx, projA.ID, "explore", tenantB)
		if err != nil {
			t.Fatalf("IsMCPServerActive wrong tenant: %v", err)
		}
		if active {
			t.Errorf("wrong tenant: got active=true, want false (tenant JOIN must block cross-tenant access)")
		}
	})
}

// TestMCPServerStore_IsMCPServerActive_WrongServerID returns false when
// querying a different server_id than what's activated.
func TestMCPServerStore_IsMCPServerActive_WrongServerID(t *testing.T) {
	newMCPPool(t, "brain_mcp_gate_wrongsid", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "gatetest5", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}
		_, err = pool.Exec(ctx,
			`INSERT INTO mcp_servers (project_id, server_id, active) VALUES ($1, $2, true)`,
			proj.ID, "admin", // activate "admin", not "explore"
		)
		if err != nil {
			t.Fatalf("insert mcp_servers row: %v", err)
		}

		active, err := ms.IsMCPServerActive(ctx, proj.ID, "explore", tenant)
		if err != nil {
			t.Fatalf("IsMCPServerActive wrong sid: %v", err)
		}
		if active {
			t.Errorf("wrong server_id active: got active=true for explore when only admin is active")
		}
	})
}

// ============================================================
// MCPCallLogStore — write and read back
// ============================================================

// TestMCPCallLogStore_WriteAndReadBack verifies that WriteMCPCallLog persists
// all fields to mcp_call_log and they can be read back from the DB.
func TestMCPCallLogStore_WriteAndReadBack(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_rt", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "calllogtest", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "search_notes",
			Input:      map[string]any{"q": "hello", "limit": 50},
			Output:     map[string]any{"results": []any{}},
			Error:      "",
			Principal:  "user:42",
			DurationMS: 7,
		}

		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		// Read the row back directly from the DB.
		var (
			dbProjectID  uuid.UUID
			dbServerID   string
			dbToolName   string
			dbPrincipal  string
			dbDurationMS int
			dbError      *string
			dbCreatedAt  time.Time
		)
		err = pool.QueryRow(ctx,
			`SELECT project_id, server_id, tool_name, principal, duration_ms, error, created_at
			 FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "search_notes",
		).Scan(&dbProjectID, &dbServerID, &dbToolName, &dbPrincipal, &dbDurationMS, &dbError, &dbCreatedAt)
		if err != nil {
			t.Fatalf("read back: %v", err)
		}

		if dbProjectID != proj.ID {
			t.Errorf("project_id: got %s, want %s", dbProjectID, proj.ID)
		}
		if dbServerID != "explore" {
			t.Errorf("server_id: got %q, want explore", dbServerID)
		}
		if dbToolName != "search_notes" {
			t.Errorf("tool_name: got %q, want search_notes", dbToolName)
		}
		if dbPrincipal != "user:42" {
			t.Errorf("principal: got %q, want user:42", dbPrincipal)
		}
		if dbDurationMS != 7 {
			t.Errorf("duration_ms: got %d, want 7", dbDurationMS)
		}
		if dbError != nil && *dbError != "" {
			t.Errorf("error: got %q, want empty for successful call", *dbError)
		}
		if dbCreatedAt.IsZero() {
			t.Errorf("created_at: zero, want a real timestamp")
		}
	})
}

// TestMCPCallLogStore_WriteError verifies that WriteMCPCallLog persists the
// error column when a tool call fails.
func TestMCPCallLogStore_WriteError(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_err", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "calllogtest2", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "get_note",
			Input:      map[string]any{"note_id": uuid.New().String()},
			Error:      "note not found",
			Principal:  "user:7",
			DurationMS: 3,
		}

		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog error row: %v", err)
		}

		var dbError *string
		err = pool.QueryRow(ctx,
			`SELECT error FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "get_note",
		).Scan(&dbError)
		if err != nil {
			t.Fatalf("read back error: %v", err)
		}
		if dbError == nil || *dbError != "note not found" {
			got := "<nil>"
			if dbError != nil {
				got = *dbError
			}
			t.Errorf("error column: got %q, want %q", got, "note not found")
		}
	})
}

// TestMCPCallLogStore_Compile asserts that *db.MCPCallLogStore satisfies
// api.MCPCallLogStore at compile time. This will fail until GREEN adds the
// type and method.
func TestMCPCallLogStore_Compile(t *testing.T) {
	newMCPPool(t, "brain_mcp_compile", func(_ context.Context, pool *pgxpool.Pool, _ *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		var _ api.MCPCallLogStore = cs
	})
}

// TestMCPServerStore_Compile asserts that *db.MCPServerStore satisfies
// api.MCPServerStore at compile time.
func TestMCPServerStore_Compile(t *testing.T) {
	newMCPPool(t, "brain_mcp_srv_compile", func(_ context.Context, pool *pgxpool.Pool, _ *db.ProjectStore, ms *db.MCPServerStore, _ *db.MCPCallLogStore) {
		var _ api.MCPServerStore = ms
	})
}

// ============================================================
// MCPCallLogStore — byte cap guardrails (Cluster 2)
// ============================================================

// TestMCPCallLogStore_NilOutput_IsNullInDB asserts that a nil Output field in
// MCPCallLogRow is stored as SQL NULL (not '{}' or 'null' JSONB).
func TestMCPCallLogStore_NilOutput_IsNullInDB(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_nilout", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "nilouttest", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "get_note",
			Input:      map[string]any{"note_id": uuid.New().String()},
			Output:     nil, // explicitly nil
			Principal:  "user:1",
			DurationMS: 1,
		}
		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		// output column must be SQL NULL, not '{}' or 'null'.
		var outputIsNull bool
		err = pool.QueryRow(ctx,
			`SELECT output IS NULL FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "get_note",
		).Scan(&outputIsNull)
		if err != nil {
			t.Fatalf("read back output is null: %v", err)
		}
		if !outputIsNull {
			t.Errorf("nil Output: expected SQL NULL in output column, but it is NOT NULL")
		}
	})
}

// TestMCPCallLogStore_ErrorTruncation verifies that an error string longer than
// mcpCallLogMaxErrorBytes (2048) is truncated before the INSERT.
func TestMCPCallLogStore_ErrorTruncation(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_errtrnc", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "errtrnc", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		longErr := strings.Repeat("e", 4096) // > 2048 cap
		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "search_notes",
			Input:      map[string]any{"q": "x"},
			Error:      longErr,
			Principal:  "user:1",
			DurationMS: 1,
		}
		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		var dbErr *string
		err = pool.QueryRow(ctx,
			`SELECT error FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "search_notes",
		).Scan(&dbErr)
		if err != nil {
			t.Fatalf("read back error: %v", err)
		}
		if dbErr == nil {
			t.Fatal("error column: got NULL, want truncated string")
		}
		if len(*dbErr) > 2048 {
			t.Errorf("error column not truncated: length %d > 2048", len(*dbErr))
		}
		if len(*dbErr) != 2048 {
			t.Errorf("error column: got length %d, want 2048", len(*dbErr))
		}
	})
}

// TestMCPCallLogStore_InputTruncation verifies that an input JSONB blob larger
// than mcpCallLogMaxJSONBytes (4096 bytes) is replaced with a sentinel object.
func TestMCPCallLogStore_InputTruncation(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_intrnc", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "intrnc", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Build an input that marshals to >4096 bytes.
		largeInput := map[string]any{"q": strings.Repeat("x", 5000)}
		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "search_notes",
			Input:      largeInput,
			Principal:  "user:1",
			DurationMS: 1,
		}
		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		// Read back the input JSONB as text and confirm it is the sentinel.
		var dbInput string
		err = pool.QueryRow(ctx,
			`SELECT input::text FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "search_notes",
		).Scan(&dbInput)
		if err != nil {
			t.Fatalf("read back input: %v", err)
		}
		if !strings.Contains(dbInput, `"_truncated"`) {
			t.Errorf("input not replaced with sentinel: %s", dbInput)
		}
		if !strings.Contains(dbInput, `"size"`) {
			t.Errorf("input sentinel missing size field: %s", dbInput)
		}
	})
}

// TestMCPCallLogStore_OutputTruncation verifies that an output JSONB blob larger
// than mcpCallLogMaxJSONBytes (4096 bytes) is replaced with a sentinel object.
func TestMCPCallLogStore_OutputTruncation(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_outtrnc", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "outtrnc", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		largeOutput := map[string]any{"body": strings.Repeat("y", 5000)}
		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "get_note",
			Input:      map[string]any{"note_id": uuid.New().String()},
			Output:     largeOutput,
			Principal:  "user:1",
			DurationMS: 2,
		}
		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		var dbOutput string
		err = pool.QueryRow(ctx,
			`SELECT output::text FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "get_note",
		).Scan(&dbOutput)
		if err != nil {
			t.Fatalf("read back output: %v", err)
		}
		if !strings.Contains(dbOutput, `"_truncated"`) {
			t.Errorf("output not replaced with sentinel: %s", dbOutput)
		}
		if !strings.Contains(dbOutput, `"size"`) {
			t.Errorf("output sentinel missing size field: %s", dbOutput)
		}
	})
}

// TestMCPCallLogStore_PrincipalTruncation verifies that a principal value longer
// than mcpCallLogMaxPrincipalBytes (256) is truncated before the INSERT.
// Mirrors the pattern of TestMCPCallLogStore_ErrorTruncation.
func TestMCPCallLogStore_PrincipalTruncation(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_prtrnc", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "prtrnc", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		longPrincipal := strings.Repeat("p", 512) // > 256 cap
		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "search_notes",
			Input:      map[string]any{"q": "x"},
			Principal:  longPrincipal,
			DurationMS: 1,
		}
		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		var dbPrincipal string
		err = pool.QueryRow(ctx,
			`SELECT principal FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "search_notes",
		).Scan(&dbPrincipal)
		if err != nil {
			t.Fatalf("read back principal: %v", err)
		}
		if len(dbPrincipal) > 256 {
			t.Errorf("principal column not truncated: length %d > 256", len(dbPrincipal))
		}
		if len(dbPrincipal) != 256 {
			t.Errorf("principal column: got length %d, want 256", len(dbPrincipal))
		}
	})
}

// TestMCPCallLogStore_ErrorTruncation_UTF8Safe verifies that when an error
// string is truncated at the byte cap, no partial UTF-8 sequences are left,
// producing valid UTF-8 in the DB column.
func TestMCPCallLogStore_ErrorTruncation_UTF8Safe(t *testing.T) {
	newMCPPool(t, "brain_mcp_calllog_utf8err", func(ctx context.Context, pool *pgxpool.Pool, ps *db.ProjectStore, _ *db.MCPServerStore, cs *db.MCPCallLogStore) {
		tenant := uuid.New()
		proj, err := ps.Create(ctx, tenant, "utf8err", "", "")
		if err != nil {
			t.Fatalf("create project: %v", err)
		}

		// Build an error string whose truncation at 2048 bytes would land inside
		// a multi-byte UTF-8 sequence. "日" = 3 bytes (0xE6 0x97 0xA5).
		// 2046 bytes of ASCII + "日" = 2049 bytes total; truncating at 2048
		// cuts the 3-byte sequence at byte 2048 (after the first byte 0xE6).
		// UTF-8-safe truncation must drop the partial rune and store 2046 bytes.
		base := strings.Repeat("x", 2046) + "日" // 2046 + 3 = 2049 bytes
		row := api.MCPCallLogRow{
			ProjectID:  proj.ID,
			ServerID:   "explore",
			ToolName:   "get_note",
			Input:      map[string]any{"note_id": uuid.New().String()},
			Error:      base,
			Principal:  "user:1",
			DurationMS: 1,
		}
		if err := cs.WriteMCPCallLog(ctx, row); err != nil {
			t.Fatalf("WriteMCPCallLog: %v", err)
		}

		var dbErr *string
		err = pool.QueryRow(ctx,
			`SELECT error FROM mcp_call_log WHERE project_id = $1 AND tool_name = $2`,
			proj.ID, "get_note",
		).Scan(&dbErr)
		if err != nil {
			t.Fatalf("read back error: %v", err)
		}
		if dbErr == nil {
			t.Fatal("error column: got NULL, want truncated string")
		}
		if len(*dbErr) > 2048 {
			t.Errorf("error column not truncated: length %d > 2048", len(*dbErr))
		}
		if strings.ToValidUTF8(*dbErr, "?") != *dbErr {
			t.Errorf("error column contains invalid UTF-8 after truncation: %q", *dbErr)
		}
	})
}

// TestMCPCallLogStore_CrossProject_GetNote_InProject verifies that the
// NoteStore.GetInProject method returns ErrNoteNotFound when the note belongs
// to a different project within the same tenant (Cluster 1 DB-level test).
func TestNoteStore_GetInProject_CrossProject_ReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_notes_getinproj", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		projA, err := ps.Create(ctx, tenant, "projA", "", "")
		if err != nil {
			t.Fatalf("create projA: %v", err)
		}
		projB, err := ps.Create(ctx, tenant, "projB", "", "")
		if err != nil {
			t.Fatalf("create projB: %v", err)
		}

		noteInB, err := ns.Create(ctx, tenant, api.NoteInput{ProjectID: projB.ID, Title: "secret", Body: "data"})
		if err != nil {
			t.Fatalf("create note in projB: %v", err)
		}

		// GetInProject scoped to projA should return ErrNoteNotFound for noteInB.
		_, err = ns.GetInProject(ctx, tenant, projA.ID, noteInB.ID)
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("GetInProject cross-project: got %v, want ErrNoteNotFound", err)
		}
	})
}

// TestNoteStore_ListReferencesFromInProject_CrossProject_ReturnsNotFound verifies
// that ListReferencesFromInProject returns ErrNoteNotFound when the note belongs
// to a different project within the same tenant (Cluster 1 DB-level test).
func TestNoteStore_ListReferencesFromInProject_CrossProject_ReturnsNotFound(t *testing.T) {
	newNotesPool(t, "brain_refs_inproj_xp", func(ctx context.Context, _ *pgxpool.Pool, ps *db.ProjectStore, ns *db.NoteStore) {
		tenant := uuid.New()
		projA, err := ps.Create(ctx, tenant, "projA-refs", "", "")
		if err != nil {
			t.Fatalf("create projA: %v", err)
		}
		projB, err := ps.Create(ctx, tenant, "projB-refs", "", "")
		if err != nil {
			t.Fatalf("create projB: %v", err)
		}

		noteInB, err := ns.Create(ctx, tenant, api.NoteInput{ProjectID: projB.ID, Title: "fromB", Body: "x"})
		if err != nil {
			t.Fatalf("create note in projB: %v", err)
		}

		// ListReferencesFromInProject scoped to projA should return ErrNoteNotFound.
		_, err = ns.ListReferencesFromInProject(ctx, tenant, projA.ID, noteInB.ID)
		if !errors.Is(err, api.ErrNoteNotFound) {
			t.Fatalf("ListReferencesFromInProject cross-project: got %v, want ErrNoteNotFound", err)
		}
	})
}
