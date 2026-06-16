---
name: bootstrap_state
description: TDD bootstrap state for context engine -- toolchain findings, Go 1.26.1 covdata issue, gremlins config
type: project
---

TDD bootstrap completed 2026-04-06 for context engine (semantic context engine PoC).

**Why:** Setting up TDD infrastructure for a greenfield Go project with zero existing tests.

**How to apply:**
- Go 1.26.1 is missing the `covdata` tool from its toolchain. Coverage commands (`-coverprofile`) fail when run against packages with no test files. Always run coverage per-package on packages that have `*_test.go` files, never with `./...` until all packages have tests.
- gremlins 0.6.0 is installed via mise but maps to Go 1.23.0's bin directory. It works but may need GOTOOLCHAIN hints if it conflicts with Go 1.26.1.
- golangci-lint is not installed. Only `go vet` is available for linting.
- No PBT framework (rapid) is installed.
