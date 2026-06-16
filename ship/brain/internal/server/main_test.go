package server_test

import (
	"testing"
	"time"

	"github.com/collibra/finch/internal/testdbsupport"
)

// TestMain runs SweepOrphanDBs before any test in this package's binary.
// See testdbsupport.RunTestMainWithSweep for the contract.
func TestMain(m *testing.M) {
	testdbsupport.RunTestMainWithSweep(m, 1*time.Hour)
}
