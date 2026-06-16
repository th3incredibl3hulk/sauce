# TDD Agent Memory

## Toolchain
- Language: Go 1.26.1 (managed via mise)
- Test runner: `go test ./... -race -count=1`
- Coverage: `go test -coverprofile=coverage.out ./path/to/package/ && go tool cover -func=coverage.out` -- baseline: 0.0% (as of 2026-04-06, no tests exist yet)
- Coverage note: Go 1.26.1 is missing `covdata` tool. Do NOT use `-coverprofile` with `./...` when packages have no test files. Run coverage per-package only on packages that have `*_test.go` files.
- Mutation testing: `gremlins unleash ./path/to/package/` (gremlins 0.6.0, no .gremlins.yaml -- uses defaults)
- PBT framework: not available
- Formatter: `gofmt -w .`
- Linter: `go vet ./...` (golangci-lint not installed)
- Graph script: `scripts/tdd-test-map.sh`

## Test Conventions
- Naming: `*_test.go` co-located with source files (same package)
- Assertion style: stdlib `testing` only -- no testify, no gomock
- Use `t.Fatal`/`t.Fatalf` for hard failures, `t.Error`/`t.Errorf` for soft failures
- Use `t.Helper()` in test helper functions
- HTTP tests: use `net/http/httptest.NewServer` or `httptest.NewRecorder`
- Table-driven tests: use `[]struct{ name string; ... }` with `t.Run(tc.name, ...)`
- No external mocking frameworks -- use interfaces and hand-written fakes

## Known Test Helpers
- No test helpers exist yet. This project has zero test files.
- `internal/graph/seed.go`: `Seed(g *Graph)` populates graph with demo data -- useful for integration-style tests

## Patterns
- Graph/API boundary: graph methods deal in `models.*` types. API handlers deal in HTTP. Test graph and API separately.
- Thread safety: Graph uses `sync.RWMutex`. Write concurrent tests using `t.Parallel()` and goroutines.
- The graph is seeded via `seed.Seed(g)` for demo data. Tests should build minimal graphs with `graph.New()` + explicit `AddNode`/`AddEdge`/`AddAction` calls rather than relying on seed data.

## TDD Cycle History
(Populated by agents after each cycle.)
