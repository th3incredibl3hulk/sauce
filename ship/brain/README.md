# Brain — the Go engine for Finch

Brain is the internal Go service for Finch. It speaks HTTP only to **Bird**
(the Rails control plane) over loopback in dev and over mTLS in production.
Bird is the sole external surface of the product.

See `finch-architecture.md` and `002-finch-conventions.md`
in the sauce repo for the authoritative design.

## Module path note

The Go module is `github.com/collibra/finch` even though the code currently
lives at `ship/brain/` inside the sauce repo. This is deliberate — when Brain
moves to its own repo, no import paths need to change. See ADR-002 §2.

## Quickstart

Prerequisite: PostgreSQL 18 with pgvector (use `make db-up` from
`ship/`, which runs `pgvector/pgvector:pg18`). Brain stores graph data
and pgvector embeddings in the `brain` database; ADR-003 has the
database-per-service rationale.

```bash
make build               # produces bin/brain
./bin/brain serve        # binds 127.0.0.1:8080
curl -sf http://127.0.0.1:8080/healthz
```

For a fully containerized Bird+Brain stack (appliance shape used in demos and
CI), use `make finch-up` from `ship/`. See `ship/README.md` for the
two-paths-for-local-dev split.

## Subcommands

```
brain serve              # start the HTTP server
brain migrate up         # apply pending goose migrations
brain migrate down       # roll back the most recent migration
```

## Configuration

All configuration is read from the process environment by viper. In dev,
direnv populates these from `ship/.envrc` (see ADR-002 §5).

| Env var                    | Default                                          | Notes |
| -------------------------- | ------------------------------------------------ | ----- |
| `FINCH_BRAIN_ADDR`         | `127.0.0.1:8080`                                 | Loopback only — never `0.0.0.0`. See architecture §1.1. |
| `BRAIN_DATABASE_URL`       | `postgres://finch:finch@localhost:5432/brain?sslmode=disable` | Used by `migrate` and `serve`. `serve` opens a pgxpool and pings on startup; a bad URL causes fast failure before the listener binds. |
| `BRAIN_AUTO_MIGRATE`       | `false`                                          | When `true`, `brain serve` runs `goose MigrateUp` before binding the HTTP listener. **Off by default** — see below. |
| `BIRD_BRAIN_SHARED_SECRET` | (unset)                                          | Shared secret Bird presents to Brain. Brain refuses to start if this is empty. |
| `FINCH_LOG_FORMAT`         | `json`                                           | `json` or `text`. |
| `FINCH_LOG_LEVEL`          | `info`                                           | `debug`, `info`, `warn`, `error`. |

## Database pool and migrations at serve time

`brain serve` opens a `*pgxpool.Pool` against `BRAIN_DATABASE_URL` and pings
the database before binding the TCP listener. A misconfigured URL causes the
process to exit immediately with an error — fail-fast rather than serving
requests that will immediately error on any DB call.

### BRAIN_AUTO_MIGRATE

Setting `BRAIN_AUTO_MIGRATE=true` causes `brain serve` to run `goose MigrateUp`
against the database before starting the HTTP listener.

**This is disabled by default.** In production, multiple Brain replicas start
concurrently; if every replica runs migrations on startup, you get a race
between goose instances on the same database. The safe production path is
`brain migrate up` as a pre-deploy job (e.g., a Kubernetes init container or a
CI step that runs once before rolling out the new replica set).

Use `BRAIN_AUTO_MIGRATE=true` in:
- Local dev where you are running a single instance and want `brain serve` to
  apply pending migrations automatically.
- Staging environments that run a single replica.

Never use it in multi-replica production deployments.

## Listener binding

The default bind is `127.0.0.1:8080`. **Do not change this to `0.0.0.0`.**
Brain has no built-in authn/authz for arbitrary callers; its trust model
assumes only Bird (or, in prod, a sidecar mTLS terminator) can reach it.
Exposing the listener directly is a Sev-1.

## Layout

```
cmd/brain/        - cobra root and subcommands (serve, migrate)
internal/api/     - chi router, middleware, response helpers
internal/config/  - viper-driven Config + slog setup
internal/db/      - goose migration runner
internal/server/  - HTTP server lifecycle (Run + graceful shutdown)
internal/version/ - build-time version metadata
migrations/       - goose .sql files (empty; owned by sauce-2bp)
```

## TDD

TDD agents are configured for Brain. Invoke `brain-tdd-red` -> `brain-tdd-green` -> `brain-tdd-refactor` for a cycle. Pass `--auto` to RED for autonomous test generation (default is assisted mode).

- Toolchain: Go 1.26.1, stdlib `testing`, `net/http/httptest`, gremlins (mutation testing)
- Graph: `scripts/tdd-test-map.sh` generates `test-map.json`
- Memory: `.claude/agent-memory/tdd/MEMORY.md`
- Guards: RED can only edit `*_test.go`, GREEN can only edit implementation files (enforced by hooks). REFACTOR has no guard -- it reviews and fixes both.
- Hooks: post-edit `gofmt`, stop-gate runs the full test suite and blocks completion on failure.

Agent sources live at `ship/brain/.claude/agents/brain-tdd-{red,green,refactor}.md`. The repo-root `.claude/agents/` will get symlinks to these in a follow-up step.

