# Context Engine — Semantic Graph PoC

A proof-of-concept for a semantic context engine that serves enterprise knowledge to AI agents and humans. Maintains a knowledge graph of business concepts, their relationships, and executable affordances. Exposes resolve/execute/publish endpoints and returns SIREN-inspired hypermedia responses serializable as JSON+LD or Markdown.

Extended with a formal verification subsystem: an LLM can call `ce prove` to check whether a conclusion follows provably from a set of facts and rules, receiving a verified derivation or an honest "cannot prove."

## Architecture

Three components from a single Go module plus a Rust sidecar:

- `server` — REST API with Postgres-backed knowledge graph. Exposes resolve/execute/publish and proof endpoints.
- `ce` — CLI client for humans and LLMs. Subcommands: `ce prove`, `ce query`, `ce list`, `ce describe`, `ce explain`, `ce code`.
- `prove-sidecar` — Rust binary embedding Oxigraph (SPARQL store) and Nemo (Datalog reasoning + proof tracing). Exposes HTTP endpoints `/prove` and `/query`. Go communicates with it over HTTP — no cgo, no FFI.

```
ce CLI (Go)
    │
    ├── prove/query/explain → prove-sidecar HTTP API
    │                              ├── Oxigraph (SPARQL endpoint, persistent fact store)
    │                              └── Nemo (on-demand Datalog + proof tracing)
    │
    ├── resolve/publish → server HTTP API
    │                         └── Postgres (nodes, edges, actions, embeddings, proof cache, rules)
    │
    └── code → tree-sitter + Go graph algorithms (local, no external service)
```

See `docs/proof-architecture.md` for the full architecture diagram and component responsibilities.

## Constraints

- Go single module, two binaries under `cmd/`
- Postgres for non-graph persistence: proof objects (JSONB), rule sets, embeddings, metadata. No ORM — raw pgx.
- JSON REST API over HTTP with content negotiation (JSON+LD and Markdown)
- Structured logging via `slog` (stdlib)
- Consumer identity filtering via `X-Consumer-Role` header (engineer | analyst)
- Status columns use string constants, not enums
- Rust sidecar communicates over HTTP — clean process boundary, no cgo in Go service

## Dependencies

```
github.com/go-chi/chi/v5
github.com/spf13/cobra
github.com/spf13/viper
github.com/google/uuid
github.com/jackc/pgx/v5
github.com/pgvector/pgvector-go
gopkg.in/yaml.v3
```

No testcontainers. Use stdlib `testing` and `net/http/httptest`. Integration tests use a real Postgres instance (see docker-compose.yml).

## Build / Test / Run

```bash
make build          # Build both binaries to bin/
make server         # Build server only
make cli            # Build ce CLI only
make test           # Run all tests with -race
make test-coverage  # Tests + HTML coverage report
make lint           # go vet
make fmt            # gofmt
make clean          # Remove build artifacts
```

Stack lifecycle:
```bash
make install        # Install toolchain dependencies (first time only)
make up             # Docker Compose — full stack containerized; server at localhost:9090
make dev            # Local dev — Postgres + sidecars via Docker, Go server at localhost:8080
make restart-clean  # Wipe database and restart everything fresh
make down           # Stop stack, keep data
make down-clean     # Stop stack, wipe database
```

Manual local run (without `make dev`):
```bash
docker-compose up -d postgres  # Start Postgres only
export CE_LISTEN_ADDR=":8080"
go run ./cmd/server
# In another terminal, start the Rust sidecar:
cd prove-sidecar && cargo run
```

Toolchain managed by mise (see `mise.toml`): Go 1.26.1.

## Server Configuration (env vars)

| Variable | Default | Description |
|----------|---------|-------------|
| CE_LISTEN_ADDR | :8080 | HTTP listen address |
| CE_LOG_FORMAT | json | json or text |
| CE_LOG_LEVEL | info | debug, info, warn, error |
| CE_DATABASE_URL | — | Postgres connection string (pgx format) |
| CE_PROVER_ENABLED | false | Enable the Rust prove-sidecar |
| CE_PROVER_URL | http://localhost:8082 | Rust prove-sidecar base URL |
| CE_GRAPH_BACKEND | oxigraph | oxigraph or memory (deprecated) |
| CE_OXIGRAPH_URL | http://localhost:7878 | Oxigraph SPARQL endpoint |
| CE_EMBEDDING_ENABLED | false | Enable vector embeddings |
| CE_EMBEDDING_URL | http://localhost:8081 | Embed sidecar URL |
| CE_SEARCH_MODE | bm25 | Search mode: bm25, vector, hybrid |

## Project Structure

```
cmd/server/main.go             — Server entry point (seeds graph, starts HTTP)
cmd/server/mcp.go              — MCP stdio mode (tool registration)
cmd/cli/main.go                — CLI entry point
internal/config/               — Server config (env vars via viper)
internal/models/               — Pure data types: concepts, edges, actions, responses
internal/graph/                — Graph operations, search, SPARQL client, hydration, RDF
internal/store/                — Persistence layer (Store interface, PostgresStore, migrations)
internal/proof/                — Proof checker (structural validation), proof types
internal/prover/               — HTTP client to prove-sidecar
internal/query/                — SPARQL query client
internal/codefacts/            — tree-sitter code analysis (function/call extraction)
internal/embedding/            — HTTP sidecar client (embedding service pattern)
internal/api/                  — HTTP handlers, router, response helpers, serializers
internal/ontology/             — LLM concept extraction, curation
internal/connector/            — External source connectors (GDrive, local filesystem)
internal/ingest/               — Ingestion pipeline (clustering, domain labeling, facts)
internal/version/              — Build-time version info
cli/                           — Cobra commands (prove, query, rules), HTTP client, output
prove-sidecar/                 — Rust sidecar (Oxigraph + Nemo). See prove-sidecar/CLAUDE.md
docs/architecture.md           — System architecture reference
docs/proof-architecture.md     — Proof subsystem architecture
docs/proof-schema.md           — Proof object JSON schema reference
```

## Key Patterns

**Graph/API boundary:** Graph methods deal in `models.*` types and return pure data. API handlers deal in HTTP. No HTTP in `graph/`. No graph traversal in `api/` — handlers call graph methods and serialize results.

**Store interface:** `internal/store/store.go` defines the persistence interface. `PostgresStore` is the production implementation; `FakeStore` is the test double. Follow this pattern for new persistence — don't embed SQL in handlers.

**Sidecar client pattern:** `internal/embedding/http.go` is the canonical example for HTTP sidecar clients. The prove sidecar client follows the same pattern: configurable URL, timeout, structured JSON in/out.

**Thread safety:** In-memory graph uses `sync.RWMutex`. Reads take read locks. Writes take write locks.

**Consumer filtering:** A composable filter layer sits between graph traversal and HTTP serialization. Filters properties, actions, and links based on consumer role.

**Content negotiation:** Accept header or `?format=` query param selects JSON+LD (default) or Markdown serialization.

**Testing:** stdlib `testing`, `net/http/httptest`. Seed a test graph or use FakeStore in test setup. Integration tests require Postgres (docker-compose.yml).

## Domain Model

### Nodes
- **Concept** — business metric or data product (Customer Churn Rate, MRR, etc.)
- **Domain** — organizational grouping (Revenue Operations)
- **Person** — owner/steward (Jane Torres, Marcus Webb)

### Edges
- Typed, directed edges with `directionAffinity` (segments, operational, related, etc.)
- Edge metadata: weight, properties specific to edge type

### Actions
- Terminal nodes attached to concepts
- Kinds: query, navigate, export, mutate
- Parameter schemas for each action

### Consumer Profiles
- **engineer** — sees all properties including technical detail, all actions
- **analyst** — sees business-level properties, analytical actions only

## API Endpoints

### GET /api/v1/search — Enriched entity search

Returns entities with their type, evidence, source documents, and related neighbors. This is the "home page" endpoint — one call gives an agent enough context to nearly answer a question.

| Param | Default | Description |
|-------|---------|-------------|
| `q` | (required) | Search query — matches entity name and definition (ILIKE) |
| `limit` | 50 | Max results returned |
| `types` | (all) | Comma-separated node type filter. Use `Entity` to get only entities (recommended). Omit for all types. |
| `project_id` | (all) | Scope to a project |

**Response per Entity result:**
- `slug`, `name`, `type`, `definition`, `properties` — the entity itself (includes `columns`, `tables`, `formula`, `aliases`, `thresholds` in properties)
- `entityType` — `{slug, name, definition}` of the EntityType (via isA edge)
- `evidence[]` — `{slug, content, sourceFile, documentSlug, documentPath}` for each Evidence node (via hasEvidence → evidenceFrom → Document)
- `related[]` — `{slug, name, definition, edgeType, direction}` for each neighbor (via custom edges, both outgoing and incoming)

Non-Entity results (EntityType, Evidence, Document) are returned as flat `{slug, name, type, definition, properties}` without enrichment.

```bash
curl "http://localhost:8080/api/v1/search?q=degradation&types=Entity&limit=5"
```

### GET /api/v1/traverse — Graph traversal (BFS)

Walks the graph from a starting node, following semantic edges. Skips structural edges (hasEvidence, evidenceFrom) so the traversal stays in the semantic layer (Entity → Entity, Entity → EntityType).

| Param | Default | Description |
|-------|---------|-------------|
| `slug` | (required) | Starting node slug |
| `depth` | 2 | Max hops (capped at 5) |
| `edge_types` | (all semantic) | Comma-separated edge type filter (e.g. `relatedTo,computedFrom`). Omit to follow all non-structural edges. |

**Response:**
- `root` — starting slug
- `depth` — max depth used
- `nodes[]` — `{slug, type, properties, depth}` for each visited node (depth = hops from root)
- `edges[]` — `{fromSlug, toSlug, type, properties}` for each traversed edge (properties may include LLM-generated `reason`)

```bash
curl "http://localhost:8080/api/v1/traverse?slug=busbar-corrosion&depth=2"
curl "http://localhost:8080/api/v1/traverse?slug=busbar-corrosion&depth=1&edge_types=associatedWith,influences"
```

### POST /api/v1/publish
Mutate the graph. Body: operations array with add-node, add-edge, remove-edge, add-action, remove-action.

### GET /healthz
Health check.

## Proof Subsystem

The proof subsystem is a new addition. See `docs/proof-architecture.md` for the full design.

**CLI commands:**
- `ce prove` — Given facts and rules, prove a goal atom. Returns verified derivation or "cannot prove."
- `ce query` — SPARQL against Oxigraph. Fact retrieval without proofs.
- `ce list rules` — Discover available rule sets.
- `ce describe --rules <name>` — Show predicates, base fact requirements, and examples for a rule set.
- `ce explain --proof <id>` — Fetch a cached proof object from Postgres and render it.

**Proof objects:** Content-addressed JSONB blobs stored in Postgres. Schema in `docs/proof-schema.md`.

**Rule sets:** Datalog rules stored in Postgres (name, description, version, rules text). Loaded on demand by the sidecar.

## TDD

TDD agents are configured. Invoke `tdd-red` -> `tdd-green` -> `tdd-refactor` for a cycle.
Pass `--auto` to RED for autonomous test generation (default is assisted mode).

- Toolchain: Go 1.26.1, stdlib `testing`, `net/http/httptest`
- Graph: `scripts/tdd-test-map.sh` generates `test-map.json`
- Memory: `.claude/agent-memory/tdd/MEMORY.md`
- Guards: RED can only edit test files, GREEN/REFACTOR can only edit implementation files (enforced by hooks)
- Hooks: post-edit formatting/linting, stop-gate test verification
- Mutation testing: `gremlins unleash ./path/to/package/`
