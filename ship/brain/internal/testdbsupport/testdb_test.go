package testdbsupport_test

import (
	"fmt"
	"strings"
	"sync"
	"testing"

	"github.com/collibra/finch/internal/testdbsupport"
)

// TestNewDBName_UniqueUnderConcurrency pins the contract that the name
// generator MUST produce a unique name even when N goroutines call it within
// the same coarse clock tick. This is the Problem 1 fix: a process-local
// atomic counter suffix.
//
// The current testdb.go uses fmt.Sprintf("%s_%d_%d", prefix, pid, time.Now().UnixNano())
// which collides on macOS when two parallel goroutines call it within the
// same effective Now() tick. RED: testdbsupport.NewDBName does not yet exist.
func TestNewDBName_UniqueUnderConcurrency(t *testing.T) {
	t.Parallel()

	const goroutines = 200
	const iters = 5
	total := goroutines * iters

	names := make(chan string, total)
	var wg sync.WaitGroup
	wg.Add(goroutines)
	start := make(chan struct{})
	for i := 0; i < goroutines; i++ {
		go func() {
			defer wg.Done()
			<-start
			for j := 0; j < iters; j++ {
				names <- testdbsupport.NewDBName("brain_concurrency_test")
			}
		}()
	}
	close(start)
	wg.Wait()
	close(names)

	seen := make(map[string]struct{}, total)
	for n := range names {
		if _, dup := seen[n]; dup {
			t.Fatalf("duplicate name produced: %q (after %d unique)", n, len(seen))
		}
		seen[n] = struct{}{}
	}
	if len(seen) != total {
		t.Fatalf("expected %d unique names, got %d", total, len(seen))
	}
}

// TestNewDBName_HasPrefixAndShape pins the wire-shape contract so the sweep
// can rely on it for the unixnano-portion parse. Format is
// "<prefix>_finchtest_<pid>_<unixnano>_<counter>" — the trailing counter is
// what disambiguates same-tick callers, and the "finchtest" marker segment
// distinguishes test-owned DBs from any developer-local DB whose shape might
// otherwise match (e.g. brain_dev_dump_<unixnano>_v1).
func TestNewDBName_HasPrefixAndShape(t *testing.T) {
	t.Parallel()

	name := testdbsupport.NewDBName("brain_shape_test")
	if !strings.HasPrefix(name, "brain_shape_test_") {
		t.Fatalf("name %q missing prefix", name)
	}

	// Strip prefix; expect a "finchtest" marker followed by three numeric
	// segments separated by '_': pid, unixnano, counter.
	suffix := strings.TrimPrefix(name, "brain_shape_test_")
	parts := strings.Split(suffix, "_")
	if len(parts) != 4 {
		t.Fatalf("name %q: expected 4 segments after prefix (finchtest, pid, unixnano, counter), got %d (%v)", name, len(parts), parts)
	}
	if parts[0] != "finchtest" {
		t.Fatalf("name %q: expected first post-prefix segment to be %q (the test-DB sentinel marker), got %q", name, "finchtest", parts[0])
	}
	for i, p := range parts[1:] {
		if p == "" {
			t.Fatalf("name %q: numeric segment %d empty", name, i+1)
		}
		for _, r := range p {
			if r < '0' || r > '9' {
				t.Fatalf("name %q: segment %d (%q) contains non-digit %q", name, i+1, p, r)
			}
		}
	}
}

// TestNewDBName_IncludesFinchTestMarker pins the sentinel-segment contract:
// every NewDBName output must contain "_finchtest_" between the prefix and the
// pid segment. parseUnixNano relies on this marker to distinguish test-owned
// DBs from any developer-local DB whose underscore-separated shape might
// otherwise match (e.g. "brain_dev_dump_1700000000000000000_v1"). Without the
// marker, a future feature creating <prefix>_<purpose>_<timestamp>_<n> DBs
// would be silently swept on the next TestMain run.
//
// RED: the current NewDBName produces "<prefix>_<pid>_<unixnano>_<counter>"
// with no marker — this test should fail until GREEN inserts "finchtest".
func TestNewDBName_IncludesFinchTestMarker(t *testing.T) {
	t.Parallel()

	name := testdbsupport.NewDBName("brain_srv_test")
	if !strings.Contains(name, "_finchtest_") {
		t.Fatalf("NewDBName(%q) = %q; expected the name to contain %q sentinel marker so parseUnixNano can distinguish test DBs from developer-local DBs",
			"brain_srv_test", name, "_finchtest_")
	}
	// Marker must sit BETWEEN the prefix and the numeric segments — i.e.
	// directly after the prefix, not buried later. This is the positional
	// invariant parseUnixNano will rely on.
	if !strings.HasPrefix(name, "brain_srv_test_finchtest_") {
		t.Fatalf("NewDBName(%q) = %q; expected the marker %q immediately after the prefix",
			"brain_srv_test", name, "finchtest")
	}
}

// TestNewDBName_CounterMonotonicWithinProcess pins that successive calls
// produce monotonically distinct counter portions even when called serially
// (i.e. that the counter is a real atomic, not a function of Now()).
func TestNewDBName_CounterMonotonicWithinProcess(t *testing.T) {
	t.Parallel()

	const n = 50
	names := make([]string, n)
	for i := 0; i < n; i++ {
		names[i] = testdbsupport.NewDBName("brain_mono_test")
	}
	seen := make(map[string]struct{}, n)
	for _, nm := range names {
		if _, dup := seen[nm]; dup {
			t.Fatalf("duplicate serial name: %q", nm)
		}
		seen[nm] = struct{}{}
	}
}

// helperBuildName constructs a name in the LEGACY shape
// "<prefix>_<pid>_<unixnano>_<counter>" — i.e. WITHOUT the finchtest marker
// segment. After GREEN flips parseUnixNano to require the marker, names built
// by this helper must NOT be parseable as age-checkable, and SweepOrphanDBs
// must leave them alone (safety property). We keep this helper to write
// negative-shape tests against the new contract.
func helperBuildName(prefix string, unixnano int64, counter uint64) string {
	return fmt.Sprintf("%s_%d_%d_%d", prefix, 1, unixnano, counter)
}

// helperBuildMarkerName constructs a name in the NEW shape
// "<prefix>_finchtest_<pid>_<unixnano>_<counter>" — matching what GREEN's
// NewDBName will produce. Existing positive-control tests (DropsOldLeavesRecent,
// BestEffortReturnsCount) use this helper so they continue to assert that the
// sweep drops marker-tagged orphans, while the legacy helper above is used to
// assert that non-marker brain_* DBs are left alone.
func helperBuildMarkerName(prefix string, unixnano int64, counter uint64) string {
	return fmt.Sprintf("%s_finchtest_%d_%d_%d", prefix, 1, unixnano, counter)
}

// Compile-time reference so the helpers are used even before sweep tests below
// reference them (silences unused-warnings if a sweep test is gated/skipped).
var (
	_ = helperBuildName
	_ = helperBuildMarkerName
)
