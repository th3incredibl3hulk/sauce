package api

// mcp_servers_harness_test.go — fake store and test harness for the
// GET /v1/projects/{pid}/mcp-servers and
// PATCH /v1/projects/{pid}/mcp-servers/{server_id} handler tests.
//
// Pattern mirrors mcp_logs_harness_test.go: an in-memory MCPServerStore fake
// (rows + tenant ownership), a chi router that mounts MountMCPServers inside
// the auth+tenant middleware group, and doMCPServers{Get,Patch} helpers.

import (
	"bytes"
	"context"
	"net/http"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
)

// -----------------------------------------------------------------------
// MCPServerRow — the in-memory representation of a single mcp_servers row.
// -----------------------------------------------------------------------

// mcpServerRow is the in-memory representation of a single mcp_servers row
// used by fakeMCPServerConfigStore.
type mcpServerRow struct {
	ServerID    string
	ProjectID   uuid.UUID
	Active      bool
	Description *string
	UpdatedAt   time.Time
}

// -----------------------------------------------------------------------
// fakeMCPServerConfigStore
// -----------------------------------------------------------------------

// fakeMCPServerConfigStore is an in-memory MCPServerStore for the
// list/update handler tests. projectTenants maps projectID → owning
// tenantID so the fake can enforce the tenant-scoping contract without a
// real DB; rows are keyed by (projectID, serverID) via rowKey.
type fakeMCPServerConfigStore struct {
	mu             sync.Mutex
	rows           map[string]mcpServerRow // key: projectID.String()+":"+serverID
	projectTenants map[uuid.UUID]uuid.UUID // project → owner tenant

	// Programmable errors.
	listErr   error
	updateErr error

	// overrideUpdateResult, when non-nil, is returned by UpdateMCPServer
	// instead of the normally computed value. Used by tests that need to
	// simulate a mismatch between the URL server_id and the value returned
	// by the RETURNING clause (Issue C / RETURNING sanity check).
	overrideUpdateResult *MCPServerDetail

	// IsMCPServerActive plumbing (reuse existing fake behaviour).
	activeMap map[string]bool
	lookupErr error
}

func newFakeMCPServerConfigStore() *fakeMCPServerConfigStore {
	return &fakeMCPServerConfigStore{
		rows:           map[string]mcpServerRow{},
		projectTenants: map[uuid.UUID]uuid.UUID{},
		activeMap:      map[string]bool{},
	}
}

// seedProject registers projectID as belonging to tenantID.
func (f *fakeMCPServerConfigStore) seedProject(projectID, tenantID uuid.UUID) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.projectTenants[projectID] = tenantID
}

// seedRow inserts a row directly (bypasses UpdateMCPServer).
func (f *fakeMCPServerConfigStore) seedRow(row mcpServerRow) {
	f.mu.Lock()
	defer f.mu.Unlock()
	key := row.ProjectID.String() + ":" + row.ServerID
	f.rows[key] = row
}

// rowKey builds the map key for (projectID, serverID).
func rowKey(projectID uuid.UUID, serverID string) string {
	return projectID.String() + ":" + serverID
}

// IsMCPServerActive satisfies the existing api.MCPServerStore interface.
func (f *fakeMCPServerConfigStore) IsMCPServerActive(_ context.Context, projectID uuid.UUID, serverID string, _ uuid.UUID) (bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.lookupErr != nil {
		return false, f.lookupErr
	}
	return f.activeMap[rowKey(projectID, serverID)], nil
}

// ListMCPServers returns the two server entries for the project, synthesising
// defaults for missing rows. Mirrors db.MCPServerStore.ListMCPServers.
func (f *fakeMCPServerConfigStore) ListMCPServers(_ context.Context, projectID, tenantID uuid.UUID) ([]MCPServerEntry, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.listErr != nil {
		return nil, f.listErr
	}
	// Tenant gate: if project is known but belongs to different tenant → not found.
	owner, known := f.projectTenants[projectID]
	if !known || owner != tenantID {
		return nil, ErrProjectNotFound
	}

	out := make([]MCPServerEntry, 0, len(MCPServerIDs))
	for _, sid := range MCPServerIDs {
		key := rowKey(projectID, sid)
		if row, ok := f.rows[key]; ok {
			out = append(out, MCPServerEntry{
				TenantID:    tenantID,
				ServerID:    row.ServerID,
				Active:      row.Active,
				Description: row.Description,
				UpdatedAt:   &row.UpdatedAt,
			})
		} else {
			out = append(out, MCPServerEntry{ServerID: sid, TenantID: tenantID})
		}
	}
	return out, nil
}

// UpdateMCPServer upserts a single server row. Mirrors
// db.MCPServerStore.UpdateMCPServer.
func (f *fakeMCPServerConfigStore) UpdateMCPServer(_ context.Context, projectID uuid.UUID, serverID string, tenantID uuid.UUID, patch MCPServerPatch) (MCPServerDetail, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.updateErr != nil {
		return MCPServerDetail{}, f.updateErr
	}
	// Tenant gate.
	owner, known := f.projectTenants[projectID]
	if !known || owner != tenantID {
		return MCPServerDetail{}, ErrProjectNotFound
	}
	key := rowKey(projectID, serverID)
	existing, exists := f.rows[key]
	if !exists {
		existing = mcpServerRow{
			ServerID:  serverID,
			ProjectID: projectID,
			Active:    false,
		}
	}
	if patch.ActiveSet {
		existing.Active = patch.Active
	}
	if patch.DescSet {
		existing.Description = patch.Desc
	}
	existing.UpdatedAt = time.Now()
	f.rows[key] = existing
	// If the test has injected a specific override result (e.g. to simulate a
	// mismatched RETURNING row), return it instead of the real computed value.
	if f.overrideUpdateResult != nil {
		return *f.overrideUpdateResult, nil
	}
	return MCPServerDetail{
		TenantID:    tenantID,
		ServerID:    existing.ServerID,
		Active:      existing.Active,
		Description: existing.Description,
		UpdatedAt:   &existing.UpdatedAt,
	}, nil
}

// Compile-time assertion: the fake satisfies MCPServerStore (IsActive +
// list + update).
var _ MCPServerStore = (*fakeMCPServerConfigStore)(nil)

// -----------------------------------------------------------------------
// Test harness router
// -----------------------------------------------------------------------

const mcpServersTestSecret = "mcp-servers-test-secret-with-enough-entropy-dddd"

// newMCPServersTestHarness builds a chi router that mirrors NewRouter wiring
// but mounts MountMCPServers inside the shared-secret + tenant group.
func newMCPServersTestHarness(
	secret string,
	notes NoteStore,
	store MCPServerStore,
) http.Handler {
	return buildTestRouter(secret, func(r chi.Router) {
		MountMCPServers(r, store, notes)
	})
}

// mcpServersTestRouter builds a test harness with the provided stores.
func mcpServersTestRouter(notes NoteStore, store MCPServerStore) http.Handler {
	return newMCPServersTestHarness(mcpServersTestSecret, notes, store)
}

// -----------------------------------------------------------------------
// HTTP request helpers
// -----------------------------------------------------------------------

// doMCPServersGet sends GET /v1/projects/{pid}/mcp-servers with auth+tenant.
func doMCPServersGet(
	t interface {
		Helper()
		Fatalf(string, ...any)
	},
	baseURL string,
	pid uuid.UUID,
	tenant uuid.UUID,
) *http.Response {
	t.Helper()
	path := "/v1/projects/" + pid.String() + "/mcp-servers"
	req, err := http.NewRequest(http.MethodGet, baseURL+path, nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+mcpServersTestSecret)
	if tenant != uuid.Nil {
		req.Header.Set("X-Finch-Tenant", tenant.String())
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do GET %s: %v", path, err)
	}
	return resp
}

// doMCPServersPatch sends PATCH /v1/projects/{pid}/mcp-servers/{serverID}
// with auth+tenant and a JSON body.
func doMCPServersPatch(
	t interface {
		Helper()
		Fatalf(string, ...any)
	},
	baseURL string,
	pid uuid.UUID,
	serverID string,
	tenant uuid.UUID,
	body []byte,
) *http.Response {
	t.Helper()
	path := "/v1/projects/" + pid.String() + "/mcp-servers/" + serverID
	var br *bytes.Reader
	if len(body) > 0 {
		br = bytes.NewReader(body)
	} else {
		br = bytes.NewReader(nil)
	}
	req, err := http.NewRequest(http.MethodPatch, baseURL+path, br)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+mcpServersTestSecret)
	req.Header.Set("Content-Type", "application/json")
	if tenant != uuid.Nil {
		req.Header.Set("X-Finch-Tenant", tenant.String())
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do PATCH %s: %v", path, err)
	}
	return resp
}
