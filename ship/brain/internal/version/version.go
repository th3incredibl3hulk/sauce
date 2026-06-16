// Package version exposes build-time version metadata for the brain binary.
package version

import "fmt"

// Set via -ldflags at build time.
var (
	Version = "dev"
	Commit  = "unknown"
)

// String returns a human-readable version banner.
func String() string {
	return fmt.Sprintf("brain %s (%s)", Version, Commit)
}
