package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
)

// newTestClient returns an http.Client with keep-alives disabled. Tests that
// run in parallel share http.DefaultTransport; when one test's httptest.Server
// closes it calls CloseIdleConnections on the default transport, which can
// break a concurrent in-flight request from another test. A per-test client
// with DisableKeepAlives avoids that race entirely.
func newTestClient() *http.Client {
	return &http.Client{Transport: &http.Transport{DisableKeepAlives: true}}
}

// newTenantTestHandler wraps a target handler in RequireTenant only. Auth is
// covered separately in auth_test.go; stacking it here would add noise.
func newTenantTestHandler(target http.Handler) http.Handler {
	return RequireTenant(target)
}

func TestRequireTenant_MissingHeader(t *testing.T) {
	t.Parallel()

	handler := newTenantTestHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		t.Fatal("downstream handler must not run when X-Finch-Tenant is missing")
	}))
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/whatever", nil)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("GET: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	var body map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["error"] != "missing tenant" {
		t.Errorf("error: got %q, want %q", body["error"], "missing tenant")
	}
	if body["code"] != "invalid_request" {
		t.Errorf("code: got %q, want %q", body["code"], "invalid_request")
	}
}

func TestRequireTenant_InvalidUUID(t *testing.T) {
	t.Parallel()

	handler := newTenantTestHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		t.Fatal("downstream handler must not run when X-Finch-Tenant is malformed")
	}))
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	cases := []string{
		"not-a-uuid",
		"12345",
		"00000000-0000-0000-0000",                  // truncated
		"zzzzzzzz-zzzz-zzzz-zzzz-zzzzzzzzzzzz",     // wrong charset
		"00000000-0000-0000-0000-000000000000-bad", // trailing junk
	}
	for _, raw := range cases {
		raw := raw
		t.Run(raw, func(t *testing.T) {
			t.Parallel()
			req, _ := http.NewRequest(http.MethodGet, srv.URL+"/x", nil)
			req.Header.Set("X-Finch-Tenant", raw)
			resp, err := newTestClient().Do(req)
			if err != nil {
				t.Fatalf("do: %v", err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("status: got %d, want 400", resp.StatusCode)
			}
			var body map[string]string
			if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
				t.Fatalf("decode: %v", err)
			}
			if body["error"] != "invalid tenant" {
				t.Errorf("error: got %q, want %q", body["error"], "invalid tenant")
			}
			if body["code"] != "invalid_request" {
				t.Errorf("code: got %q, want %q", body["code"], "invalid_request")
			}
		})
	}
}

func TestRequireTenant_NilUUIDRejected(t *testing.T) {
	t.Parallel()

	handler := newTenantTestHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		t.Fatal("downstream handler must not run when X-Finch-Tenant is the all-zeros UUID")
	}))
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/x", nil)
	req.Header.Set("X-Finch-Tenant", uuid.Nil.String()) // "00000000-0000-0000-0000-000000000000"
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("status: got %d, want 400", resp.StatusCode)
	}
	var body map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["error"] != "invalid tenant" {
		t.Errorf("error: got %q, want %q", body["error"], "invalid tenant")
	}
	if body["code"] != "invalid_request" {
		t.Errorf("code: got %q, want %q", body["code"], "invalid_request")
	}
}

func TestRequireTenant_ValidUUIDForwardedOnContext(t *testing.T) {
	t.Parallel()

	want := uuid.MustParse("11111111-2222-3333-4444-555555555555")

	var seen uuid.UUID
	var ok bool
	handler := newTenantTestHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen, ok = TenantFrom(r.Context())
		w.WriteHeader(http.StatusOK)
	}))
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/x", nil)
	req.Header.Set("X-Finch-Tenant", want.String())
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	if !ok {
		t.Fatal("TenantFrom: ok=false on a request with valid X-Finch-Tenant")
	}
	if seen != want {
		t.Fatalf("tenant: got %s, want %s", seen, want)
	}
}

// Mutation note: an implementation that stashed the tenant under a plain
// string key (e.g. "tenant") would let callers spoof via context.WithValue
// using that same string. TenantFrom must use the typed TenantKey only.
func TestTenantFrom_IgnoresUntypedStringKey(t *testing.T) {
	t.Parallel()
	//nolint:staticcheck // intentionally using a string key to verify rejection.
	ctx := context.WithValue(context.Background(), "tenant", uuid.New())
	if _, ok := TenantFrom(ctx); ok {
		t.Fatal("TenantFrom: ok=true for value stored under string key (must use typed TenantKey)")
	}
}

// Mutation note: an implementation that leaked the tenant across requests
// (e.g., a package-level var) would store the first tenant and return it even
// for a request carrying a different valid header. This test verifies that the
// downstream sees the tenant from its own request, not a previous one.
func TestRequireTenant_DoesNotLeakAcrossRequests(t *testing.T) {
	t.Parallel()

	// Channel synchronizes handler-goroutine writes with the test-goroutine
	// reads. A bare shared var here is a race even though Do() blocks until
	// the response is read — there's no happens-before edge between handler
	// exit and the client-side return without explicit synchronization.
	seenCh := make(chan uuid.UUID, 2)
	handler := newTenantTestHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tid, ok := TenantFrom(r.Context())
		if !ok {
			t.Errorf("downstream: TenantFrom returned ok=false")
		}
		seenCh <- tid
		w.WriteHeader(http.StatusOK)
	}))
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	client := newTestClient()
	first := uuid.MustParse("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	req1, _ := http.NewRequest(http.MethodGet, srv.URL+"/x", nil)
	req1.Header.Set("X-Finch-Tenant", first.String())
	r1, err := client.Do(req1)
	if err != nil {
		t.Fatalf("do1: %v", err)
	}
	r1.Body.Close()
	if got := <-seenCh; got != first {
		t.Fatalf("first request: tenant=%s, want %s", got, first)
	}

	// Second request uses a *different* valid tenant. A leaky implementation
	// (e.g., package-level var set from request 1) would return `first` again.
	// A correct implementation returns the tenant from this request's header.
	second := uuid.MustParse("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
	req2, _ := http.NewRequest(http.MethodGet, srv.URL+"/x", nil)
	req2.Header.Set("X-Finch-Tenant", second.String())
	r2, err := client.Do(req2)
	if err != nil {
		t.Fatalf("do2: %v", err)
	}
	r2.Body.Close()
	if r2.StatusCode != http.StatusOK {
		t.Fatalf("second request: got %d, want 200", r2.StatusCode)
	}
	if got := <-seenCh; got != second {
		t.Fatalf("second request: tenant=%s, want %s — possible cross-request tenant leak", got, second)
	}
}

// TenantKey must be a typed (unexported-type) key, not a bare string. We can't
// directly inspect the type, but we CAN assert that storing a value under
// TenantKey round-trips through TenantFrom.
func TestTenantFrom_ReadsTypedKey(t *testing.T) {
	t.Parallel()
	want := uuid.MustParse("99999999-8888-7777-6666-555555555555")
	ctx := context.WithValue(context.Background(), TenantKey, want)
	got, ok := TenantFrom(ctx)
	if !ok {
		t.Fatal("TenantFrom: ok=false after WithValue under TenantKey")
	}
	if got != want {
		t.Fatalf("tenant: got %s, want %s", got, want)
	}
}

// Bare context returns zero + false.
func TestTenantFrom_EmptyContext(t *testing.T) {
	t.Parallel()
	got, ok := TenantFrom(context.Background())
	if ok {
		t.Fatal("TenantFrom on bare context: ok=true, want false")
	}
	if got != (uuid.UUID{}) {
		t.Fatalf("tenant: got %s, want zero uuid", got)
	}
}
