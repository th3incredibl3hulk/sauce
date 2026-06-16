package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strconv"
	"testing"
	"testing/fstest"

	"github.com/collibra/finch/migrations"
)

// fakeSchemaChecker is a programmable SchemaChecker used by readyz tests.
// It returns the configured (version, err) tuple from AppliedVersion.
type fakeSchemaChecker struct {
	version int64
	err     error
	calls   int
}

func (f *fakeSchemaChecker) AppliedVersion(_ context.Context) (int64, error) {
	f.calls++
	return f.version, f.err
}

// expectedFromFS scans migrations.FS for files matching `^(\d+)_.*\.sql$`
// and returns the maximum numeric prefix. The readyz handler is expected to
// use the same logic, so the test asserts dynamically against today's count
// (currently 8) without hard-coding.
func expectedFromFS(t *testing.T) int64 {
	t.Helper()
	re := regexp.MustCompile(`^(\d+)_.*\.sql$`)
	var max int64
	err := fs.WalkDir(migrations.FS, ".", func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		m := re.FindStringSubmatch(d.Name())
		if m == nil {
			return nil
		}
		n, perr := strconv.ParseInt(m[1], 10, 64)
		if perr != nil {
			return perr
		}
		if n > max {
			max = n
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walk migrations.FS: %v", err)
	}
	if max == 0 {
		t.Fatal("expectedFromFS: no migrations found in migrations.FS")
	}
	return max
}

// newReadyzTestServer wires a router that includes /readyz backed by the
// supplied SchemaChecker. RED-time: the constructor referenced here must
// exist in GREEN — currently this will fail to compile.
func newReadyzTestServer(t *testing.T, checker SchemaChecker) *httptest.Server {
	t.Helper()
	r := NewRouterWithSchemaChecker(
		"test-secret-not-exercised-on-readyz",
		newFakeStore(),
		noopNoteStore{},
		nil, nil,
		checker,
	)
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return srv
}

func TestReadyz_OK(t *testing.T) {
	t.Parallel()
	expected := expectedFromFS(t)
	checker := &fakeSchemaChecker{version: expected, err: nil}
	srv := newReadyzTestServer(t, checker)

	resp, err := newTestClient().Get(srv.URL + "/readyz")
	if err != nil {
		t.Fatalf("GET /readyz: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("status: got %d want 200; body=%s", resp.StatusCode, string(b))
	}
	if got := resp.Header.Get("X-Request-ID"); got == "" {
		t.Fatal("X-Request-ID header missing on /readyz")
	}
	var body map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got := jsonNumberToInt64(t, body["applied"]); got != expected {
		t.Fatalf("applied: got %d want %d", got, expected)
	}
	if got := jsonNumberToInt64(t, body["expected"]); got != expected {
		t.Fatalf("expected: got %d want %d", got, expected)
	}
	if ok, _ := body["ok"].(bool); !ok {
		t.Fatalf("ok: got %v want true", body["ok"])
	}
	if _, hasReason := body["reason"]; hasReason {
		t.Fatalf("reason should be absent in ok response, got %v", body["reason"])
	}
}

func TestReadyz_SchemaStale(t *testing.T) {
	t.Parallel()
	expected := expectedFromFS(t)
	if expected < 2 {
		t.Skip("need at least 2 migrations to test stale schema")
	}
	applied := expected - 1
	checker := &fakeSchemaChecker{version: applied, err: nil}
	srv := newReadyzTestServer(t, checker)

	resp, err := newTestClient().Get(srv.URL + "/readyz")
	if err != nil {
		t.Fatalf("GET /readyz: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("status: got %d want 503; body=%s", resp.StatusCode, string(b))
	}
	var body map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got := jsonNumberToInt64(t, body["applied"]); got != applied {
		t.Fatalf("applied: got %d want %d", got, applied)
	}
	if got := jsonNumberToInt64(t, body["expected"]); got != expected {
		t.Fatalf("expected: got %d want %d", got, expected)
	}
	if ok, _ := body["ok"].(bool); ok {
		t.Fatalf("ok: got true want false")
	}
	if reason, _ := body["reason"].(string); reason != "schema_stale" {
		t.Fatalf("reason: got %q want %q", reason, "schema_stale")
	}
}

func TestReadyz_SchemaUninitialized(t *testing.T) {
	t.Parallel()
	expected := expectedFromFS(t)
	checker := &fakeSchemaChecker{version: 0, err: ErrSchemaUninitialized}
	srv := newReadyzTestServer(t, checker)

	resp, err := newTestClient().Get(srv.URL + "/readyz")
	if err != nil {
		t.Fatalf("GET /readyz: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("status: got %d want 503; body=%s", resp.StatusCode, string(b))
	}
	var body map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got := jsonNumberToInt64(t, body["applied"]); got != 0 {
		t.Fatalf("applied: got %d want 0", got)
	}
	if got := jsonNumberToInt64(t, body["expected"]); got != expected {
		t.Fatalf("expected: got %d want %d", got, expected)
	}
	if ok, _ := body["ok"].(bool); ok {
		t.Fatalf("ok: got true want false")
	}
	if reason, _ := body["reason"].(string); reason != "schema_uninitialized" {
		t.Fatalf("reason: got %q want %q", reason, "schema_uninitialized")
	}
}

func TestReadyz_DBUnreachable(t *testing.T) {
	t.Parallel()
	checker := &fakeSchemaChecker{version: 0, err: errors.New("connection refused")}
	srv := newReadyzTestServer(t, checker)

	resp, err := newTestClient().Get(srv.URL + "/readyz")
	if err != nil {
		t.Fatalf("GET /readyz: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("status: got %d want 503; body=%s", resp.StatusCode, string(b))
	}
	var body map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if ok, _ := body["ok"].(bool); ok {
		t.Fatalf("ok: got true want false")
	}
	if reason, _ := body["reason"].(string); reason != "db_unreachable" {
		t.Fatalf("reason: got %q want %q", reason, "db_unreachable")
	}
	// applied/expected may be omitted or zero — assert that if present they
	// are not used to mislead the caller into thinking schema state is known.
	if v, ok := body["applied"]; ok {
		if jsonNumberToInt64(t, v) != 0 {
			t.Fatalf("applied: got %v want absent or 0", v)
		}
	}
}

func TestReadyz_RequestIDHeaderPresent(t *testing.T) {
	t.Parallel()
	expected := expectedFromFS(t)
	checker := &fakeSchemaChecker{version: expected}
	srv := newReadyzTestServer(t, checker)

	resp, err := newTestClient().Get(srv.URL + "/readyz")
	if err != nil {
		t.Fatalf("GET /readyz: %v", err)
	}
	defer resp.Body.Close()
	if got := resp.Header.Get("X-Request-ID"); got == "" {
		t.Fatal("X-Request-ID header missing on /readyz")
	}
}

// TestReadyz_HealthzUnchanged guards against a refactor that accidentally
// rewires /healthz through the schema-aware handler. /healthz must remain
// trivial: 200 with {"status":"ok"} regardless of SchemaChecker state.
func TestReadyz_HealthzUnchanged(t *testing.T) {
	t.Parallel()
	// Even with a checker that would fail readiness, /healthz must be 200/ok.
	checker := &fakeSchemaChecker{version: 0, err: errors.New("boom")}
	srv := newReadyzTestServer(t, checker)

	resp, err := newTestClient().Get(srv.URL + "/healthz")
	if err != nil {
		t.Fatalf("GET /healthz: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status: got %d want 200", resp.StatusCode)
	}
	var body map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body["status"] != "ok" {
		t.Fatalf("status field: got %q want %q", body["status"], "ok")
	}
	if got := resp.Header.Get("X-Request-ID"); got == "" {
		t.Fatal("X-Request-ID header missing on /healthz")
	}
	if checker.calls != 0 {
		t.Fatalf("/healthz must not invoke SchemaChecker; got %d calls", checker.calls)
	}
}

// TestScanMaxMigrationVersion_EmptyFS asserts that a migrations FS containing
// no goose-style `<digits>_*.sql` files fails closed via
// errMigrationsUnavailable. Without this guard, the handler would report
// expected=0 and treat any applied schema as "ahead", silently passing the
// probe — which is the failure mode the readyz endpoint exists to catch.
func TestScanMaxMigrationVersion_EmptyFS(t *testing.T) {
	t.Parallel()
	empty := fstest.MapFS{}
	if _, err := scanMaxMigrationVersion(empty); !errors.Is(err, errMigrationsUnavailable) {
		t.Fatalf("empty FS: got err %v, want errMigrationsUnavailable", err)
	}
}

// TestScanMaxMigrationVersion_IgnoresNonMatching asserts that files which
// don't match the `^\d+_.*\.sql$` pattern are silently skipped. If every
// file fails to match, the function must still fail closed.
func TestScanMaxMigrationVersion_IgnoresNonMatching(t *testing.T) {
	t.Parallel()
	noisy := fstest.MapFS{
		"README.md":        {Data: []byte("notes")},
		"embed.go":         {Data: []byte("package x")},
		"not_a_number.sql": {Data: []byte("-- skip")},
	}
	if _, err := scanMaxMigrationVersion(noisy); !errors.Is(err, errMigrationsUnavailable) {
		t.Fatalf("noisy FS with no matches: got err %v, want errMigrationsUnavailable", err)
	}
}

// TestScanMaxMigrationVersion_ReturnsMax confirms the helper picks the max
// numeric prefix even when files are not in lexical order.
func TestScanMaxMigrationVersion_ReturnsMax(t *testing.T) {
	t.Parallel()
	fsys := fstest.MapFS{
		"00001_a.sql":   {Data: []byte("--")},
		"00042_mid.sql": {Data: []byte("--")},
		"00007_b.sql":   {Data: []byte("--")},
	}
	got, err := scanMaxMigrationVersion(fsys)
	if err != nil {
		t.Fatalf("scan: %v", err)
	}
	if got != 42 {
		t.Fatalf("max version: got %d want 42", got)
	}
}

// TestScanMaxMigrationVersion_IgnoresSubdirs guards the depth-1 scan
// invariant. fs.WalkDir recurses, so a stray `subdir/00099_foo.sql` would be
// counted today — but goose looks at one directory only. If the FS picked up
// a 99 from a subdir while the root only has up to 8, /readyz would treat the
// applied schema as stale forever. GREEN switches to fs.ReadDir(fsys, ".").
func TestScanMaxMigrationVersion_IgnoresSubdirs(t *testing.T) {
	t.Parallel()
	fsys := fstest.MapFS{
		"00001_real.sql":              {Data: []byte("--")},
		"00002_real.sql":              {Data: []byte("--")},
		"subdir/00099_should_not.sql": {Data: []byte("--")},
		"deeper/dir/00500_nope.sql":   {Data: []byte("--")},
	}
	got, err := scanMaxMigrationVersion(fsys)
	if err != nil {
		t.Fatalf("scan: %v", err)
	}
	if got != 2 {
		t.Fatalf("max version: got %d want 2 (subdir entries must be ignored)", got)
	}
}

// validProvider returns a constant version — used as the injected provider in
// tests that exercise non-provider failure paths via ReadyzWithProvider.
func validProvider(v int64) ExpectedVersionFunc {
	return func() (int64, error) { return v, nil }
}

// TestReadyz_MigrationsUnavailable exercises the migrations_unavailable
// branch via the injected provider. The default sync.Once-backed provider
// pins this branch behind global state — once any test loads migrations.FS
// successfully, the branch becomes unreachable. ReadyzWithProvider lets the
// test inject errMigrationsUnavailable directly.
func TestReadyz_MigrationsUnavailable(t *testing.T) {
	t.Parallel()
	checker := &fakeSchemaChecker{version: 42}
	provider := func() (int64, error) { return 0, errMigrationsUnavailable }
	h := ReadyzWithProvider(checker, provider)

	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/readyz", nil)
	h.ServeHTTP(rec, req)

	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("status: got %d want 503", rec.Code)
	}
	var body map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if reason, _ := body["reason"].(string); reason != reasonMigrationsUnavailable {
		t.Fatalf("reason: got %q want %q", reason, reasonMigrationsUnavailable)
	}
	if ok, _ := body["ok"].(bool); ok {
		t.Fatalf("ok: got true want false")
	}
	if checker.calls != 0 {
		t.Fatalf("checker must not be called when migrations are unavailable; got %d calls", checker.calls)
	}
}

// TestReadyz_NilChecker asserts that a nil SchemaChecker is reported as a
// distinct, accurate reason: probe_unconfigured. Today the handler returns
// db_unreachable for nil checker, which is misleading — the DB may be fine,
// the operator just hasn't wired the probe. GREEN introduces a new reason
// constant `probe_unconfigured` for this case.
func TestReadyz_NilChecker(t *testing.T) {
	t.Parallel()
	h := ReadyzWithProvider(nil, validProvider(8))

	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/readyz", nil)
	h.ServeHTTP(rec, req)

	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("status: got %d want 503", rec.Code)
	}
	var body map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if reason, _ := body["reason"].(string); reason != reasonProbeUnconfigured {
		t.Fatalf("reason: got %q want %q", reason, reasonProbeUnconfigured)
	}
	if ok, _ := body["ok"].(bool); ok {
		t.Fatalf("ok: got true want false")
	}
}

// TestReadyz_AppliedAhead documents that applied > expected is treated as ok.
// During a rollout the operator may apply a forward-only hotfix migration
// before the binary catches up; /readyz must not flap during that window.
func TestReadyz_AppliedAhead(t *testing.T) {
	t.Parallel()
	expected := int64(8)
	applied := expected + 1
	checker := &fakeSchemaChecker{version: applied}
	h := ReadyzWithProvider(checker, validProvider(expected))

	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/readyz", nil)
	h.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status: got %d want 200; body=%s", rec.Code, rec.Body.String())
	}
	var body map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got := jsonNumberToInt64(t, body["applied"]); got != applied {
		t.Fatalf("applied: got %d want %d", got, applied)
	}
	if got := jsonNumberToInt64(t, body["expected"]); got != expected {
		t.Fatalf("expected: got %d want %d", got, expected)
	}
	if ok, _ := body["ok"].(bool); !ok {
		t.Fatalf("ok: got %v want true", body["ok"])
	}
}

// TestReadyz_ResponseShapeAlwaysIncludesAppliedExpected enforces the GREEN
// invariant that every 503 response — regardless of reason — embeds the
// `applied` and `expected` fields (zero-sentinel when unknown). Operator
// dashboards parse a single shape; today schema_stale and schema_uninitialized
// include them, but db_unreachable / migrations_unavailable / probe_unconfigured
// do not.
func TestReadyz_ResponseShapeAlwaysIncludesAppliedExpected(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name     string
		handler  http.HandlerFunc
		wantCode int
	}{
		{
			name:     "schema_stale",
			handler:  ReadyzWithProvider(&fakeSchemaChecker{version: 5}, validProvider(8)),
			wantCode: http.StatusServiceUnavailable,
		},
		{
			name:     "schema_uninitialized",
			handler:  ReadyzWithProvider(&fakeSchemaChecker{version: 0, err: ErrSchemaUninitialized}, validProvider(8)),
			wantCode: http.StatusServiceUnavailable,
		},
		{
			name:     "db_unreachable",
			handler:  ReadyzWithProvider(&fakeSchemaChecker{version: 0, err: errors.New("connection refused")}, validProvider(8)),
			wantCode: http.StatusServiceUnavailable,
		},
		{
			name:     "migrations_unavailable",
			handler:  ReadyzWithProvider(&fakeSchemaChecker{version: 8}, func() (int64, error) { return 0, errMigrationsUnavailable }),
			wantCode: http.StatusServiceUnavailable,
		},
		{
			name:     "probe_unconfigured",
			handler:  ReadyzWithProvider(nil, validProvider(8)),
			wantCode: http.StatusServiceUnavailable,
		},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			rec := httptest.NewRecorder()
			req := httptest.NewRequest(http.MethodGet, "/readyz", nil)
			tc.handler.ServeHTTP(rec, req)

			if rec.Code != tc.wantCode {
				t.Fatalf("status: got %d want %d", rec.Code, tc.wantCode)
			}
			var body map[string]any
			if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
				t.Fatalf("decode: %v", err)
			}
			if _, ok := body["applied"]; !ok {
				t.Fatalf("%s: response missing `applied` field; body=%s", tc.name, rec.Body.String())
			}
			if _, ok := body["expected"]; !ok {
				t.Fatalf("%s: response missing `expected` field; body=%s", tc.name, rec.Body.String())
			}
		})
	}
}

// TestExpectedSchemaVersion_DoesNotCacheError captures the GREEN invariant
// that the sync.Once-backed cache only persists on success. The current
// implementation latches the *first* result — including errors — for the
// process lifetime, so a transient FS read failure during the very first
// /readyz call would permanently brick readiness even after the underlying
// issue is resolved.
//
// This test requires the cache to be instance-bound (NewExpectedVersionCache
// returns a fresh instance per test). The package-level singleton is then a
// thin wrapper around one such instance.
func TestExpectedSchemaVersion_DoesNotCacheError(t *testing.T) {
	t.Parallel()
	flaky := errors.New("transient FS error")
	calls := 0
	scan := func() (int64, error) {
		calls++
		if calls == 1 {
			return 0, flaky
		}
		return 8, nil
	}
	cache := NewExpectedVersionCache(scan)

	if _, err := cache.Get(); !errors.Is(err, flaky) {
		t.Fatalf("first call: got err %v, want %v", err, flaky)
	}
	got, err := cache.Get()
	if err != nil {
		t.Fatalf("second call: got err %v, want nil (error must not be cached)", err)
	}
	if got != 8 {
		t.Fatalf("second call: got %d, want 8", got)
	}
	if calls != 2 {
		t.Fatalf("scan invocations: got %d want 2 (cache must retry after error)", calls)
	}

	// Third call must be served from cache — once a successful value is
	// recorded, scan must not be invoked again.
	if _, err := cache.Get(); err != nil {
		t.Fatalf("third call: %v", err)
	}
	if calls != 2 {
		t.Fatalf("scan invocations after cache hit: got %d want 2 (success must be cached)", calls)
	}
}

// jsonNumberToInt64 decodes a JSON number (which json.Decode renders as
// float64 into map[string]any) into int64 for clean comparison.
func jsonNumberToInt64(t *testing.T, v any) int64 {
	t.Helper()
	switch n := v.(type) {
	case float64:
		return int64(n)
	case int64:
		return n
	case int:
		return int64(n)
	case nil:
		t.Fatalf("expected number, got nil")
	}
	t.Fatalf("expected number, got %T (%v)", v, v)
	return 0
}
