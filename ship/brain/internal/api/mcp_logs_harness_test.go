package api

// mcp_logs_harness_test.go — test harness for the MCP call-log read
// endpoints. Programmable in-memory MCPLogReader + a chi router that
// mounts MountMCPLogs inside the auth + tenant middleware group.

import (
	"context"
	"net/http"
	"sync"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
)

// fakeMCPLogReader is a minimal in-memory MCPLogReader for handler tests.
// It records call args so tests can assert tenant scoping, limit clamping,
// and cursor round-tripping.
type fakeMCPLogReader struct {
	mu sync.Mutex

	// Programmable behaviour (precedence: error > rows).
	listErr error
	getErr  error

	// Stored result envelopes — when non-nil, returned verbatim.
	listRows   []MCPCallLogEntry
	listCursor *uuid.UUID
	detail     MCPCallLogDetail
	detailSet  bool

	// Project/tenant authorisation map. A lookup that does not match
	// returns ErrMCPLogNotFound (mirrors the real store's tenant JOIN).
	authorised map[string]bool // key = projectID.String() + "|" + tenantID.String()

	// Observed call args.
	listProjects []uuid.UUID
	listTenants  []uuid.UUID
	listOpts     []MCPLogListOpts

	getIDs      []uuid.UUID
	getProjects []uuid.UUID
	getTenants  []uuid.UUID
}

func newFakeMCPLogReader() *fakeMCPLogReader {
	return &fakeMCPLogReader{authorised: map[string]bool{}}
}

func mcpLogAuthKey(projectID, tenantID uuid.UUID) string {
	return projectID.String() + "|" + tenantID.String()
}

// authorise marks (projectID, tenantID) as a known pair. Lookups for any
// other pair return ErrMCPLogNotFound, modelling the cross-tenant /
// cross-project gate.
func (f *fakeMCPLogReader) authorise(projectID, tenantID uuid.UUID) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.authorised[mcpLogAuthKey(projectID, tenantID)] = true
}

func (f *fakeMCPLogReader) ListMCPCallLog(_ context.Context, projectID, tenantID uuid.UUID, opts MCPLogListOpts) ([]MCPCallLogEntry, *uuid.UUID, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.listProjects = append(f.listProjects, projectID)
	f.listTenants = append(f.listTenants, tenantID)
	f.listOpts = append(f.listOpts, opts)
	if f.listErr != nil {
		return nil, nil, f.listErr
	}
	if !f.authorised[mcpLogAuthKey(projectID, tenantID)] {
		return nil, nil, ErrMCPLogNotFound
	}
	return f.listRows, f.listCursor, nil
}

func (f *fakeMCPLogReader) GetMCPCallLog(_ context.Context, id, projectID, tenantID uuid.UUID) (MCPCallLogDetail, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.getIDs = append(f.getIDs, id)
	f.getProjects = append(f.getProjects, projectID)
	f.getTenants = append(f.getTenants, tenantID)
	if f.getErr != nil {
		return MCPCallLogDetail{}, f.getErr
	}
	if !f.authorised[mcpLogAuthKey(projectID, tenantID)] {
		return MCPCallLogDetail{}, ErrMCPLogNotFound
	}
	if !f.detailSet {
		return MCPCallLogDetail{}, ErrMCPLogNotFound
	}
	if f.detail.ID != id {
		return MCPCallLogDetail{}, ErrMCPLogNotFound
	}
	// Mirror the real store: a row whose ProjectID does not match the
	// requested projectID is invisible. Without this check the fake would
	// happily return cross-project data, weakening cross-project tests.
	if f.detail.ProjectID != uuid.Nil && f.detail.ProjectID != projectID {
		return MCPCallLogDetail{}, ErrMCPLogNotFound
	}
	return f.detail, nil
}

// Compile-time assertion: the fake must keep satisfying MCPLogReader.
var _ MCPLogReader = (*fakeMCPLogReader)(nil)

const mcpLogsTestSecret = "mcp-logs-test-secret-with-enough-entropy-cccccc"

func newMCPLogsTestHarness(secret string, reader MCPLogReader) http.Handler {
	return buildTestRouter(secret, func(r chi.Router) {
		MountMCPLogs(r, reader, alwaysExistsProjectChecker{})
	})
}

func mcpLogsTestRouter(reader MCPLogReader) http.Handler {
	return newMCPLogsTestHarness(mcpLogsTestSecret, reader)
}

// alwaysExistsProjectChecker is a NoteStore stub for the legacy
// mcpLogsTestRouter harness whose tests pre-date the project-exists
// pre-flight. It embeds noopNoteStore (errors on every other method) and
// reports every (tenant, project) pair as existing so the pre-flight is
// effectively a no-op for tests that focus on limit/cursor/store behaviour.
//
// noopNoteStore.ProjectExistsForTenant returns (false, nil); using it
// directly here would short-circuit every legacy test to 404 before the
// limit/cursor/store branches could even run. Tests that exercise the
// pre-flight itself use mcpLogsTestRouterWithNotes with fakeProjectChecker
// instead.
type alwaysExistsProjectChecker struct {
	noopNoteStore
}

func (alwaysExistsProjectChecker) ProjectExistsForTenant(_ context.Context, _, _ uuid.UUID) (bool, error) {
	return true, nil
}

var _ NoteStore = alwaysExistsProjectChecker{}

// newMCPLogsTestHarnessWithNotes wires the auth + tenant middleware group
// and mounts MountMCPLogs with the 3-arg signature
// (router, MCPLogReader, NoteStore). Used by tests that need to exercise
// the project-exists pre-flight directly.
func newMCPLogsTestHarnessWithNotes(secret string, reader MCPLogReader, notes NoteStore) http.Handler {
	return buildTestRouter(secret, func(r chi.Router) {
		MountMCPLogs(r, reader, notes)
	})
}

func mcpLogsTestRouterWithNotes(reader MCPLogReader, notes NoteStore) http.Handler {
	return newMCPLogsTestHarnessWithNotes(mcpLogsTestSecret, reader, notes)
}
