package api

// harness_test.go — shared test infrastructure for the MCP handler suites.
//
// buildTestRouter wires the standard middleware stack (RequestID,
// RequestIDHeader, Recoverer, RequireSharedSecret, RequireTenant) and calls
// mount to attach routes inside the auth+tenant group. Every per-family
// harness file calls buildTestRouter with its own secret and mount function.
//
// fakeProjectChecker is shared here because both the mcp-logs and
// mcp-servers harnesses use it for the NoteStore pre-flight.

import (
	"context"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/google/uuid"
)

// buildTestRouter builds a chi router with the standard Brain middleware
// stack and delegates route mounting to the caller. secret is the shared
// secret used by RequireSharedSecret. mount is called inside the
// auth+tenant group.
func buildTestRouter(secret string, mount func(chi.Router)) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(RequestIDHeader)
	r.Use(middleware.Recoverer)

	r.Get("/healthz", Healthz)

	r.Group(func(r chi.Router) {
		r.Use(RequireSharedSecret(secret))
		r.Use(RequireTenant)
		mount(r)
	})

	return r
}

// fakeProjectChecker is a NoteStore stand-in for the listMCPLogs and
// listMCPServers pre-flights. It embeds noopNoteStore (which satisfies
// every other NoteStore method, returning errors) and overrides
// ProjectExistsForTenant with a programmable result and call recorder.
type fakeProjectChecker struct {
	noopNoteStore

	// Programmable behaviour. existsByKey is the per-(tenant,project)
	// truth table; existsErr forces an error on every lookup, taking
	// precedence over existsByKey.
	existsByKey map[string]bool
	existsErr   error

	// Observed call args. Each call appends one entry; tests assert on
	// arity (e.g., must be exactly 1 to prove the pre-flight ran once).
	tenantArgs  []uuid.UUID
	projectArgs []uuid.UUID
}

func newFakeProjectChecker() *fakeProjectChecker {
	return &fakeProjectChecker{existsByKey: map[string]bool{}}
}

func projCheckerKey(tenantID, projectID uuid.UUID) string {
	return tenantID.String() + "|" + projectID.String()
}

// markExists records (tenantID, projectID) as a known pair. The next
// ProjectExistsForTenant call for that pair will return (true, nil).
func (f *fakeProjectChecker) markExists(tenantID, projectID uuid.UUID) {
	f.existsByKey[projCheckerKey(tenantID, projectID)] = true
}

func (f *fakeProjectChecker) ProjectExistsForTenant(_ context.Context, tenantID, projectID uuid.UUID) (bool, error) {
	f.tenantArgs = append(f.tenantArgs, tenantID)
	f.projectArgs = append(f.projectArgs, projectID)
	if f.existsErr != nil {
		return false, f.existsErr
	}
	return f.existsByKey[projCheckerKey(tenantID, projectID)], nil
}

// Compile-time assertion: the checker must remain a NoteStore.
var _ NoteStore = (*fakeProjectChecker)(nil)
