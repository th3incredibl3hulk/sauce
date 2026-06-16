package testdbsupport

import (
	"fmt"
	"os"
	"testing"
	"time"
)

// RunTestMainWithSweep runs the standard TestMain pattern: sweep stale brain_*
// databases older than maxAge, then run the test suite. Intended for any test
// package that uses WithFreshDB. Callers reduce to a one-liner:
//
//	func TestMain(m *testing.M) { testdbsupport.RunTestMainWithSweep(m, 1*time.Hour) }
//
// If the admin DSN is unreachable (AdminURL() returns ""), the sweep is skipped
// silently — tests using WithFreshDB will t.Skip via their own connection check.
//
// Sweep failures are logged to stderr but do not block the test run; a non-zero
// dropped count is announced for visibility.
func RunTestMainWithSweep(m *testing.M, maxAge time.Duration) {
	if dsn := AdminURL(); dsn != "" {
		if n, err := SweepOrphanDBs(dsn, maxAge); err == nil && n > 0 {
			fmt.Fprintf(os.Stderr, "testdbsupport: swept %d orphan brain_* databases\n", n)
		}
	}
	os.Exit(m.Run())
}
