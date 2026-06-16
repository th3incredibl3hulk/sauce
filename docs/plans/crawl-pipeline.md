# Crawl Pipeline Plan

## Overview

The crawl pipeline ingests documents from a connector (local files, Google Drive, etc.) and transforms them into a knowledge graph of concepts, facts, and relationships.

## Pipeline Phases

```
Documents ──> Extract ──> Chunk ──> Embed ──> Cluster ──> Label Domains ──> Extract Facts ──> Create Concepts
```

### Phase 1: Extract
- Reads raw documents from the connector (local filesystem, Google Drive, etc.)
- Extracts plain text from markdown, text, and config files
- Each document becomes a `RunInput{Source, Path, Filename, Text}`

### Phase 2: Chunk
- Splits each document into semantic chunks using `ChunkText()`
- Chunks are the atomic units for embedding and clustering
- Long documents produce many chunks; short ones may stay as a single chunk

### Phase 3: Embed
- Batch-embeds all chunks via the embedding sidecar (sentence-transformers/all-MiniLM-L6-v2, 384-dim)
- Batches of 256 chunks at a time
- Embeddings stored in memory for the clustering step

### Phase 4: Cluster (HDBSCAN)
- Groups similar chunks using HDBSCAN via Python sidecar
- `min_cluster_size=2` (lowered from 5 to avoid losing small natural clusters)
- Noise points (HDBSCAN label=-1) are now promoted to singleton clusters instead of being dropped
- Output: cluster labels per chunk, representative chunks per cluster

### Phase 5: Label Domains
- Per-cluster: selects up to 5 representative chunks
- Sends samples to LLM to assign a **broad** topic domain (e.g. "film", "sports", "economics")
- Domain labeling prompt enforces top-level categories to avoid fragmentation like "athletics-career" vs "athletics-performance"
- Temperature=0.0 for deterministic labeling

### Phase 6: Extract Facts
- LLM extracts specific factual claims from representative chunks per cluster
- Structured tool_use output (Anthropic API) for reliable JSON parsing
- Prompt focuses on: dates, numbers, names, awards, statistics, geographic data, cast lists
- Aims for 10-30 facts per text chunk
- Each fact has: subject, statement, fact_type, confidence score

### Phase 7: Create Concepts
- Converts facts into graph operations (add-node, add-edge)
- Creates concept nodes with properties (name, definition, domain)
- Creates sourceDocument edges linking concepts to their source files
- Publishes operations to the in-memory graph

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│  HTTP API                                                    │
│  POST /api/v1/connectors/{name}/crawl                       │
│  GET  /api/v1/connectors/{name}/crawl  (progress)           │
│  DELETE /api/v1/connectors/{name}/crawl (cancel)             │
└────────────────────┬────────────────────────────────────────┘
                     │
                     ▼
┌─────────────────────────────────────────────────────────────┐
│  Orchestrator (internal/connector/crawl.go)                  │
│  - Manages crawl lifecycle (start/cancel/progress)           │
│  - Background goroutine per crawl                            │
│  - Delegates to Connector.Search() then Pipeline.Run()       │
└────────────────────┬────────────────────────────────────────┘
                     │
          ┌──────────┴──────────┐
          ▼                     ▼
┌──────────────────┐  ┌─────────────────────────┐
│  Connector       │  │  Pipeline                │
│  (Search/Fetch)  │  │  (internal/ingest/)      │
│                  │  │                           │
│  - local-files   │  │  Extract → Chunk → Embed │
│  - google-drive  │  │  → Cluster → Label       │
│                  │  │  → Facts → Concepts       │
└──────────────────┘  └──────────┬────────────────┘
                                 │
                    ┌────────────┼────────────────┐
                    ▼            ▼                 ▼
            ┌───────────┐ ┌───────────┐  ┌──────────────┐
            │ Embedding  │ │ Clustering│  │ LLM APIs     │
            │ Sidecar    │ │ Sidecar   │  │ (Anthropic)  │
            │ :8081      │ │ (Python)  │  │              │
            └───────────┘ └───────────┘  └──────────────┘
```

## Key Files

| File | Purpose |
|------|---------|
| `internal/connector/crawl.go` | Orchestrator: start/cancel/progress, lifecycle management |
| `internal/connector/localfs/localfs.go` | Local filesystem connector |
| `internal/ingest/pipeline.go` | Pipeline struct, configuration |
| `internal/ingest/pipeline_run.go` | Pipeline.Run() — the actual phase execution |
| `internal/ingest/chunker.go` | Text chunking logic |
| `internal/ingest/clusterer.go` | HDBSCAN clustering via Python sidecar |
| `internal/ingest/domain_labeler.go` | LLM-based domain assignment |
| `internal/ingest/facts/llm_proposer.go` | LLM-based fact extraction |
| `internal/ingest/facts/extractor.go` | Fact validation and dedup |
| `sidecar/cluster_service.py` | HDBSCAN/DBSCAN clustering implementation |
| `sidecar/embed_service.py` | Embedding model server |

## Known Issues & Recent Fixes

1. **filepath.Join bug** — `filepath.Join(".", "/absolute/path")` strips leading `/`. Fixed: detect absolute paths and use directly.
2. **Context cancellation** — Crawl context was derived from HTTP request context, causing cancellation when the 202 response was sent. Fixed: use `context.Background()`.
3. **Embedding dimension mismatch** — pgvector column expects 768 dims but sidecar returns 384. Non-blocking (in-memory graph works), but needs resolution for persistence.
4. **Noise point loss** — HDBSCAN noise points (label=-1) were silently dropped. Fixed: promote to singleton clusters.
5. **Domain fragmentation** — LLM produced overly specific domains (e.g. "athletics-career"). Fixed: prompt now enforces broad top-level categories.
6. **Fact filtering** — Extraction prompts filtered out "general knowledge", starving encyclopedic documents of concepts. Fixed: prompts now extract all concrete factual claims.

## Configuration

| Env Var | Purpose |
|---------|---------|
| `CE_DATABASE_URL` | Postgres connection string |
| `CE_EMBEDDING_ENABLED` | Enable embedding sidecar |
| `CE_EMBEDDING_URL` | Embedding sidecar URL |
| `CE_LLM_API_KEY` | Anthropic API key for fact extraction + domain labeling |

## Post-Crawl Steps (Manual)

After crawl completes, these can be triggered:
- **Embed concepts** — `POST /api/v1/embed` — generates embeddings for concept nodes
- **Discover relations** — `POST /api/v1/discover-relations` — finds similar concept pairs and creates edges
- **Build ontology** — `POST /api/v1/build-ontology` — LLM-based ontology construction from the graph
