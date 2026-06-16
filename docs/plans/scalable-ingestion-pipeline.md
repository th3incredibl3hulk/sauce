# Scalable Ingestion Pipeline

> From raw documents to governed concepts at scale.

## Problem

The current crawl reads text files and either creates raw Document nodes or runs single-file LLM extraction. This breaks at 3k+ documents: it's slow, doesn't handle binary formats, has no deduplication beyond hash matching, and doesn't surface what actually matters before spending tokens on extraction.

## Architecture Overview

```
Sources (Browse / Connector)
    |
    v
[1. Broad Ingest]  ──  pointer hits, file-type routing, OCR
    |
    v
[2. Chunk + Store]  ──  split, embed, write to Postgres
    |
    v
[3. Cluster + Sample]  ──  group by embedding similarity, pick representatives
    |
    v
[4. Label]  ──  sensitivity classification on clusters (not every doc)
    |
    v
[5. Extract Facts]  ──  LLM extracts key facts from representative chunks
    |
    v
[6. Facts → Concepts]  ──  match/merge facts into the concept graph
```

---

## Phase 1: Broad Ingest (Pointer Hits)

**Goal:** Rapidly ingest thousands of files with maximum coverage, minimum waste.

### File-Type Routing

| Route | Formats | Method |
|-------|---------|--------|
| Direct text | .md, .txt, .csv, .json, .yaml, .rst, .adoc, .html | Read as UTF-8 |
| OCR | .pdf, .png, .jpg, .tiff, .docx, .pptx, .xlsx | OCR/extraction pipeline |
| Skip | .zip, .tar, video, audio, binaries | Log + skip |

### OCR Strategy

- **PDF**: Try text extraction first (`pdftotext` / `PyMuPDF`). If extracted text is <100 chars per page, fall back to OCR.
- **Images**: Tesseract OCR or cloud vision API (configurable).
- **Office docs**: `python-docx`, `openpyxl`, `python-pptx` for native extraction. Fall back to LibreOffice headless → PDF → OCR.
- **Max-effort principle**: Always attempt extraction. Log failures, never block the pipeline.

### Implementation

```
internal/ingest/
  router.go        ── file-type detection + dispatch
  text.go          ── direct text readers
  ocr.go           ── OCR orchestration (calls sidecar)

sidecar/
  extract_service.py  ── Python service: PDF/image/office extraction
    POST /extract     ── accepts file bytes, returns text + metadata
```

**Scaling lever:** The Python sidecar runs as a worker pool. Multiple instances behind a queue. For the local/single-server case, a single sidecar with concurrent requests is sufficient. For production, scale horizontally behind a task queue (Redis/SQS).

### Ingest Table (new)

```sql
CREATE TABLE ingest_documents (
  id          BIGSERIAL PRIMARY KEY,
  source      TEXT NOT NULL,          -- connector name or 'browse'
  path        TEXT NOT NULL,          -- original path / external ID
  mime_type   TEXT,
  content_hash TEXT,                  -- SHA-256 for dedup
  raw_text    TEXT,                   -- extracted text (nullable until processed)
  char_count  INT DEFAULT 0,
  status      TEXT DEFAULT 'pending', -- pending | extracted | chunked | failed
  error       TEXT,
  created_at  TIMESTAMPTZ DEFAULT now(),
  UNIQUE(source, path)
);
```

This is the staging table. Documents land here first, then flow through the pipeline. Deduplication is by `(source, path)` + `content_hash`.

---

## Phase 2: Chunk + Store + Embed

**Goal:** Split documents into semantically coherent chunks, embed them, store in Postgres for retrieval and clustering.

### Chunking Strategy

1. **Structural split first**: Split on headings (markdown `##`), section breaks, page boundaries.
2. **Fallback**: Sliding window, 512 tokens with 64-token overlap.
3. **Metadata preservation**: Each chunk retains source document ID, position index, heading context.

### Chunks Table (extend existing vectors table)

```sql
CREATE TABLE chunks (
  id            BIGSERIAL PRIMARY KEY,
  document_id   BIGINT REFERENCES ingest_documents(id),
  chunk_index   INT NOT NULL,
  text          TEXT NOT NULL,
  heading       TEXT,                -- nearest heading context
  char_offset   INT,                 -- position in original document
  embedding     vector(768),         -- from embedding sidecar
  cluster_id    INT,                 -- assigned in Phase 3
  sensitivity   TEXT,                -- 'sensitive' | 'public' | null (Phase 4)
  created_at    TIMESTAMPTZ DEFAULT now(),
  UNIQUE(document_id, chunk_index)
);
CREATE INDEX idx_chunks_embedding ON chunks USING ivfflat (embedding vector_cosine_ops);
CREATE INDEX idx_chunks_cluster ON chunks (cluster_id);
```

### Embedding

Use the existing Python sidecar (`embed_service.py` with fastembed). Batch embed chunks (up to 256 per request for throughput).

### Pipeline Flow

```
ingest_documents (status=extracted)
  → chunker splits into chunks
  → embedder encodes each chunk
  → INSERT INTO chunks
  → UPDATE ingest_documents SET status='chunked'
```

**Scaling lever:** Chunking is CPU-bound (fast). Embedding is the bottleneck. Batch requests to the sidecar. For large corpora, parallelize across multiple sidecar instances.

---

## Phase 3: Cluster + Sample

**Goal:** Group similar chunks to avoid redundant LLM calls. Process representatives, not every chunk.

### Clustering

1. **Algorithm**: HDBSCAN on chunk embeddings (density-based, handles noise, no need to predefine k).
2. **Fallback for small sets**: K-means with k = sqrt(n/2), capped at 200 clusters.
3. **Execution**: Run in the Python sidecar. Pull embeddings from Postgres, cluster, write `cluster_id` back.

```python
# sidecar/cluster_service.py
POST /cluster
  Input:  { min_cluster_size: 5, method: "hdbscan" }
  Output: { clusters: int, noise_points: int }
  Side effect: updates chunks.cluster_id in DB
```

### Sampling

For each cluster, select **representative chunks**:
- The chunk closest to the cluster centroid (most typical)
- The chunk farthest from the centroid (most unique/edge-case)
- Up to 3 additional random samples for large clusters (>50 chunks)

This reduces LLM calls from N chunks → ~5 per cluster. For 3000 documents with ~15k chunks and ~200 clusters, that's ~1000 LLM calls instead of 15k.

### Clusters Table

```sql
CREATE TABLE clusters (
  id            SERIAL PRIMARY KEY,
  centroid      vector(768),
  chunk_count   INT,
  label         TEXT,                 -- auto-generated after sampling
  sensitivity   TEXT,                 -- propagated from label phase
  created_at    TIMESTAMPTZ DEFAULT now()
);
```

---

## Phase 4: Sensitivity Labeling

**Goal:** Classify content as sensitive or public at the cluster level, propagate to individual chunks and eventually to concepts.

### Approach

Sensitivity is a **cluster-level label**, not per-chunk. Classify the representative samples, assign the label to the entire cluster.

### Classification

Two modes (configurable):

1. **Rule-based (fast, no LLM)**:
   - Regex patterns for PII (SSN, email, credit card, phone numbers)
   - Keyword lists (confidential, internal only, restricted, NDA, salary, compensation)
   - File path patterns (*/hr/*, */legal/*, */compliance/*)
   - Output: `sensitive` if any rule triggers, `public` otherwise

2. **LLM-assisted (accurate)**:
   - Send representative chunks to LLM with prompt:
     *"Classify this content. Does it contain PII, financial data, trade secrets, legal/compliance content, or HR records? Answer: sensitive or public."*
   - Batch classify: send all representatives from a cluster in one call

### Storage

- Write `sensitivity` to `chunks.sensitivity` for all chunks in the cluster
- Write `sensitivity` to `clusters.sensitivity`
- Later, propagate to concept nodes as a property: `{ sensitivity: "sensitive" }`

### At Ingest

Sensitivity labeling runs immediately after clustering. It gates what gets shown in the UI and what flows into the concept graph:
- Sensitive clusters are flagged in the curation queue
- Public clusters flow through automatically (if auto-approve is enabled)

---

## Phase 5: Fact Extraction

**Goal:** Extract structured facts from representative chunks. Facts are the bridge between raw text and concepts.

### What is a Fact?

A fact is a discrete, verifiable statement extracted from text:

```json
{
  "statement": "Active employees are those with actv_flg = 1 AND termination_date IS NULL",
  "subject": "active employee",
  "domain": "hr_events",
  "confidence": 0.92,
  "source_chunk_id": 4521,
  "fact_type": "definition"        // definition | relationship | constraint | policy
}
```

### Fact Types

| Type | Description | Example |
|------|------------|---------|
| `definition` | What something means | "Outstanding balance is the total amount owed minus payments received" |
| `relationship` | How things connect | "Every service branch belongs to exactly one region" |
| `constraint` | Business rules | "VAT reversal can only occur within 90 days of the original transaction" |
| `policy` | Organizational rules | "All HR data requires manager approval before export" |

### Extraction

Run LLM extraction on the representative chunks from each cluster:

```
Prompt: Given this text from {domain}, extract all business facts.
For each fact, provide:
- statement (the fact itself)
- subject (the main entity/concept)
- domain (business area)
- fact_type (definition | relationship | constraint | policy)
- confidence (0-1)

Text: {chunk_text}
```

### Facts Table

```sql
CREATE TABLE facts (
  id              BIGSERIAL PRIMARY KEY,
  chunk_id        BIGINT REFERENCES chunks(id),
  cluster_id      INT REFERENCES clusters(id),
  statement       TEXT NOT NULL,
  subject         TEXT,
  domain          TEXT,
  fact_type       TEXT,               -- definition | relationship | constraint | policy
  confidence      REAL,
  embedding       vector(768),        -- for dedup + matching
  concept_slug    TEXT,               -- linked after Phase 6
  status          TEXT DEFAULT 'extracted', -- extracted | merged | discarded
  created_at      TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX idx_facts_embedding ON facts USING ivfflat (embedding vector_cosine_ops);
CREATE INDEX idx_facts_cluster ON facts (cluster_id);
```

---

## Phase 6: Facts to Concepts

**Goal:** Convert extracted facts into concept graph nodes and edges. Match against existing concepts, merge duplicates, create new ones.

### Pipeline

```
facts (status=extracted)
  → embed fact statement
  → search existing concepts (cosine similarity > 0.85)
  → if match: enrich existing concept with new fact
  → if no match: create new concept node
  → create edges (relationships, domain membership)
  → route through curation queue (if not auto-approve)
```

### Matching Strategy

1. **Exact slug match**: Normalize fact subject → slug, check if node exists.
2. **Semantic match**: Embed fact statement, search vectors table for similar concepts (threshold 0.85).
3. **Cluster-level dedup**: If two facts from the same cluster produce the same concept, merge them (take highest confidence).

### Concept Creation

For new concepts from facts:

```json
{
  "slug": "active-employee",
  "type": "BusinessConcept",
  "properties": {
    "name": "Active Employee",
    "definition": "An employee with actv_flg = 1 and no termination date",
    "domain": "hr_events",
    "sensitivity": "public",
    "source_facts": [42, 87],
    "confidence": 0.92
  }
}
```

### Edge Creation from Facts

- `definition` facts → update concept `definition` property
- `relationship` facts → create edges between concepts (requires both endpoints to exist or be created)
- `constraint` facts → add to concept `constraints` property array
- `policy` facts → create Policy node + `governedBy` edge

### Integration with Curation Queue

All concept mutations from facts route through the existing curation queue:
- Auto-approve if confidence > 0.9 AND sensitivity = public
- Require review if sensitivity = sensitive OR confidence < 0.9
- Batch review: group related facts from the same cluster into a single curation item

---

## Implementation Order

| Step | What | Depends On | Effort |
|------|------|-----------|--------|
| 1 | `ingest_documents` table + file-type router | Nothing | S |
| 2 | Python extraction sidecar (PDF + Office + OCR) | Step 1 | M |
| 3 | Chunker + `chunks` table | Step 1 | S |
| 4 | Batch embedding for chunks | Step 3, existing sidecar | S |
| 5 | HDBSCAN clustering + `clusters` table | Step 4 | M |
| 6 | Sensitivity labeling (rule-based first) | Step 5 | S |
| 7 | Fact extraction from representatives | Step 5 | M |
| 8 | Fact → concept matching + creation | Step 7, existing graph | M |
| 9 | UI: cluster visualization + sensitivity badges | Step 5-6 | M |
| 10 | LLM-assisted sensitivity (upgrade from rules) | Step 6 | S |

**Critical path:** 1 → 2 → 3 → 4 → 5 → 7 → 8

Steps 6, 9, 10 can be done in parallel once their dependencies are met.

---

## Scaling Characteristics

| Dimension | Strategy |
|-----------|----------|
| **3k docs** | Single sidecar, sequential chunking, single-pass clustering. Minutes. |
| **30k docs** | Parallel sidecar workers (3-5), batch embedding (256/req), streaming inserts. ~30 min. |
| **300k docs** | Task queue (Redis), multiple sidecar pods, incremental clustering (mini-batch k-means), sharded embedding. Hours. |
| **Embedding bottleneck** | fastembed is fast locally. For scale: switch to GPU-accelerated API (Cohere, OpenAI, or self-hosted). |
| **LLM bottleneck** | Clustering + sampling reduces calls by 10-15x. Batch prompts. Cache responses by content hash. |
| **Storage** | Postgres with pgvector handles millions of 768-dim vectors. HNSW index for sub-ms retrieval. |

---

## Key Design Decisions

1. **OCR at max, direct ingest if possible.** Never skip a file because of format. Try text extraction first, fall back to OCR. Log what fails.

2. **Cluster before classifying.** Sensitivity labeling on clusters (not individual chunks) reduces LLM calls by 10x+ and produces more consistent labels.

3. **Facts as intermediate representation.** Raw text → facts → concepts is more auditable and reviewable than text → concepts directly. Facts can be inspected, edited, and re-processed.

4. **Sensitivity as a first-class attribute.** Applied at ingest, propagated to concepts. Governs visibility, curation routing, and export permissions.

5. **Curation queue as the gate.** Nothing enters the concept graph without either auto-approval (high confidence + public) or human review. The queue already exists; this plan feeds it.
