package api

import (
	"context"
	"errors"
	"io/fs"
	"net/http"
	"regexp"
	"strconv"
	"sync"

	"github.com/collibra/finch/migrations"
)

// SchemaChecker reports the highest goose migration version applied to the
// database. Implementations must return ErrSchemaUninitialized when the
// migration tracking table is missing or empty (i.e. the DB has never been
// migrated). All other errors indicate the DB is unreachable or unhealthy.
type SchemaChecker interface {
	AppliedVersion(ctx context.Context) (int64, error)
}

// ErrSchemaUninitialized signals that the DB has no migration state yet —
// the goose_db_version table is missing or empty. Distinct from generic
// connectivity errors so /readyz can return a precise reason.
var ErrSchemaUninitialized = errors.New("schema uninitialized")

// errMigrationsUnavailable signals that the embedded migrations FS yielded
// zero versioned SQL files. Treated as fail-closed: returning expected=0
// would let any applied schema look "ahead" and pass, defeating the probe.
var errMigrationsUnavailable = errors.New("no embedded migrations found")

// /readyz response reasons. Keep in sync with operator runbooks.
const (
	reasonDBUnreachable         = "db_unreachable"
	reasonSchemaUninitialized   = "schema_uninitialized"
	reasonSchemaStale           = "schema_stale"
	reasonMigrationsUnavailable = "migrations_unavailable"
	reasonProbeUnconfigured     = "probe_unconfigured"
)

var migrationFilenameRE = regexp.MustCompile(`^(\d+)_.*\.sql$`)

// scanMaxMigrationVersion lists the root of fsys (depth-1 only — goose looks
// at one directory) for files matching the goose-style `^(\d+)_.*\.sql$`
// filename pattern and returns the maximum numeric prefix. Returns
// errMigrationsUnavailable if no matching files exist — the caller must fail
// closed since a zero expected version would make every applied schema look
// ahead.
func scanMaxMigrationVersion(fsys fs.FS) (int64, error) {
	entries, err := fs.ReadDir(fsys, ".")
	if err != nil {
		return 0, err
	}
	var max int64
	for _, d := range entries {
		if d.IsDir() {
			continue
		}
		m := migrationFilenameRE.FindStringSubmatch(d.Name())
		if m == nil {
			continue
		}
		n, perr := strconv.ParseInt(m[1], 10, 64)
		if perr != nil {
			return 0, perr
		}
		if n > max {
			max = n
		}
	}
	if max == 0 {
		return 0, errMigrationsUnavailable
	}
	return max, nil
}

// ExpectedVersionFunc returns the highest migration version the binary
// expects to see applied. Used by ReadyzWithProvider for dependency injection
// in tests.
type ExpectedVersionFunc func() (int64, error)

// ExpectedVersionCache memoizes a successful scan result. Errors are NOT
// cached — a transient FS failure on first call must not permanently brick
// readiness once the underlying issue is resolved. sync.Once is intentionally
// avoided here because it has no notion of "retry on error".
type ExpectedVersionCache struct {
	scan func() (int64, error)
	mu   sync.Mutex
	val  int64
	ok   bool
}

// NewExpectedVersionCache returns a cache backed by scan. Subsequent Get
// calls re-invoke scan until it returns a nil error, after which the value
// is locked in for the lifetime of the cache.
func NewExpectedVersionCache(scan func() (int64, error)) *ExpectedVersionCache {
	return &ExpectedVersionCache{scan: scan}
}

// Get returns the cached value, or runs the scan and caches its result on
// success. Errors are surfaced but not cached. Concurrent callers serialize
// on c.mu — the first to acquire runs scan, the rest read the cached value
// once it returns. scan is invoked at most once per success; on error,
// subsequent callers will retry.
func (c *ExpectedVersionCache) Get() (int64, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.ok {
		return c.val, nil
	}
	v, err := c.scan()
	if err != nil {
		return 0, err
	}
	c.val = v
	c.ok = true
	return v, nil
}

// defaultExpectedVersion is the package-level cache backed by the embedded
// migrations FS. Process-wide, scanned once on first /readyz request.
var defaultExpectedVersion = NewExpectedVersionCache(func() (int64, error) {
	return scanMaxMigrationVersion(migrations.FS)
})

// Readyz returns an http.HandlerFunc that reports schema readiness based on
// the supplied SchemaChecker, using the default migrations.FS-backed expected
// version provider.
func Readyz(checker SchemaChecker) http.HandlerFunc {
	return ReadyzWithProvider(checker, defaultExpectedVersion.Get)
}

// ReadyzWithProvider is the dependency-injected form of Readyz. Tests use
// this to exercise branches that the singleton cache pins behind global
// state (e.g. migrations_unavailable).
//
// Note on applied > expected: the handler treats this as ok. Operators may
// have applied a hotfix migration ahead of the binary's embedded set; we do
// not want /readyz to flap during a rollout. The probe asks "is this binary
// safe to serve traffic", and a forward-only schema satisfies that.
//
// Every 503 response embeds `applied` and `expected` (zero-sentinel when
// unknown) so operator dashboards can parse a single shape.
func ReadyzWithProvider(checker SchemaChecker, expected ExpectedVersionFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		exp, err := expected()
		if err != nil {
			reason := reasonDBUnreachable
			if errors.Is(err, errMigrationsUnavailable) {
				reason = reasonMigrationsUnavailable
			}
			RespondJSON(w, http.StatusServiceUnavailable, map[string]any{
				"ok":       false,
				"reason":   reason,
				"applied":  int64(0),
				"expected": int64(0),
			})
			return
		}

		if checker == nil {
			RespondJSON(w, http.StatusServiceUnavailable, map[string]any{
				"ok":       false,
				"reason":   reasonProbeUnconfigured,
				"applied":  int64(0),
				"expected": exp,
			})
			return
		}

		applied, cerr := checker.AppliedVersion(r.Context())
		switch {
		case errors.Is(cerr, ErrSchemaUninitialized):
			RespondJSON(w, http.StatusServiceUnavailable, map[string]any{
				"applied":  int64(0),
				"expected": exp,
				"ok":       false,
				"reason":   reasonSchemaUninitialized,
			})
		case cerr != nil:
			RespondJSON(w, http.StatusServiceUnavailable, map[string]any{
				"ok":       false,
				"reason":   reasonDBUnreachable,
				"applied":  int64(0),
				"expected": exp,
			})
		case applied < exp:
			RespondJSON(w, http.StatusServiceUnavailable, map[string]any{
				"applied":  applied,
				"expected": exp,
				"ok":       false,
				"reason":   reasonSchemaStale,
			})
		default:
			RespondJSON(w, http.StatusOK, map[string]any{
				"applied":  applied,
				"expected": exp,
				"ok":       true,
			})
		}
	}
}
