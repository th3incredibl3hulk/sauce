package api

// mcp_servers_test.go — handler tests for:
//   GET   /v1/projects/{pid}/mcp-servers
//   PATCH /v1/projects/{pid}/mcp-servers/{server_id}

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
)

// ============================================================
// GET /v1/projects/{pid}/mcp-servers
// ============================================================

// TestListMCPServers_G1_SynthesisedDefaults verifies that the endpoint returns
// both servers with defaults (active:false, description:null) when no rows
// exist in mcp_servers for the project.
func TestListMCPServers_G1_SynthesisedDefaults(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("G1: want 200, got %d", resp.StatusCode)
	}

	var body struct {
		Servers []MCPServerEntry `json:"servers"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("G1: decode body: %v", err)
	}
	if len(body.Servers) != 2 {
		t.Fatalf("G1: want 2 servers, got %d", len(body.Servers))
	}
	for _, s := range body.Servers {
		if s.Active {
			t.Errorf("G1: server %q: want active=false (synthesised default), got true", s.ServerID)
		}
		if s.Description != nil {
			t.Errorf("G1: server %q: want description=null (synthesised default), got %v", s.ServerID, *s.Description)
		}
		if s.UpdatedAt != nil {
			t.Errorf("G1: server %q: want updated_at=null (synthesised default, no DB row), got %v", s.ServerID, *s.UpdatedAt)
		}
	}
}

// TestListMCPServers_G2_RealData verifies that real rows are reflected when
// mcp_servers rows exist (one active, one with a description).
func TestListMCPServers_G2_RealData(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	desc := "explore config"
	store.seedRow(mcpServerRow{
		ServerID:    MCPServerIDExplore,
		ProjectID:   pid,
		Active:      true,
		Description: &desc,
		UpdatedAt:   time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
	})
	store.seedRow(mcpServerRow{
		ServerID:  MCPServerIDAdmin,
		ProjectID: pid,
		Active:    false,
		UpdatedAt: time.Date(2026, 2, 1, 0, 0, 0, 0, time.UTC),
	})

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("G2: want 200, got %d", resp.StatusCode)
	}
	var body struct {
		Servers []MCPServerEntry `json:"servers"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("G2: decode body: %v", err)
	}
	if len(body.Servers) != 2 {
		t.Fatalf("G2: want 2 servers, got %d", len(body.Servers))
	}

	explore := body.Servers[0]
	if explore.ServerID != MCPServerIDExplore {
		t.Errorf("G2: servers[0].server_id: want %q, got %q", MCPServerIDExplore, explore.ServerID)
	}
	if !explore.Active {
		t.Errorf("G2: explore active: want true, got false")
	}
	if explore.Description == nil || *explore.Description != desc {
		t.Errorf("G2: explore description: want %q, got %v", desc, explore.Description)
	}

	admin := body.Servers[1]
	if admin.ServerID != MCPServerIDAdmin {
		t.Errorf("G2: servers[1].server_id: want %q, got %q", MCPServerIDAdmin, admin.ServerID)
	}
}

// TestListMCPServers_G3_StableOrder verifies that "explore" is always first
// and "admin" is always second regardless of insertion order.
func TestListMCPServers_G3_StableOrder(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	// Insert admin first to test ordering.
	store.seedRow(mcpServerRow{
		ServerID:  MCPServerIDAdmin,
		ProjectID: pid,
		Active:    true,
		UpdatedAt: time.Now(),
	})
	store.seedRow(mcpServerRow{
		ServerID:  MCPServerIDExplore,
		ProjectID: pid,
		Active:    false,
		UpdatedAt: time.Now(),
	})

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("G3: want 200, got %d", resp.StatusCode)
	}
	var body struct {
		Servers []MCPServerEntry `json:"servers"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("G3: decode body: %v", err)
	}
	if len(body.Servers) != 2 {
		t.Fatalf("G3: want 2 servers, got %d", len(body.Servers))
	}
	if body.Servers[0].ServerID != MCPServerIDExplore {
		t.Errorf("G3: order: want servers[0]=explore, got %q", body.Servers[0].ServerID)
	}
	if body.Servers[1].ServerID != MCPServerIDAdmin {
		t.Errorf("G3: order: want servers[1]=admin, got %q", body.Servers[1].ServerID)
	}
}

// TestListMCPServers_G4_ProjectNotInTenant verifies that 404 with a JSON
// error body is returned when the project does not belong to the caller's tenant.
func TestListMCPServers_G4_ProjectNotInTenant(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	otherTenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	// Register the project under otherTenant, not the calling tenant.
	notes.markExists(otherTenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, otherTenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant) // tenant does not own pid
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("G4: want 404, got %d", resp.StatusCode)
	}
	// The response must be a JSON error envelope (not chi's default plain-text
	// 404), confirming the handler ran the pre-flight rather than chi routing
	// returning a generic "not found".
	var errBody map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&errBody); err != nil {
		t.Fatalf("G4: want JSON error body, got non-JSON: %v", err)
	}
	if errBody["code"] == "" {
		t.Errorf("G4: want JSON error body with 'code' field, got %v", errBody)
	}
}

// TestListMCPServers_G5_InvalidProjectUUID verifies that 400 is returned for
// a malformed project UUID in the path.
func TestListMCPServers_G5_InvalidProjectUUID(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()

	notes := newFakeProjectChecker()
	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	// Use raw request because doMCPServersGet takes uuid.UUID.
	path := "/v1/projects/not-a-uuid/mcp-servers"
	req, err := http.NewRequest(http.MethodGet, srv.URL+path, nil)
	if err != nil {
		t.Fatalf("G5: new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+mcpServersTestSecret)
	req.Header.Set("X-Finch-Tenant", tenant.String())

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("G5: do request: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("G5: want 400, got %d", resp.StatusCode)
	}
}

// ============================================================
// PATCH /v1/projects/{pid}/mcp-servers/{server_id}
// ============================================================

// TestPatchMCPServer_P1_UpsertActiveTrue verifies that PATCHing active=true on
// a project with no existing row upserts the row and returns active:true.
func TestPatchMCPServer_P1_UpsertActiveTrue(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("P1: want 200, got %d", resp.StatusCode)
	}
	var detail MCPServerDetail
	if err := json.NewDecoder(resp.Body).Decode(&detail); err != nil {
		t.Fatalf("P1: decode body: %v", err)
	}
	if !detail.Active {
		t.Errorf("P1: want active=true, got false")
	}
	if detail.ServerID != MCPServerIDExplore {
		t.Errorf("P1: want server_id=%q, got %q", MCPServerIDExplore, detail.ServerID)
	}
	// Strengthen: description was not set by this patch — it must be null.
	if detail.Description != nil {
		t.Errorf("P1: want description=null (not set by this patch), got %q", *detail.Description)
	}
}

// TestPatchMCPServer_P2_UpdateDescriptionOnly verifies that PATCHing
// description on an existing row updates description but leaves active
// unchanged.
func TestPatchMCPServer_P2_UpdateDescriptionOnly(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	// Seed an existing row with active=true.
	store.seedRow(mcpServerRow{
		ServerID:  MCPServerIDExplore,
		ProjectID: pid,
		Active:    true,
		UpdatedAt: time.Now(),
	})

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"description":"hello"}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("P2: want 200, got %d", resp.StatusCode)
	}
	var detail MCPServerDetail
	if err := json.NewDecoder(resp.Body).Decode(&detail); err != nil {
		t.Fatalf("P2: decode body: %v", err)
	}
	if detail.Description == nil || *detail.Description != "hello" {
		t.Errorf("P2: want description=%q, got %v", "hello", detail.Description)
	}
	if !detail.Active {
		t.Errorf("P2: active should remain true when only description was patched")
	}
}

// TestPatchMCPServer_P3_ClearDescription verifies that PATCHing
// description:null clears the description (stores SQL NULL).
func TestPatchMCPServer_P3_ClearDescription(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	desc := "existing description"
	store.seedRow(mcpServerRow{
		ServerID:    MCPServerIDExplore,
		ProjectID:   pid,
		Active:      false,
		Description: &desc,
		UpdatedAt:   time.Now(),
	})

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"description":null}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("P3: want 200, got %d", resp.StatusCode)
	}
	var detail MCPServerDetail
	if err := json.NewDecoder(resp.Body).Decode(&detail); err != nil {
		t.Fatalf("P3: decode body: %v", err)
	}
	if detail.Description != nil {
		t.Errorf("P3: want description=null after clear, got %q", *detail.Description)
	}
	// Strengthen: active was not set by this patch — it must retain its seeded value (false).
	if detail.Active {
		t.Errorf("P3: want active=false (unchanged by description-only patch), got true")
	}
}

// TestPatchMCPServer_P4_ActiveAndDescription verifies that both active and
// description are updated when both are present in the PATCH body.
func TestPatchMCPServer_P4_ActiveAndDescription(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true,"description":"combined"}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("P4: want 200, got %d", resp.StatusCode)
	}
	var detail MCPServerDetail
	if err := json.NewDecoder(resp.Body).Decode(&detail); err != nil {
		t.Fatalf("P4: decode body: %v", err)
	}
	if !detail.Active {
		t.Errorf("P4: want active=true")
	}
	if detail.Description == nil || *detail.Description != "combined" {
		t.Errorf("P4: want description=%q, got %v", "combined", detail.Description)
	}
}

// TestPatchMCPServer_P5_EmptyBody verifies that an empty JSON object {} with
// no recognised fields returns 400 (empty patch is invalid).
func TestPatchMCPServer_P5_EmptyBody(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("P5: want 400 for empty patch body, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_P6_InvalidServerID verifies that a server_id that is
// neither "explore" nor "admin" returns 400.
func TestPatchMCPServer_P6_InvalidServerID(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, "unknown-server", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("P6: want 400 for invalid server_id, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_P7_ProjectNotInTenant verifies that 404 with a JSON
// error body is returned when the project does not belong to the caller's tenant.
func TestPatchMCPServer_P7_ProjectNotInTenant(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	otherTenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(otherTenant, pid) // belongs to different tenant

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, otherTenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("P7: want 404, got %d", resp.StatusCode)
	}
	// The response must be a JSON error envelope (not chi's default plain-text
	// 404), confirming the handler ran the pre-flight rather than chi routing
	// returning a generic "not found".
	var errBody map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&errBody); err != nil {
		t.Fatalf("P7: want JSON error body, got non-JSON: %v", err)
	}
	if errBody["code"] == "" {
		t.Errorf("P7: want JSON error body with 'code' field, got %v", errBody)
	}
}

// TestPatchMCPServer_P8_DescriptionTooLong verifies that a description
// exceeding maxProjectDescLen (4096 runes) returns 400.
func TestPatchMCPServer_P8_DescriptionTooLong(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	// Build a description that exceeds 4096 runes.
	longDesc := strings.Repeat("x", maxProjectDescLen+1)
	if utf8.RuneCountInString(longDesc) <= maxProjectDescLen {
		t.Fatalf("P8: test setup error: string is not longer than %d runes", maxProjectDescLen)
	}
	body, _ := json.Marshal(map[string]any{"description": longDesc})

	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("P8: want 400 for oversized description, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_P9_UnknownField verifies that an unknown JSON field in
// the PATCH body returns 400 (DisallowUnknownFields).
func TestPatchMCPServer_P9_UnknownField(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true,"unknown_field":"bad"}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("P9: want 400 for unknown JSON field, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_P10_SetActiveFalse verifies that PATCHing active=false on
// an existing active=true row sets active to false.
func TestPatchMCPServer_P10_SetActiveFalse(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	seededDesc := "keep me"
	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	store.seedRow(mcpServerRow{
		ServerID:    MCPServerIDExplore,
		ProjectID:   pid,
		Active:      true,
		Description: &seededDesc,
		UpdatedAt:   time.Now(),
	})

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":false}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("P10: want 200, got %d", resp.StatusCode)
	}
	var detail MCPServerDetail
	if err := json.NewDecoder(resp.Body).Decode(&detail); err != nil {
		t.Fatalf("P10: decode body: %v", err)
	}
	if detail.Active {
		t.Errorf("P10: want active=false after explicit patch, got true")
	}
	// Strengthen: description was not part of this patch — it must be preserved.
	if detail.Description == nil || *detail.Description != seededDesc {
		t.Errorf("P10: want description=%q (unchanged by active-only patch), got %v", seededDesc, detail.Description)
	}
}

// TestPatchMCPServer_ResponseShape_NoProjectID verifies that the PATCH
// response JSON does NOT contain a "project_id" key. The project is already
// known from the URL; including it creates an asymmetric shape vs. the GET
// response (MCPServerEntry) and would confuse Bird clients merging responses.
func TestPatchMCPServer_ResponseShape_NoProjectID(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("ResponseShape_NoProjectID: want 200, got %d", resp.StatusCode)
	}

	var raw map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("ResponseShape_NoProjectID: decode body: %v", err)
	}
	if _, present := raw["project_id"]; present {
		t.Errorf("ResponseShape_NoProjectID: response contains unexpected \"project_id\" key; it should be absent from the PATCH response")
	}
}

// TestPatchMCPServer_ResponseShape_UpdatedAtNullable verifies that when
// MCPServerDetail.UpdatedAt is a zero value, the response JSON serialises it
// as null rather than the zero-time string "0001-01-01T00:00:00Z".
// This requires MCPServerDetail.UpdatedAt to be *time.Time (nullable pointer);
// with a plain time.Time the zero value always marshals to the zero-time string.
func TestPatchMCPServer_ResponseShape_UpdatedAtNullable(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	// Inject an override that returns a detail with a zero UpdatedAt, simulating
	// a store that did not set the timestamp (or a synthesised default row).
	store.overrideUpdateResult = &MCPServerDetail{
		ServerID: MCPServerIDExplore,
		Active:   true,
		// UpdatedAt intentionally left nil — simulates a synthesised default row.
	}

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("ResponseShape_UpdatedAtNullable: want 200, got %d", resp.StatusCode)
	}

	var raw map[string]json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("ResponseShape_UpdatedAtNullable: decode body: %v", err)
	}
	rawUpdatedAt, present := raw["updated_at"]
	if !present {
		t.Fatal("ResponseShape_UpdatedAtNullable: \"updated_at\" key missing from response")
	}
	// A nil *time.Time marshals to JSON null; a zero time.Time marshals to
	// "0001-01-01T00:00:00Z". Only the former is acceptable.
	if string(rawUpdatedAt) != "null" {
		t.Errorf("ResponseShape_UpdatedAtNullable: want updated_at=null for zero time, got %s", rawUpdatedAt)
	}
}

// TestPatchMCPServer_ReturningSanityCheck_500 verifies that the handler
// returns 500 when the store's RETURNING clause gives back a MCPServerDetail
// whose ServerID does not match the server_id in the URL. This guards against
// a future query bug silently echoing the wrong row to the client.
func TestPatchMCPServer_ReturningSanityCheck_500(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	// URL targets "explore" but the store (simulating a buggy RETURNING clause)
	// returns a detail for "admin".
	store.overrideUpdateResult = &MCPServerDetail{
		ServerID: MCPServerIDAdmin, // wrong: URL will say "explore"
		Active:   true,
	}

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Errorf("ReturningSanityCheck_500: want 500 when RETURNING row server_id mismatches URL, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_EmptyStringDescription_Returns400 verifies that sending
// {"description":""} is rejected with 400. An empty string is not a valid
// description: it creates an ambiguous tri-state (null vs. "" vs. non-empty)
// that breaks DB queries using WHERE description IS NULL. Callers that want
// to clear the description must send {"description":null}.
func TestPatchMCPServer_EmptyStringDescription_Returns400(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"description":""}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("EmptyStringDescription: want 400 for description=\"\", got %d", resp.StatusCode)
	}
	var errBody map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&errBody); err != nil {
		t.Fatalf("EmptyStringDescription: want JSON error body, got non-JSON: %v", err)
	}
	if errBody["code"] != "invalid_request" {
		t.Errorf("EmptyStringDescription: want code=%q, got %q", "invalid_request", errBody["code"])
	}
	if errBody["error"] != "description must not be empty string" {
		t.Errorf("EmptyStringDescription: want error=%q, got %q", "description must not be empty string", errBody["error"])
	}
}

// TestPatchMCPServer_P11_UpdatedAtSet verifies that the updated_at field in
// the PATCH response is set to approximately now (within 5 seconds).
func TestPatchMCPServer_P11_UpdatedAtSet(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	before := time.Now()
	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()
	after := time.Now()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("P11: want 200, got %d", resp.StatusCode)
	}
	var detail MCPServerDetail
	if err := json.NewDecoder(resp.Body).Decode(&detail); err != nil {
		t.Fatalf("P11: decode body: %v", err)
	}
	if detail.UpdatedAt == nil {
		t.Fatal("P11: updated_at is null, want approximately now")
	}
	if detail.UpdatedAt.Before(before.Add(-time.Second)) || detail.UpdatedAt.After(after.Add(time.Second)) {
		t.Errorf("P11: updated_at %v is not approximately now (before=%v, after=%v)", detail.UpdatedAt, before, after)
	}
}

// ============================================================
// Error path coverage
// ============================================================

// TestListMCPServers_StoreInternalError verifies that a non-404 store error
// on ListMCPServers propagates as 500.
func TestListMCPServers_StoreInternalError(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	store.listErr = errors.New("db connection reset")

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("StoreInternalError: want 500, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_DescOnlyOnUnconfigured_Returns422 verifies that when the
// store reports ErrServerNotConfigured (a description-only PATCH against a row
// that has never been configured / activated), the handler returns 422 with
// the "not_configured" error code envelope and a message guiding the caller
// to include `active` to configure the server.
func TestPatchMCPServer_DescOnlyOnUnconfigured_Returns422(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	// Inject ErrServerNotConfigured: simulates a description-only PATCH
	// against an unconfigured row that the store rejects.
	store.updateErr = ErrServerNotConfigured

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"description":"hello"}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusUnprocessableEntity {
		t.Fatalf("DescOnlyOnUnconfigured: want 422, got %d", resp.StatusCode)
	}

	var errBody map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&errBody); err != nil {
		t.Fatalf("DescOnlyOnUnconfigured: want JSON error body, got non-JSON: %v", err)
	}
	if code, _ := errBody["code"].(string); code != "not_configured" {
		t.Errorf("DescOnlyOnUnconfigured: want code=%q, got %v", "not_configured", errBody["code"])
	}
	msg, _ := errBody["error"].(string)
	if !strings.Contains(msg, "not been configured") {
		t.Errorf("DescOnlyOnUnconfigured: want error message containing %q, got %q", "not been configured", msg)
	}
}

// TestPatchMCPServer_StoreUpdateError verifies that a non-404 store error on
// UpdateMCPServer propagates as 500.
func TestPatchMCPServer_StoreUpdateError(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	store.updateErr = errors.New("db connection reset")

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("StoreUpdateError: want 500, got %d", resp.StatusCode)
	}
}

// TestListMCPServers_NoteStoreError verifies that an error from
// NoteStore.ProjectExistsForTenant during the GET pre-flight returns 500.
func TestListMCPServers_NoteStoreError(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.existsErr = errors.New("db boom")

	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("NoteStoreError GET: want 500, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_NoteStoreError verifies that an error from
// NoteStore.ProjectExistsForTenant during the PATCH pre-flight returns 500.
func TestPatchMCPServer_NoteStoreError(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.existsErr = errors.New("db boom")

	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("NoteStoreError PATCH: want 500, got %d", resp.StatusCode)
	}
}

// ============================================================
// Auth / tenant middleware coverage
// ============================================================

// TestListMCPServers_NoAuth verifies that GET without a valid Authorization
// header is rejected with 401 by RequireSharedSecret.
func TestListMCPServers_NoAuth(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	path := "/v1/projects/" + pid.String() + "/mcp-servers"
	req, err := http.NewRequest(http.MethodGet, srv.URL+path, nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer wrong-secret")
	req.Header.Set("X-Finch-Tenant", tenant.String())

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("NoAuth GET: want 401, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_NoAuth verifies that PATCH without a valid Authorization
// header is rejected with 401 by RequireSharedSecret.
func TestPatchMCPServer_NoAuth(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	path := "/v1/projects/" + pid.String() + "/mcp-servers/" + MCPServerIDExplore
	req, err := http.NewRequest(http.MethodPatch, srv.URL+path, strings.NewReader(`{"active":true}`))
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer wrong-secret")
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Finch-Tenant", tenant.String())

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("NoAuth PATCH: want 401, got %d", resp.StatusCode)
	}
}

// TestListMCPServers_NoTenant verifies that GET without the X-Finch-Tenant
// header is rejected with 400 by RequireTenant. doMCPServersGet omits the
// header when tenant == uuid.Nil.
func TestListMCPServers_NoTenant(t *testing.T) {
	t.Parallel()

	pid := uuid.New()

	notes := newFakeProjectChecker()
	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, uuid.Nil)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("NoTenant GET: want 400, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_NoTenant verifies that PATCH without the X-Finch-Tenant
// header is rejected with 400 by RequireTenant. doMCPServersPatch omits the
// header when tenant == uuid.Nil.
func TestPatchMCPServer_NoTenant(t *testing.T) {
	t.Parallel()

	pid := uuid.New()

	notes := newFakeProjectChecker()
	store := newFakeMCPServerConfigStore()

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, uuid.Nil, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("NoTenant PATCH: want 400, got %d", resp.StatusCode)
	}
}

// ============================================================
// Body validation coverage
// ============================================================

// TestPatchMCPServer_InvalidJSONBody verifies that a non-JSON body returns 400.
func TestPatchMCPServer_InvalidJSONBody(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`not-json`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("InvalidJSONBody: want 400, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_NullJSONBody verifies that a body of `null` returns 400
// ("at least one field must be provided" path — null decodes as an empty map).
func TestPatchMCPServer_NullJSONBody(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`null`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("NullJSONBody: want 400, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_OversizedBody verifies that a body exceeding
// mcpServerPatchMaxBodyBytes (64 KiB) is rejected with 400.
// The body is crafted so it exceeds the byte limit before it is valid JSON,
// triggering MaxBytesReader which causes json.NewDecoder to fail with a read
// error that is decoded as 400 (bad request) by the handler.
func TestPatchMCPServer_OversizedBody(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	// Exceed mcpServerPatchMaxBodyBytes (64 KiB) before the JSON is complete.
	oversized := `{"description":"` + strings.Repeat("x", 64*1024+1) + `"}`
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, []byte(oversized))
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("OversizedBody: want 400, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_NULByteInDescription verifies that a description
// containing a NUL byte (\x00) is rejected with 400 by validateText.
func TestPatchMCPServer_NULByteInDescription(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte("{\"description\":\"hello\x00world\"}")
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("NULByteInDescription: want 400, got %d", resp.StatusCode)
	}
}

// TestPatchMCPServer_WhitespaceOnlyDescription_Returns400 verifies that sending
// {"description":"   "} (spaces only) is rejected with 400. Whitespace-only
// strings are semantically empty: after trimming they collapse to "", which
// creates the same ambiguous tri-state as a literal empty string. Callers that
// want to clear a description must send {"description":null}.
func TestPatchMCPServer_WhitespaceOnlyDescription_Returns400(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"description":"   "}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("WhitespaceOnlyDescription: want 400 for description=\"   \", got %d", resp.StatusCode)
	}
	var errBody map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&errBody); err != nil {
		t.Fatalf("WhitespaceOnlyDescription: want JSON error body, got non-JSON: %v", err)
	}
	if errBody["code"] != "invalid_request" {
		t.Errorf("WhitespaceOnlyDescription: want code=%q, got %q", "invalid_request", errBody["code"])
	}
	if errBody["error"] != "description must not be empty string" {
		t.Errorf("WhitespaceOnlyDescription: want error=%q, got %q", "description must not be empty string", errBody["error"])
	}
}

// TestPatchMCPServer_EmptyObjectBody verifies that PATCH with body `{}` (a
// valid JSON empty object, distinct from `null`) returns 400 with the
// invalid_request error code and the "at least one field must be provided"
// error message. P5 covers the status code; this test adds a stronger
// assertion on the JSON error envelope so a regression that relaxes the
// "empty patch" guard would surface here.
func TestPatchMCPServer_EmptyObjectBody(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("EmptyObjectBody: want 400 for empty patch body, got %d", resp.StatusCode)
	}
	var errBody map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&errBody); err != nil {
		t.Fatalf("EmptyObjectBody: want JSON error body, got non-JSON: %v", err)
	}
	if errBody["code"] != "invalid_request" {
		t.Errorf("EmptyObjectBody: want code=%q, got %q", "invalid_request", errBody["code"])
	}
	if errBody["error"] != "at least one field must be provided" {
		t.Errorf("EmptyObjectBody: want error=%q, got %q", "at least one field must be provided", errBody["error"])
	}
}

// TestPatchMCPServer_InvalidServerID confirms that a bogus server_id in the
// URL returns 400. P6 already covers "unknown-server"; this test uses a
// numeric-looking value to confirm the validation is not path-prefix based.
// (If TestPatchMCPServer_P6_InvalidServerID already provides equivalent
// coverage this test adds a second data point without duplicating logic.)
func TestPatchMCPServer_InvalidServerID(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, "bogus", tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("InvalidServerID: want 400 for bogus server_id, got %d", resp.StatusCode)
	}
}

// ============================================================
// sauce-lsly Phase 3b — GET response JSON includes tenant_id on every
// server entry, including synthesised defaults. The Bird control plane
// reads server["tenant_id"] when constructing BrainResource::McpServer
// for authorize!; a missing field reads nil and breaks action_policy scoping.
// ============================================================

func TestListMCPServers_TenantID_InJSONResponse(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)
	// Seed one real row plus leave one as synthesised default to exercise
	// both branches: the response must carry tenant_id on either shape.
	desc := "explore config"
	store.seedRow(mcpServerRow{
		ServerID:    MCPServerIDExplore,
		ProjectID:   pid,
		Active:      true,
		Description: &desc,
		UpdatedAt:   time.Now(),
	})

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	resp := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp.StatusCode)
	}

	// Decode into a raw map so we can prove the wire shape carries the
	// tenant_id key (not just that the Go struct field exists).
	var raw struct {
		Servers []map[string]any `json:"servers"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	if len(raw.Servers) != 2 {
		t.Fatalf("want 2 servers, got %d", len(raw.Servers))
	}
	for _, s := range raw.Servers {
		sid, _ := s["server_id"].(string)
		gotTID, ok := s["tenant_id"]
		if !ok {
			t.Errorf("server %q: response JSON missing tenant_id key (got keys: %v)", sid, mapKeys(s))
			continue
		}
		gotStr, isStr := gotTID.(string)
		if !isStr {
			t.Errorf("server %q: tenant_id is not a string, got %T (%v)", sid, gotTID, gotTID)
			continue
		}
		if gotStr != tenant.String() {
			t.Errorf("server %q: want tenant_id=%s, got %s", sid, tenant, gotStr)
		}
	}

	// Also decode into the typed struct to confirm the Go field exists
	// and is populated (pins the contract for in-process callers).
	var typed struct {
		Servers []MCPServerEntry `json:"servers"`
	}
	resp2 := doMCPServersGet(t, srv.URL, pid, tenant)
	defer resp2.Body.Close()
	if err := json.NewDecoder(resp2.Body).Decode(&typed); err != nil {
		t.Fatalf("decode typed body: %v", err)
	}
	for _, e := range typed.Servers {
		if e.TenantID != tenant {
			t.Errorf("typed: server %q TenantID: want %s, got %s", e.ServerID, tenant, e.TenantID)
		}
	}
}

// ============================================================
// sauce-lsly Phase 3b — PATCH response JSON includes tenant_id matching
// the X-Finch-Tenant header. The handler returns the MCPServerDetail
// from the store; that struct must carry the input tenantID.
// ============================================================

func TestPatchMCPServer_TenantID_InJSONResponse(t *testing.T) {
	t.Parallel()

	tenant := uuid.New()
	pid := uuid.New()

	notes := newFakeProjectChecker()
	notes.markExists(tenant, pid)

	store := newFakeMCPServerConfigStore()
	store.seedProject(pid, tenant)

	srv := httptest.NewServer(mcpServersTestRouter(notes, store))
	defer srv.Close()

	body := []byte(`{"active":true}`)
	resp := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp.StatusCode)
	}

	// Raw-map decode to pin the JSON wire key.
	var raw map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		t.Fatalf("decode body: %v", err)
	}
	gotTID, ok := raw["tenant_id"]
	if !ok {
		t.Fatalf("PATCH response JSON missing tenant_id key (got keys: %v)", mapKeys(raw))
	}
	gotStr, isStr := gotTID.(string)
	if !isStr {
		t.Fatalf("tenant_id is not a string, got %T (%v)", gotTID, gotTID)
	}
	if gotStr != tenant.String() {
		t.Errorf("want tenant_id=%s, got %s", tenant, gotStr)
	}

	// Typed decode to confirm struct field.
	resp2 := doMCPServersPatch(t, srv.URL, pid, MCPServerIDExplore, tenant, body)
	defer resp2.Body.Close()
	var detail MCPServerDetail
	if err := json.NewDecoder(resp2.Body).Decode(&detail); err != nil {
		t.Fatalf("decode typed body: %v", err)
	}
	if detail.TenantID != tenant {
		t.Errorf("typed: TenantID: want %s, got %s", tenant, detail.TenantID)
	}
}

// mapKeys returns the sorted keys of m for stable error messages.
func mapKeys(m map[string]any) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}
