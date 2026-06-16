# Proof System Planning Context

Captured 2026-04-13 from first planning session. Use as input for the revised brief.

## Direction Change

The original brief (proof-brief.md) prioritizes proving the entire knowledge graph via batch materialization. **The revised direction**: build a tool that an LLM can invoke to get proof-carrying answers on demand. The focus is on the tool interface, not the graph-wide proof pipeline.

## Decisions Made

1. **Relationship to Context Engine**: This extends the context engine, not a separate project. Oxigraph replaces the in-memory graph for RDF storage. Existing Postgres stays for non-graph data (proof objects, embeddings, rules, metadata).

2. **Postgres is already integrated**: pgx pool, pgvector, Store interface with PostgresStore + FakeStore. Tables: nodes, edges, actions, vectors. No data migration needed — nothing runs in production.

3. **Scope**: File beads for everything including code analysis. Spike the Rust sidecar first. First bead should update CLAUDE.md and README for target state.

4. **Build everything**: Go CLI, Rust sidecar, Postgres schema — all built by us.

5. **API migration**: Include beads for migrating existing resolve/execute/publish code paths to Oxigraph/SPARQL (no data migration).

6. **Execution philosophy**: Prioritize vertical, testable slices. The sooner a series of beads reaches end-to-end testability, the better.

## Current Codebase State

### Already exists:
- In-memory knowledge graph (`internal/graph/graph.go`, 1013 lines) with sync.RWMutex
- Postgres persistence via pgx (`internal/store/postgres.go`, 289 lines)
- Store interface (`internal/store/store.go`) — PutNode/GetNode/ListNodes, PutEdge/EdgesFrom/EdgesTo, PutAction/ActionsFor, PutEmbedding/GetEmbedding/SearchByVector
- HTTP API via chi (`internal/api/`) — resolve, search, execute, publish, discover-relations, ontology/build
- Embedding sidecar pattern (`internal/embedding/http.go`) — HTTP client, configurable URL
- CLI via cobra (`cli/`) — root, config, client, output formatting (markdown/table/json)
- MCP stdio mode (`cmd/server/mcp.go`)
- Models: Node (Concept/Domain/Person), Edge (typed, direction affinity), Action, response types (SIREN-inspired JSON+LD)
- Consumer role filtering (engineer/analyst)
- Content negotiation (JSON+LD, Markdown)
- Search: BM25, embedding, hybrid (RRF), substring
- Ontology building (`internal/ontology/`) — column grouping, LLM-based relationship proposal

### Go dependencies (go.mod):
- chi/v5, cobra, viper, pgx/v5, pgvector-go, uuid, yaml.v3

### Key patterns to follow:
- `internal/embedding/http.go` — HTTP sidecar client pattern
- `internal/store/store.go` — persistence interface pattern
- `cli/root.go` — CLI command registration
- `cmd/server/mcp.go` — MCP tool registration

## Brief Analysis: What's Sound

- Technology selection is thorough (Nemo for proof tracing, Oxigraph for RDF-star, Go proof checker)
- Proof object schema is well-designed (type-discriminated fact/derivation, content-addressed, graphState anchoring, flat assumptions list)
- Three-tier proof metadata (RDF-star inline, named graph partitioning, Postgres JSONB) is sound
- Separation of proof objects from verification responses is clean
- Code analysis subsystem (tree-sitter + native Go graph algorithms) is self-contained

## Brief Analysis: Concerns

- **PoC scope is very large**: Rust sidecar + Go proof checker + SPARQL integration + tree-sitter + Postgres proof store + new CLI — too many moving parts for a first slice
- **Nemo trace internals are a yellow flag**: Not a stable public API. The sidecar needs to walk Rust internals. Brief acknowledges this.
- **Batch materialization focus vs. on-demand tool**: The brief describes `ctx materialize` as the primary flow (batch). The revised direction needs an on-demand, per-question proof flow that an LLM invokes.
- **`ctx code` is orthogonal**: Standalone tree-sitter analysis doesn't touch the proof pipeline (until Phase 3 Path B).

## What the Revised Brief Should Address

1. **LLM tool interface first**: What does the LLM invoke? What goes in, what comes out? MCP tool? CLI? HTTP endpoint?
2. **On-demand vs batch**: Proof for a single question/derivation, not full graph materialization.
3. **Thin vertical slice**: What's the absolute minimum for "LLM asks a question, gets a proof-carrying answer"?
4. **Sidecar risk mitigation**: Can we mock/fake the sidecar to build the Go tool interface first?

## Beads State

No beads have been filed yet. The beads system is initialized but empty (`bd stats` shows 0 open/in-progress/closed).
