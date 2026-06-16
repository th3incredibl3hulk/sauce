# Scalable Domain Assignment & Resolution

## Problem
All 76 concepts show "Unassigned" domain. The current per-document LLM extraction sometimes returns empty domains, and there's no cluster-level domain assignment. Needs to work with millions of assets.

## Approach: Cluster-First Domain Labeling

Instead of asking the LLM to assign domains per-document (expensive, inconsistent), we:
1. **Cluster embeddings** to find natural topic groups
2. **Label each cluster** with a domain using representative samples + LLM (reduces LLM calls from N docs → K clusters)
3. **Propagate domain** from cluster to all concepts within it
4. **Resolve domains** by merging near-duplicate domain names

### Scale characteristics
| Assets | Clusters (est.) | LLM calls | Time |
|--------|-----------------|-----------|------|
| 1k     | ~20             | ~20       | <1m  |
| 100k   | ~200            | ~200      | ~5m  |
| 1M     | ~500-1k         | ~500-1k   | ~15m |

## Implementation

### Step 1: Clusterer interface (Go side)
Add a `Clusterer` interface to the pipeline that calls the Python sidecar:
```go
type Clusterer interface {
    Cluster(ctx context.Context, embeddings [][]float32) (labels []int, err error)
    SelectRepresentatives(ctx context.Context, embeddings [][]float32, indices []int) ([]int, error)
}
```

### Step 2: Domain Labeler
LLM-backed domain labeling for clusters. Given representative chunk texts, returns a domain slug + name.
```go
type DomainLabeler interface {
    LabelDomain(ctx context.Context, sampleTexts []string) (slug, name string, err error)
}
```
Implementation: single LLM call with ~5 representative chunks concatenated.

### Step 3: Wire clustering into pipeline (Phase 4.5)
After embedding (phase 3), before sensitivity labeling (phase 4):
1. Collect all chunk embeddings
2. Call Clusterer.Cluster() to get labels
3. Group chunks by cluster
4. For each cluster, select representatives
5. Call DomainLabeler for each cluster → assign domain to cluster
6. Update store: set cluster_id on chunks, create cluster records with domain labels

### Step 4: Wire phases 5-6
Phase 5 (Facts): For each cluster's representative chunks, extract facts via FactExtractor.
Phase 6 (Concepts): Convert facts → graph operations via Converter, inject cluster domain.

### Step 5: Domain Resolution endpoint
POST `/api/v1/resolve-domains` — merges near-duplicate domains:
1. Embed all domain names
2. Find pairs above similarity threshold (0.9)
3. Merge smaller domain into larger (by concept count)
4. Update all affected concepts' domain property + instanceOf edges

### Step 6: Backfill unassigned concepts
POST `/api/v1/assign-domains` — for existing concepts with no domain:
1. Get embeddings of unassigned concepts
2. Find nearest cluster centroid
3. Assign that cluster's domain

## Files to create/modify
- `internal/ingest/clusterer.go` — Clusterer interface + HTTP sidecar client
- `internal/ingest/domain_labeler.go` — DomainLabeler using LLM
- `internal/ingest/pipeline.go` — add Clusterer + DomainLabeler fields
- `internal/ingest/pipeline_run.go` — wire phases 4.5, 5, 6
- `internal/api/handlers.go` — resolve-domains + assign-domains endpoints
- `internal/api/router.go` — register new routes
- `sidecar/cluster_service.py` — add FastAPI endpoint (already has core logic)
- Tests for each new component (TDD)
