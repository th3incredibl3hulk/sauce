# Brain TDD Agent Memory

Memory for the brain-tdd-{red,green,refactor} trio operating on `ship/brain/`.

## Toolchain
- Language: Go 1.26.1 (pinned in `ship/mise.toml`)
- Module path: `github.com/collibra/finch` (deliberate -- on-disk path is `ship/brain/`, but imports use the eventual repo URL)
- Project root: `ship/brain/` -- has its own `go.mod` and `Makefile`. Always run commands from there.
- Test runner: `go test ./... -race -count=1` (or `make test`)
- Coverage: `go test -coverprofile=coverage.out ./... && go tool cover -func=coverage.out` -- baseline: **17.1% total** (95.2% in `internal/api`, 0% elsewhere) as of 2026-04-24
- Mutation testing: `gremlins unleash ./path/to/package/` -- gremlins IS installed via mise
- PBT framework: not in use; stdlib `testing` only
- Formatter: `gofmt -w .` (or `make fmt`)
- Linter: `go vet ./...` (or `make lint`). No golangci-lint configured at the Brain level.
- Graph script: `scripts/tdd-test-map.sh`

## Test Conventions
- Naming: `*_test.go`, co-located with source, same package (no `_test` suffix package)
- Style: table-driven, with `t.Parallel()` on the outer test and inside each subtest
- Assertion style: stdlib `testing` only -- `t.Fatalf`, `t.Errorf`. No testify, no gomock.
- HTTP testing: `net/http/httptest.NewServer(NewRouter())` + `t.Cleanup(srv.Close)`
- Setup/teardown: `t.Cleanup(...)` exclusively. No suite-style fixtures.
- Reference test: `internal/api/healthz_test.go`

## Known Test Helpers
- `internal/api.NewRouter()` -- chi router constructor used in handler tests
- (No shared test utilities yet -- this is a young codebase. Expect this section to grow.)

## Patterns
- **HTTP handler tests**: spin up a real `httptest.NewServer` against `NewRouter()` rather than calling handlers directly. Verifies middleware (request ID, etc.) is wired correctly.
- **Table-driven cases**: each row has `name`, inputs, and `want*` fields. Use `t.Run(tc.name, ...)` and call `t.Parallel()` inside.
- **Cleanup**: prefer `t.Cleanup(srv.Close)` over `defer srv.Close()` -- composes better with helpers.
- **Module imports in tests**: always import via `github.com/collibra/finch/internal/...`, never via relative paths.

## Build / Run notes
- Brain has its own Makefile; `make build`, `make test`, `make lint`, `make fmt`, `make run` are all defined.
- Version info is injected at build time via ldflags into `internal/version`.
- Migrations live in `migrations/` and are run via goose (see `internal/db/migrate.go`).

## TDD Cycle History
(Populated by agents after each cycle. Format: date, task, RED tests written, GREEN impl, REFACTOR changes, coverage delta, mutation score delta if available.)

- 2026-04-25 — sauce-ajr + sauce-0tr GREEN: Search + References implemented.
  `internal/api/search.go` parses q/type/limit/cursor, validates utf8/null,
  clamps limit to [1,200], gates cross-tenant via ProjectExistsForTenant, maps
  ErrNoteNotFound→404. `internal/api/edges.go` parses note id, calls
  ListReferencesFrom, maps ErrNoteNotFound→404, edges initialized to []. DB
  `Search` uses websearch_to_tsquery + ts_rank_cd + ts_headline with projects
  JOIN tenant filter. DB `ListReferencesFrom` two-step: visibility check via
  notes JOIN projects, then outbound edges LIMIT 500 ordered by created_at ASC.
  All tests green (go test ./... -race -count=1) including pgvector DB tests.

- 2026-04-25 — sauce-ajr + sauce-0tr RED: Search API + References API.
  Added `Search` and `ListReferencesFrom` to `NoteStore`, with `SearchOptions`
  / `SearchResult` (search.go) and envelopes `searchResponse` /
  `listReferencesResponse`. Stub handlers in `internal/api/search.go`,
  `internal/api/edges.go`, mounted via MountSearch/MountReferences inside
  MountNotes (no router.go signature change — single-store wiring).
  Stub repo in `internal/db/search.go`, `internal/db/edges.go`. Extended
  fakeNoteStore with searchErr/searchResults/referencesErr + outbound-only
  edges filter. 28+ failing tests across api & db packages.

- 2026-04-25 — sauce-dk3 RED: Notes HTTP API + repo + frontmatter parser.
  Wrote failing tests across `internal/api/notes_test.go`,
  `internal/api/notes_harness_test.go` (fakeNoteStore + noopNoteStore),
  `internal/db/notes_test.go`, `internal/frontmatter/parse_test.go`.
  Stubs in `internal/api/notes.go`, `internal/db/notes.go`,
  `internal/frontmatter/parse.go`. Wired `MountNotes` into `NewRouter`
  (signature change: now takes NoteStore too — updated server.go,
  healthz_test.go, auth_test.go callers via a `noopNoteStore` no-op fake).
  Lint clean, existing tests still pass.

## Patterns: signature changes that ripple

- `NewRouter` adds new store args as the API grows (projects → +notes).
  When RED extends it, `grep -rn "NewRouter("` first; existing test callers
  (auth_test.go, healthz_test.go) need a no-op fake for the new arg.
  Pattern: define `type noopXStore struct{}` returning `ErrXNotFound` on
  every method; pass `noopXStore{}` everywhere the route isn't exercised.
