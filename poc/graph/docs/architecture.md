# Context Engine System Architecture

Reference document for the full Context Engine system as of the `prove/things` branch.

## Overview

The Context Engine is a semantic context engine that serves enterprise knowledge to AI agents and humans. It maintains a knowledge graph of business concepts, their relationships, and executable affordances. Extended with formal verification (proof system), production-grade search, and code analysis.

## Stack

```
┌─────────────────────────────────────────────────────────────────────┐
│                         Clients                                      │
│   ce CLI (cobra)  ·  Glaze UI (React/Vite)  ·  MCP stdio mode      │
└───────────────┬──────────────────┬──────────────────────────────────┘
                │ HTTP              │ stdio (MCP)
                ▼                  ▼
┌─────────────────────────────────────────────────────────────────────┐
│                    Go Server (:8080)                                  │
│                                                                      │
│  chi router  ·  REST API  ·  MCP tool server                         │
│  Graph (in-process)  ·  Store interface  ·  Prover/Querier clients   │
└──┬──────────┬──────────┬──────────┬─────────────────────────────────┘
   │          │          │          │
   ▼          ▼          ▼          ▼
┌────────┐ ┌────────┐ ┌──────────────────┐ ┌──────────────────┐
│Postgres│ │Oxigraph│ │ Rust Sidecar     │ │ Embed Sidecar    │
│  :5432 │ │  :7878 │ │  (prove-sidecar) │ │  :8081           │
│        │ │        │ │                  │ │                  │
│pgvector│ │SPARQL  │ │ Nemo (Datalog)   │ │ Sentence         │
│tsvector│ │1.1     │ │ Oxigraph (embed) │ │ Transformers     │
│JSONB   │ │        │ │ :8082            │ │                  │
└────────┘ └────────┘ └──────────────────┘ └──────────────────┘
```

All services orchestrated via `docker-compose.yml`. The Go server connects to all four backends.

## Persistence Layer

### Postgres (primary store)

All graph mutations write through the `Store` interface (`internal/store/store.go`) backed by `PostgresStore` (pgx). 55 context-aware methods covering:

| Category | Methods |
|----------|---------|
| Nodes | PutNode, GetNode, ListNodes, RemoveNode |
| Edges | PutEdge, EdgesFrom, EdgesTo, ListAllEdges, RemoveEdge |
| Actions | PutAction, ActionsFor, ListAllActions, RemoveAction |
| Text search | SearchByText (BM25 via tsvector) |
| Vectors | PutEmbedding, GetEmbedding, LoadAllEmbeddings, SearchByVector, FindSimilarPairs, FindNearestForSlugs |
| Projects | PutProject, GetProject, ListProjects, DeleteProject |
| Settings | GetSetting, PutSetting |
| Curation | EnqueueCuration, GetCurationEntry, ListCurationQueue, UpdateCurationStatus, PurgeCurationForSlugs |
| Rule sets | PutRuleSet, GetRuleSet, ListRuleSets, DeleteRuleSet |

Schema: 13 migrations in `internal/store/migrations/`.

Key Postgres features used:
- **pgvector** — HNSW index for vector similarity search (384-dim embeddings)
- **tsvector** — Generated column + GIN index for BM25 full-text search
- **JSONB** — Node properties, proof objects, rule predicate metadata

### Oxigraph (SPARQL store)

Oxigraph provides the RDF/SPARQL layer. Used for:
- Graph queries via SPARQL SELECT
- Resolve/search reads (when `GRAPH_BACKEND=oxigraph`, the default)
- SPARQL Update for external graph mutations

The Go server hydrates Oxigraph from Postgres on startup (`internal/graph/hydrate.go`). Nodes and edges are serialized to N-Triples (`internal/graph/rdf.go`) and loaded via SPARQL INSERT.

SPARQL client: `internal/graph/sparql.go` wraps the Oxigraph HTTP API.

### Data Flow: Write Path

```
API request (publish/curate)
  → Graph.AddNode / Graph.AddEdge
    → Store.PutNode / Store.PutEdge (Postgres)
    → SparqlClient.Insert (Oxigraph, if backend=oxigraph)
  → Response
```

Both stores are updated synchronously. Postgres is the source of truth; Oxigraph is rebuilt from Postgres if they diverge.

## Search

Three search modes, selectable per-request via `Graph.SearchMode`:

| Mode | Implementation | When to use |
|------|---------------|-------------|
| **bm25** | Postgres tsvector candidates → Go-side BM25 re-ranking | Default. Good for keyword queries. |
| **vector** | pgvector cosine similarity via HNSW index | Semantic similarity. Requires embeddings. |
| **hybrid** | Weighted combination of BM25 + vector scores | Best quality. Requires embeddings. |

BM25 re-ranking is implemented in Go (`internal/graph/bm25_store_test.go` has the algorithm). Postgres tsvector narrows candidates, Go computes per-field BM25 scores (name, definition, domain).

Vector search uses `internal/graph/vector_store_search.go` with the Store's pgvector methods.

## Proof System

See `docs/proof-architecture.md` for the full proof subsystem design.

**Delivered in PoC:**
- Rust sidecar (`prove-sidecar/`): Nemo Datalog reasoning + proof tree extraction, SPARQL query passthrough
- Go proof checker (`internal/proof/checker.go`): structural validation of proof trees
- CLI: `ce prove`, `ce query`, `ce list rules`, `ce describe --rules <name>`
- API: `POST /api/v1/prove`, `POST /api/v1/query`, `GET /api/v1/rules`
- Postgres rule store: named, versioned Datalog rule sets

## Code Analysis

tree-sitter based parser (`internal/codefacts/`) extracts:
- **Function declarations** — name, receiver, package, exported flag, line range
- **Call edges** — caller → callee with source locations

Feeds into the proof system as ground facts for code reasoning. Implemented in `parse.go` (228 lines) with comprehensive tests.

## API Surface

### Core Endpoints
| Method | Path | Description |
|--------|------|-------------|
| GET | `/healthz` | Health check (node counts) |
| GET | `/api/v1/concepts/{slug}` | Resolve a concept |
| GET | `/api/v1/concepts/{slug}/search` | Search from a concept |
| POST | `/api/v1/concepts/{slug}/execute` | Get execution plan |
| POST | `/api/v1/publish` | Mutate the graph |
| GET | `/api/v1/search` | Global search |
| GET | `/api/v1/graph` | Full graph dump |

### Proof Endpoints
| Method | Path | Description |
|--------|------|-------------|
| POST | `/api/v1/prove` | Datalog proof via sidecar |
| POST | `/api/v1/query` | SPARQL query via sidecar |
| GET | `/api/v1/rules` | List rule sets |
| GET | `/api/v1/rules/{name}` | Get rule set detail |

### Knowledge Management
| Method | Path | Description |
|--------|------|-------------|
| POST | `/api/v1/curate` | Extract concepts from text |
| POST | `/api/v1/extract-concepts` | Pipeline extraction (cluster + LLM) |
| POST | `/api/v1/harvest` | Extract facts for a concept |
| POST | `/api/v1/enrich-concepts` | LLM-generated definitions |
| POST | `/api/v1/discover-relations` | Discover edges between concepts |
| POST | `/api/v1/embed` | Generate embeddings |

### Curation
| Method | Path | Description |
|--------|------|-------------|
| GET | `/api/v1/curation` | List curation queue |
| POST | `/api/v1/curation` | Propose curation entry |
| POST | `/api/v1/curation/{id}/accept` | Accept entry |
| POST | `/api/v1/curation/{id}/dismiss` | Dismiss entry |
| POST | `/api/v1/curation/bulk-accept` | Bulk accept |

### Projects & Settings
| Method | Path | Description |
|--------|------|-------------|
| GET | `/api/v1/projects` | List projects |
| POST | `/api/v1/projects` | Create project |
| GET | `/api/v1/settings` | Get all settings |
| PUT | `/api/v1/settings/{key}` | Update setting |

### Connectors
| Method | Path | Description |
|--------|------|-------------|
| GET | `/api/v1/connectors` | List connectors |
| POST | `/api/v1/connectors/{c}/search` | Search connector |
| POST | `/api/v1/connectors/{c}/crawl` | Start crawl |
| GET | `/api/v1/connectors/{c}/crawl` | Crawl progress |

## Configuration

All via environment variables (viper):

| Variable | Default | Description |
|----------|---------|-------------|
| `CE_LISTEN_ADDR` | `:8080` | HTTP listen address |
| `CE_DATABASE_URL` | — | Postgres connection string |
| `CE_GRAPH_BACKEND` | `oxigraph` | `oxigraph` or `memory` (deprecated) |
| `CE_OXIGRAPH_URL` | `http://localhost:7878` | Oxigraph SPARQL endpoint |
| `CE_PROVER_ENABLED` | `false` | Enable Rust prove-sidecar |
| `CE_PROVER_URL` | `http://localhost:8082` | Prove-sidecar base URL |
| `CE_EMBEDDING_ENABLED` | `false` | Enable vector embeddings |
| `CE_EMBEDDING_URL` | `http://localhost:8081` | Embed sidecar URL |
| `CE_SEARCH_MODE` | `hybrid` | Search mode: bm25, vector, hybrid, substring |
| `CE_PROJECT_ID` | — | Active project scope (name or ID) |
| `CE_CURATION_ENABLED` | `false` | Enable curation queue (routes publishes to review) |
| `CE_RELATION_THRESHOLD` | `0.75` | Cosine similarity threshold for relation discovery |
| `CE_EMBED_BATCH_SIZE` | `80` | Texts per embedding request |
| `CE_EMBED_MAX_PARALLEL` | `4` | Concurrent embedding requests |
| `CE_ENHANCE_RESOLVE` | `false` | Enable link-enhanced retrieval by default |

## Package Structure

```
cmd/server/         — Server entry point + MCP mode
cmd/cli/            — CLI entry point
cli/                — Cobra commands (prove, query, rules, root)
internal/
  api/              — HTTP handlers, router, middleware
  config/           — Server config (viper)
  models/           — Pure data types
  graph/            — Graph operations, search, SPARQL, hydration, RDF
  store/            — Postgres store (pgx), migrations, fake store
  proof/            — Proof checker, proof types
  prover/           — HTTP client to prove-sidecar
  query/            — SPARQL query client
  codefacts/        — tree-sitter code analysis
  ontology/         — LLM concept extraction, curation
  embedding/        — HTTP embedding client
  connector/        — External source connectors (GDrive, local)
  ingest/           — Ingestion pipeline (clustering, domain labeling, facts)
  version/          — Build-time version info
prove-sidecar/      — Rust binary (Oxigraph + Nemo)
docs/               — Architecture docs
```

## Key Design Decisions

1. **No cgo.** Go ↔ Rust boundary is HTTP, not FFI. Clean process boundary, independent deployment.
2. **Postgres is source of truth.** Oxigraph is derived/hydrated. If they diverge, rebuild Oxigraph from Postgres.
3. **Store interface for testability.** `FakeStore` enables fast unit tests without Postgres.
4. **Proof objects are immutable.** Content-addressed by sha256. Verification is a separate judgment on evidence.
5. **Search is pluggable.** BM25/vector/hybrid via config, not code changes. All backed by Postgres features.
6. **MCP and HTTP coexist.** Same Graph + Store, different transport. MCP for Claude Code integration, HTTP for UI/CLI.
