# Embedding Service for Context Engine

## Context

The context engine is an in-memory Go knowledge graph serving business concepts to AI agents. It currently has BM25 keyword search and no persistence layer. We need to add semantic search (embeddings), hybrid retrieval, cross-domain relation discovery, and unstructured data ingestion. This evolves the PoC from keyword-only to a full semantic context engine.

**Key decisions made:**
- Python sidecar (fastembed) for Arctic Embed inference
- pgvector (Postgres) for persistent vector + concept storage
- Both API endpoint + directory scan for markdown ingestion

---

## Architecture Overview

```
┌─────────────────────────────────────────────┐
│  Go Server (context engine)                  │
│                                             │
│  ┌──────────┐  ┌────────────┐  ┌─────────┐ │
│  │ API      │  │ Graph      │  │ Config  │ │
│  │ handlers │──│ (in-memory)│  │ (viper) │ │
│  └────┬─────┘  └─────┬──────┘  └─────────┘ │
│       │              │                       │
│  ┌────┴──────────────┴──────┐               │
│  │  store (pgvector/postgres)│               │
│  └────────────┬─────────────┘               │
│               │ SQL                          │
└───────────────┼─────────────────────────────┘
                │
    ┌───────────┴───────────┐
    │  PostgreSQL + pgvector │
    └───────────────────────┘

┌──────────────────────┐
│  Python Sidecar      │  ← HTTP :8081
│  FastAPI + fastembed  │
│  POST /embed          │
│  snowflake-arctic-    │
│  embed-m-v2.0         │
└──────────────────────┘
```

---

## Phase 1: Python Embedding Sidecar

Create `sidecar/` directory with a minimal FastAPI service.

**New files:**
- `sidecar/embed_service.py` — FastAPI app, loads `snowflake/snowflake-arctic-embed-m-v2.0` via fastembed, `POST /embed` accepts `{"texts": [...]}` returns `{"embeddings": [...], "dimension": 768}`
- `sidecar/requirements.txt` — `fastembed`, `fastapi`, `uvicorn`
- `sidecar/Dockerfile` — containerized for easy startup

**Go client:**
- `internal/embedding/embedder.go` — `Embedder` interface: `Embed(ctx, texts) -> ([][]float32, error)`, `Dimension() int`
- `internal/embedding/noop.go` — `NoopEmbedder` for when embeddings disabled
- `internal/embedding/http.go` — `HTTPEmbedder` calls sidecar `POST /embed`

---

## Phase 2: Postgres + pgvector Persistence

Add Postgres as the persistence layer for both concepts and vectors.

**New files:**
- `internal/store/store.go` — `Store` interface: CRUD for nodes, edges, actions, vectors, chunks
- `internal/store/postgres.go` — pgvector implementation using `pgx`
- `internal/store/migrations/001_initial.sql`:
  ```sql
  CREATE EXTENSION IF NOT EXISTS vector;
  
  CREATE TABLE nodes (
    slug TEXT PRIMARY KEY,
    type TEXT NOT NULL,
    properties JSONB NOT NULL DEFAULT '{}'
  );
  
  CREATE TABLE edges (
    id SERIAL PRIMARY KEY,
    from_slug TEXT NOT NULL REFERENCES nodes(slug),
    to_slug TEXT NOT NULL REFERENCES nodes(slug),
    type TEXT NOT NULL,
    direction_affinity TEXT,
    properties JSONB DEFAULT '{}'
  );
  
  CREATE TABLE actions (
    id SERIAL PRIMARY KEY,
    concept_slug TEXT NOT NULL REFERENCES nodes(slug),
    name TEXT NOT NULL,
    title TEXT,
    kind TEXT,
    target TEXT,
    visibility TEXT[],
    fields JSONB DEFAULT '[]'
  );
  
  CREATE TABLE embeddings (
    slug TEXT NOT NULL,
    chunk_index INT NOT NULL DEFAULT 0,  -- 0 = concept itself, >0 = md chunks
    source TEXT NOT NULL DEFAULT 'concept', -- 'concept' or 'markdown'
    text TEXT NOT NULL,
    embedding vector(768),
    PRIMARY KEY (slug, chunk_index)
  );
  ```
- `docker-compose.yml` at repo root — Postgres 16 + pgvector, Python sidecar

**Modified files:**
- `internal/config/config.go` — add `DatabaseURL`, `EmbeddingEnabled`, `EmbeddingURL`, `MarkdownDir`, `SearchMode` (now supports "hybrid")
- `cmd/server/main.go` — wire up store + embedder, seed from DB or fallback to in-memory

**Graph stays in-memory as a read cache.** On startup: load from Postgres into the graph. Writes go to both Postgres and the in-memory graph.

---

## Phase 3: Embedding-Based Ingestion (Capability i)

When a concept is added (via Seed or Publish), embed its semantic text and persist the vector.

**Ingestion flow:**
1. Concept arrives via `AddNode` or `handlePublish`
2. If `EmbeddingEnabled`: construct text = `"{name}. {definition}"`
3. Call `embedder.Embed(ctx, []string{text})` → `[]float32`
4. Store in `embeddings` table: `(slug, 0, 'concept', text, vector)`
5. Also cache in graph's in-memory vector map for fast search

**Modified files:**
- `internal/graph/graph.go` — add `Embedder` and `VectorCache map[string][]float32` fields, `EmbedNode()` method
- `internal/graph/seed.go` — call `EmbedNode()` after each concept is added
- `internal/api/handlers.go` — `handlePublish` add-node triggers embedding

**Toggle:** `CE_EMBEDDING_ENABLED=false` skips all embedding. NoopEmbedder is injected.

---

## Phase 4: Hybrid Search (Capability ii)

Search supports: `bm25`, `embedding`, `hybrid` (toggleable via config + per-request override).

**New file:**
- `internal/graph/hybrid_search.go`:
  - `searchEmbedding()` — embed query, cosine similarity against pgvector (or in-memory cache), return ranked results
  - `fuseRRF()` — Reciprocal Rank Fusion (k=60) to combine BM25 + embedding ranked lists

**Modified files:**
- `internal/graph/graph.go` — `Search()` dispatches based on mode
- `internal/api/handlers.go` — `handleSearch` gains `?mode=bm25|embedding|hybrid` query param
- `internal/config/config.go` — `SearchMode` default becomes `"hybrid"` when embeddings enabled

**RRF fusion logic:**
```
for each ranking list:
  for rank, result in list:
    fused_score[result.slug] += 1.0 / (60 + rank + 1)
sort by fused_score descending
```

---

## Phase 5: Link-Enhanced Retrieval (Capability iii)

When serving a concept, optionally include linked concept context to give richer responses.

**Modified files:**
- `internal/graph/graph.go` — add `ResolveEnhanced(slug, direction)`:
  1. Resolve normally
  2. Gather all edges from/to this concept
  3. For each linked concept, include `{slug, name, definition, relation}` in `relatedContext` property
- `internal/api/handlers.go` — `handleResolve` gains `?enhance=true` query param, calls `ResolveEnhanced`

**Also enhances search:** When building BM25 document text, optionally append linked concept names to boost relevance for related terms.

---

## Phase 6: Cross-Domain Relation Discovery (Capability iv)

Discover semantically similar concepts that aren't yet linked, within and across domains.

**New file:**
- `internal/graph/relation_discovery.go`:
  ```go
  func (g *Graph) DiscoverRelations(threshold float64) []ProposedEdge
  ```
  - Get all concept embeddings
  - For each pair: compute cosine similarity
  - If similarity > threshold AND no existing edge → propose `"semanticallySimilar"` edge
  - Store similarity score in edge properties

**New API endpoint:**
- `POST /api/v1/discover-relations` — body: `{"threshold": 0.75, "auto_apply": false}`
- Returns proposed edges; if `auto_apply=true`, also persists them

**Config:** `CE_RELATION_THRESHOLD=0.75`

---

## Phase 7: Markdown Ingestion (Capability v)

Enrich concepts with unstructured .md content. This is a **different ingestion path** than structured concept ingestion because:
- Content needs chunking (concepts are already structured units)
- Chunks need to be associated back to a parent concept
- Multiple chunks per concept, each independently embedded and searchable

**New files:**
- `internal/markdown/parser.go` — parse YAML frontmatter (`concept: slug`), chunk body by paragraphs (~512 tokens)
- `internal/markdown/enricher.go` — associate chunks with concepts, embed each chunk, store in `embeddings` table with `chunk_index > 0`

**API endpoint:**
- `POST /api/v1/ingest-markdown` — accepts multipart `.md` file upload or `{"path": "..."}` for local files

**Startup scan:**
- `CE_MARKDOWN_DIR=/path/to/docs` — on startup, scan directory for `.md` files, ingest all

**Search integration:** Embedding search queries both concept embeddings (chunk_index=0) and markdown chunk embeddings (chunk_index>0). Results aggregate by concept slug.

**Answer to "do we need another method?":** Yes — markdown ingestion requires chunking, frontmatter parsing, and multi-vector-per-concept storage. It's a distinct pipeline from structured concept ingestion, but shares the same embedding service and vector store.

---

## Config Summary

| Variable | Default | Description |
|---|---|---|
| `CE_DATABASE_URL` | (required) | Postgres connection string |
| `CE_EMBEDDING_ENABLED` | `false` | Master toggle for all embedding features |
| `CE_EMBEDDING_URL` | `http://localhost:8081` | Python sidecar URL |
| `CE_SEARCH_MODE` | `bm25` | `bm25` / `embedding` / `hybrid` / `substring` |
| `CE_MARKDOWN_DIR` | (empty) | Directory to scan for .md files on startup |
| `CE_RELATION_THRESHOLD` | `0.75` | Cosine similarity threshold for relation discovery |
| `CE_ENHANCE_RESOLVE` | `false` | Enable link-enhanced retrieval by default |

---

## Implementation Order

1. **Phase 1** — Python sidecar + Go Embedder interface
2. **Phase 2** — Postgres + pgvector + docker-compose
3. **Phase 3** — Embedding on ingest (wires 1+2 together)
4. **Phase 4** — Hybrid search (BM25 + embedding + RRF)
5. **Phase 5** — Link-enhanced retrieval
6. **Phase 6** — Cross-domain relation discovery
7. **Phase 7** — Markdown ingestion

## TDD Agent Workflow Per Phase

Each phase follows the RED → GREEN → REFACTOR cycle using the existing TDD agents in `.claude/agents/`.

**Testing strategy:** Use **interface fakes** for Postgres and the embedding sidecar. This keeps tests fast, in-process, and avoids testcontainers. Integration tests against real services run separately via `docker-compose up` + manual smoke tests.

### Phase 1: Embedder Interface + Python Sidecar

**RED** (`tdd-red`):
- Tests for `Embedder` interface contract (dimension, batch embed, empty input)
- Tests for `NoopEmbedder` (returns nil/zero, no errors)
- Tests for `HTTPEmbedder` using `httptest.NewServer` as a fake sidecar
- Tests for error cases: sidecar down, malformed response, timeout

**GREEN** (`tdd-green`):
- Implement `embedder.go`, `noop.go`, `http.go`

**REFACTOR** (`tdd-refactor`):
- Clean up HTTP client code, extract constants

**Python sidecar** (`sidecar/`): built outside TDD agents (not Go code). Verified manually with `curl`.

### Phase 2: Postgres Store

**RED**:
- Tests for `Store` interface using an in-memory fake (`internal/store/fake.go`)
- CRUD tests: AddNode/GetNode, AddEdge/EdgesFrom, AddAction/ActionsFor
- Vector operations: PutEmbedding, SearchByVector (cosine similarity)
- Migration correctness (validate schema expectations)

**GREEN**:
- Implement `store.go` (interface), `fake.go` (in-memory impl for tests), `postgres.go` (real impl)

**REFACTOR**:
- Normalize store interface, naming consistency

**Note:** `postgres.go` gets integration-tested manually against `docker-compose up` Postgres, not via TDD agents.

### Phase 3: Embedding on Ingest

**RED**:
- Tests for `Graph.EmbedNode()` with a fake embedder
- Tests that `AddNode` triggers embedding when embedder is set
- Tests that embedding is skipped when `NoopEmbedder` is injected
- Tests that publish add-node operation triggers embedding

**GREEN**:
- Wire embedder into Graph, implement `EmbedNode()`, modify seed/publish paths

**REFACTOR**:
- Extract embedding text construction, clean up graph field initialization

### Phase 4: Hybrid Search

**RED**:
- Tests for `searchEmbedding()` with pre-populated vector cache
- Tests for `fuseRRF()` with known ranked lists → verify fusion order
- Tests for search mode dispatch: bm25-only, embedding-only, hybrid
- Tests for `?mode=` query param override in handler

**GREEN**:
- Implement `hybrid_search.go`, extend `Search()` dispatch, update handler

**REFACTOR**:
- Unify score types across BM25 and embedding results

### Phase 5: Link-Enhanced Retrieval

**RED**:
- Tests for `ResolveEnhanced()`: verify `relatedContext` includes linked concepts
- Tests for bidirectional edge traversal (from + to)
- Tests for `?enhance=true` handler param
- Tests that non-enhanced resolve is unchanged

**GREEN**:
- Implement `ResolveEnhanced()`, add handler param

**REFACTOR**:
- DRY up edge traversal between Resolve and ResolveEnhanced

### Phase 6: Cross-Domain Relation Discovery

**RED**:
- Tests for `DiscoverRelations()`: two similar unlinked concepts → proposed edge
- Tests for threshold filtering (below threshold → no proposal)
- Tests that already-linked concepts are excluded
- Tests for `POST /api/v1/discover-relations` handler
- Tests for `auto_apply=true` persisting edges

**GREEN**:
- Implement `relation_discovery.go`, add API endpoint

**REFACTOR**:
- Extract cosine similarity to shared utility (reused by vector store)

### Phase 7: Markdown Ingestion

**RED**:
- Tests for frontmatter parsing (`concept: slug` extraction)
- Tests for chunking (paragraph splitting, size limits)
- Tests for chunk embedding + storage (via fake embedder + fake store)
- Tests for `POST /api/v1/ingest-markdown` handler
- Tests for directory scan (using a temp dir with test .md files)

**GREEN**:
- Implement `markdown/parser.go`, `markdown/enricher.go`, handler, dir scanner

**REFACTOR**:
- Clean up chunking logic, extract frontmatter parsing

---

## Phase 8: Retrieval Quality Evaluation

The existing eval measures **end-to-end accuracy** (did the agent get the right SQL answer?). We need to also measure **retrieval quality** — is the search returning the right columns?

### 8a. Extend evaluation dataset with ground truth columns

Each problem already has a `sql` field with the correct query. Extract the ground truth columns needed per problem.

**Modified file:** `eval/enterprise_problems.json` — add `required_columns` field:
```json
{
  "id": "p1",
  "problem": "How many active employees who are people managers...",
  "required_columns": [
    "col-hr-events-mgr-flg-a",
    "col-hr-events-hi-pot-flg",
    "col-hr-events-actv-flg"
  ],
  "confusing_columns": [
    "col-hr-events-mgr-flg-b",
    "col-hr-events-pyrl-flg"
  ],
  ...
}
```

- `required_columns`: concept slugs the agent **must** find to answer correctly
- `confusing_columns`: similar-looking columns the agent should **not** use (the traps)

### 8b. New retrieval metrics in eval runner

**Modified file:** `eval/main.go` — add retrieval analysis by parsing the agent trace.

**Metrics to compute per problem:**

1. **MRR (Mean Reciprocal Rank)**: For each required column, what rank did it appear at in search results? MRR = mean of 1/rank across all required columns.
   - Parse search API responses from the trace to extract ranked result lists
   - For each required column, find its rank position in each search call
   - Best rank across all search calls counts (agent may search multiple times)

2. **Recall@K**: What fraction of required columns appeared in the top K search results?
   - Recall@1, Recall@2, Recall@5

3. **Hops to discovery**: How many API calls (searches + resolves) did the agent make before finding each required column?
   - Parse trace chronologically: for each required column, record the API call index where it first appeared

4. **Confusion rate**: Did the agent retrieve or use any confusing columns?
   - Check if confusing columns appeared in the agent's final SQL

5. **Retrieval efficiency**: Total API calls vs minimum needed (= number of required columns)

**New output fields in `AgentResult`:**
```go
type RetrievalMetrics struct {
    MRR              float64            `json:"mrr"`
    RecallAt1        float64            `json:"recall_at_1"`
    RecallAt2        float64            `json:"recall_at_2"`
    RecallAt5        float64            `json:"recall_at_5"`
    HopsPerColumn    map[string]int     `json:"hops_per_column"`    // slug -> api call index
    ConfusedColumns  []string           `json:"confused_columns"`   // confusing cols used in final SQL
    TotalSearchCalls int                `json:"total_search_calls"`
    TotalResolveCalls int              `json:"total_resolve_calls"`
}
```

**New summary fields in `ConditionSummary`:**
```go
AvgMRR       float64 `json:"avg_mrr"`
AvgRecallAt2 float64 `json:"avg_recall_at_2"`
AvgHops      float64 `json:"avg_hops_to_first_relevant"`
ConfusionRate float64 `json:"confusion_rate"`
```

### 8c. Trace parsing for retrieval analysis

Parse the `with_defs` trace to extract:
1. **Search responses**: Find `curl` tool calls to `/search`, then find the corresponding tool result with the JSON response. Extract the ranked slug list.
2. **Resolve calls**: Find `curl` tool calls to `/api/v1/concepts/{slug}`. Record slug and call order.
3. **Final SQL**: Find `sqlite3` tool calls. Extract column references from the SQL.

**Implementation approach:**
```go
func analyzeRetrieval(trace []TraceEvent, requiredCols, confusingCols []string) RetrievalMetrics {
    // 1. Walk trace, extract search results and resolve targets in order
    // 2. For each required column, find best rank across all search results
    // 3. Compute MRR = mean(1/bestRank) for found columns, 0 for unfound
    // 4. Compute Recall@K
    // 5. For each required column, find first API call index where it appeared
    // 6. Check final SQL for confusing column usage
}
```

### 8d. Enhanced summary output

Update the results box to show retrieval quality alongside accuracy:

```
  ┌─────────────────────────────────────────────────────────────┐
  │                        RESULTS                             │
  ├──────────────────┬───────────────────┬──────────────────────┤
  │                  │   No definitions  │  With definitions    │
  ├──────────────────┼───────────────────┼──────────────────────┤
  │ Accuracy         │   14/20  (70%)    │   14/20  (70%)       │
  │ Avg MRR          │        —          │   0.72               │
  │ Avg Recall@2     │        —          │   0.85               │
  │ Avg hops/column  │        —          │   2.3                │
  │ Confusion rate   │        —          │   15%                │
  └─────────────────────────────────────────────────────────────┘
```

### TDD for Phase 8

**RED**:
- Tests for `analyzeRetrieval()` with synthetic traces containing known search results
- Tests for MRR computation (perfect rank, mixed ranks, missing columns)
- Tests for hop counting from ordered trace events
- Tests for confusion detection in SQL

**GREEN**:
- Implement trace parser, metric computation, summary output

---

## Verification

After each phase:
- `docker-compose up` starts Postgres + sidecar
- `make test` passes with race detector
- Manual smoke test via CLI or curl:
  - Phase 3: `curl /api/v1/concepts/customer-churn-rate` shows concept has embedding
  - Phase 4: `curl /search?q=churn&mode=hybrid` returns results with hybrid scores
  - Phase 5: `curl /api/v1/concepts/customer-churn-rate?enhance=true` shows relatedContext
  - Phase 6: `curl -X POST /api/v1/discover-relations` returns proposed edges
  - Phase 7: `curl -X POST /api/v1/ingest-markdown -F file=@doc.md` ingests and chunks
  - Phase 8: `go run eval/main.go` shows MRR, Recall@K, hops alongside accuracy
