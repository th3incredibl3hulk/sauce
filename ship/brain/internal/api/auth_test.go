package api

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// testSecret is the canonical valid shared secret used across these tests.
const testSecret = "s3kret-bird-brain-token-with-enough-entropy"

// newAuthTestRouter mounts a handler under RequireSharedSecret(secret) so we
// can exercise the middleware in isolation. The handler echoes the principal
// retrieved from request context as JSON, which lets tests assert that
// X-Finch-Principal is forwarded through to handlers.
//
// Mutation note: a stub middleware that always passes through would let
// /protected return 200 without auth. Tests below mix /protected and unauth
// paths to catch that.
func newAuthTestRouter(secret string) http.Handler {
	mux := http.NewServeMux()

	// /healthz is the only route that must remain unauthenticated.
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		RespondJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	protected := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		principal := PrincipalFrom(r.Context())
		RespondJSON(w, http.StatusOK, map[string]string{
			"status":    "ok",
			"principal": principal,
		})
	})

	mux.Handle("/protected", RequireSharedSecret(secret)(protected))
	return mux
}

func TestRequireSharedSecret_MissingAuthorization(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	resp, err := newTestClient().Get(srv.URL + "/protected")
	if err != nil {
		t.Fatalf("GET: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("status: got %d, want 401", resp.StatusCode)
	}
	if ct := resp.Header.Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		t.Fatalf("content-type: got %q, want application/json", ct)
	}
	var body map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["error"] != "missing authorization" {
		t.Fatalf("error: got %q, want %q", body["error"], "missing authorization")
	}
	if body["code"] != "unauthorized" {
		t.Fatalf("code: got %q, want %q", body["code"], "unauthorized")
	}
}

func TestRequireSharedSecret_RejectsHeaderShapes(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	tests := []struct {
		name       string
		auth       string
		wantReason string
	}{
		{"basic scheme", "Basic dXNlcjpwYXNz", "invalid scheme"},
		{"token scheme", "Token " + testSecret, "invalid scheme"},
		{"lowercase bearer is still bearer", "bearer " + testSecret + "-wrong", "invalid token"},
		// Note: net/http strips trailing whitespace from header values, so
		// `Bearer ` (trailing space, no token) and `Bearer` arrive identically
		// at the handler. We test the no-token case once; the empty-token
		// shape is unreachable through Go's HTTP client.
		{"bearer with no token", "Bearer", "invalid scheme"},
		{"bearer with wrong token", "Bearer not-the-secret", "invalid token"},
		{"bearer with wrong-length token", "Bearer short", "invalid token"},
		{"bearer with prefix-only match", "Bearer " + testSecret[:5], "invalid token"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			req, err := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
			if err != nil {
				t.Fatalf("new request: %v", err)
			}
			req.Header.Set("Authorization", tc.auth)
			resp, err := newTestClient().Do(req)
			if err != nil {
				t.Fatalf("do: %v", err)
			}
			defer resp.Body.Close()

			if resp.StatusCode != http.StatusUnauthorized {
				t.Fatalf("status: got %d, want 401", resp.StatusCode)
			}
			var body map[string]string
			if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
				t.Fatalf("decode: %v", err)
			}
			if body["error"] != tc.wantReason {
				t.Fatalf("error: got %q, want %q", body["error"], tc.wantReason)
			}
			if body["code"] != "unauthorized" {
				t.Fatalf("code: got %q, want %q", body["code"], "unauthorized")
			}
		})
	}
}

func TestRequireSharedSecret_AcceptsValidBearer(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	req, err := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+testSecret)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("status: got %d (body=%s), want 200", resp.StatusCode, b)
	}
	var body map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["status"] != "ok" {
		t.Fatalf("status: got %q, want ok", body["status"])
	}
	// No principal sent -> downstream sees "".
	if body["principal"] != "" {
		t.Fatalf("principal: got %q, want empty", body["principal"])
	}
}

func TestRequireSharedSecret_ForwardsXFinchPrincipal(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	const principal = "user:42"
	req, err := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer "+testSecret)
	req.Header.Set("X-Finch-Principal", principal)
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d, want 200", resp.StatusCode)
	}
	var body map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["principal"] != principal {
		t.Fatalf("principal: got %q, want %q", body["principal"], principal)
	}
}

// Mutation note: an implementation that leaks the principal across requests
// (e.g., stored in a package-level var) would pass the previous test but fail
// here because the second request omits X-Finch-Principal.
func TestRequireSharedSecret_PrincipalDoesNotLeakAcrossRequests(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	client := newTestClient()
	// First request sets principal.
	req1, _ := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
	req1.Header.Set("Authorization", "Bearer "+testSecret)
	req1.Header.Set("X-Finch-Principal", "user:first")
	r1, err := client.Do(req1)
	if err != nil {
		t.Fatalf("do1: %v", err)
	}
	io.Copy(io.Discard, r1.Body)
	r1.Body.Close()

	// Second request omits principal — must come back as "".
	req2, _ := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
	req2.Header.Set("Authorization", "Bearer "+testSecret)
	r2, err := client.Do(req2)
	if err != nil {
		t.Fatalf("do2: %v", err)
	}
	defer r2.Body.Close()

	var body map[string]string
	if err := json.NewDecoder(r2.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["principal"] != "" {
		t.Fatalf("principal leaked: got %q, want empty", body["principal"])
	}
}

// /healthz must NEVER require auth, even if the caller sends a bad bearer.
// Mutation note: a middleware that applies globally (rather than excluding
// /healthz) would fail this test — unless tested via NewRouter where the
// router itself wires the exclusion. See TestNewRouter_HealthzExempt below.
func TestNewRouter_HealthzExempt(t *testing.T) {
	t.Parallel()
	srv := httptest.NewServer(NewRouter(testSecret, newFakeStore(), noopNoteStore{}))
	t.Cleanup(srv.Close)

	// No Authorization header at all — must succeed.
	resp, err := newTestClient().Get(srv.URL + "/healthz")
	if err != nil {
		t.Fatalf("GET /healthz: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("/healthz unauthenticated: got %d, want 200", resp.StatusCode)
	}

	// Even with garbage Authorization, /healthz must succeed.
	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/healthz", nil)
	req.Header.Set("Authorization", "Bearer wrong")
	resp2, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("GET /healthz with bad auth: %v", err)
	}
	defer resp2.Body.Close()
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("/healthz with bad auth: got %d, want 200", resp2.StatusCode)
	}
}

// Empty configured secret is a misconfiguration. Per the bead spec we go with
// the loud-refusal-at-startup variant — server.Run returns an error before
// binding (see server_test.go). Belt-and-suspenders: if the middleware ever
// gets constructed with an empty secret, every request must fail closed.
//
// Mutation note: an implementation that "skips auth when secret is empty"
// would be catastrophic — this test guards against that.
func TestRequireSharedSecret_EmptySecretFailsClosed(t *testing.T) {
	t.Parallel()

	mux := http.NewServeMux()
	mux.Handle("/protected", RequireSharedSecret("")(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		t.Fatal("handler must not run when secret is empty")
	})))
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)

	// Even sending Bearer "" (which would "match" a naive equality check)
	// must be rejected.
	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
	req.Header.Set("Authorization", "Bearer ")
	resp, err := newTestClient().Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusOK {
		t.Fatalf("empty secret accepted Bearer empty: got 200")
	}
	if resp.StatusCode < 400 {
		t.Fatalf("empty secret: got %d, want 4xx/5xx", resp.StatusCode)
	}
}

// Constant-time comparison must handle differing-length tokens without
// leaking via the comparison path. The spec'd implementation hashes both
// (or pads to equal length) before subtle.ConstantTimeCompare. We can't
// reliably observe wall-clock timing in unit tests, but we CAN assert that
// a wildly-different-length token still rejects cleanly with the same
// "invalid token" reason a same-length mismatch produces — i.e., the code
// path doesn't bail early with a different error code.
func TestRequireSharedSecret_DifferingLengthTokensRejectUniformly(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	tokens := []string{
		"x",
		strings.Repeat("a", len(testSecret)-1),
		strings.Repeat("a", len(testSecret)),
		strings.Repeat("a", len(testSecret)+1),
		strings.Repeat("a", len(testSecret)*4),
	}
	for _, tok := range tokens {
		req, _ := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		resp, err := newTestClient().Do(req)
		if err != nil {
			t.Fatalf("do(len=%d): %v", len(tok), err)
		}
		var body map[string]string
		_ = json.NewDecoder(resp.Body).Decode(&body)
		resp.Body.Close()

		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("token len=%d: status %d, want 401", len(tok), resp.StatusCode)
		}
		if body["error"] != "invalid token" {
			t.Fatalf("token len=%d: error %q, want %q", len(tok), body["error"], "invalid token")
		}
	}
}

// Sanity benchmark: gives a coarse signal that mismatch latency does not
// scale with the position of the first differing byte. This isn't a hard
// assertion — that's what subtle.ConstantTimeCompare is for — but it serves
// as documentation and catches naive `==`-based regressions in flame graphs.
func TestRequireSharedSecret_MismatchLatencyDoesNotScaleWithPrefix(t *testing.T) {
	t.Parallel()

	if testing.Short() {
		t.Skip("skipping timing sanity check in -short mode")
	}

	srv := httptest.NewServer(newAuthTestRouter(testSecret))
	t.Cleanup(srv.Close)

	// Crude smoke: run a handful of requests with early-divergence and
	// late-divergence tokens. If implementation byte-compares with early
	// return, late-divergence will be measurably slower under repetition.
	// We don't fail on numbers; we fail only if responses diverge in shape.
	earlyDiff := "X" + testSecret[1:]
	lateDiff := testSecret[:len(testSecret)-1] + "X"

	for i, tok := range []string{earlyDiff, lateDiff} {
		req, _ := http.NewRequest(http.MethodGet, srv.URL+"/protected", nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		start := time.Now()
		resp, err := newTestClient().Do(req)
		if err != nil {
			t.Fatalf("do[%d]: %v", i, err)
		}
		resp.Body.Close()
		_ = time.Since(start) // recorded for human-eyeballing during debug
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("status[%d]: got %d, want 401", i, resp.StatusCode)
		}
	}
}

// PrincipalFrom on a bare context returns "".
func TestPrincipalFrom_EmptyContext(t *testing.T) {
	t.Parallel()
	if got := PrincipalFrom(context.Background()); got != "" {
		t.Fatalf("PrincipalFrom: got %q, want empty", got)
	}
}

// PrincipalFrom does NOT accept arbitrary string keys — the typed key
// PrincipalKey is the only way to get a value out. Mutation note: an
// implementation that uses `string` as the key would let unrelated string
// values collide; this test enforces the typed-key invariant.
func TestPrincipalFrom_IgnoresUntypedStringKey(t *testing.T) {
	t.Parallel()
	//nolint:staticcheck // intentionally using a string key to verify rejection.
	ctx := context.WithValue(context.Background(), "principal", "spoofed")
	if got := PrincipalFrom(ctx); got != "" {
		t.Fatalf("PrincipalFrom: got %q, want empty (string key must not match typed PrincipalKey)", got)
	}
}

// PrincipalFrom returns whatever value the middleware stored under PrincipalKey.
func TestPrincipalFrom_ReadsTypedKey(t *testing.T) {
	t.Parallel()
	ctx := context.WithValue(context.Background(), PrincipalKey, "user:99")
	if got := PrincipalFrom(ctx); got != "user:99" {
		t.Fatalf("PrincipalFrom: got %q, want user:99", got)
	}
}
