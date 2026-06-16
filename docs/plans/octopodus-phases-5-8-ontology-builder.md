# Plan: Context Engine Phases 5-7 + Ontology Builder via PESTO TDD Agents

## Context

The context engine PoC has phases 1-4 complete (embedding sidecar, postgres, ingest, hybrid search) with tests. Phases 5-7 from the original plan plus a new "Ontology Builder" phase remain. We'll implement these using PESTO worker agents running TDD cycles (red → green → review).

**Project:** `/Users/leonardplatzer/documents/context/sauce/poc/graph`
**Existing tests:** 7 test files, 40+ tests across phases 1-4

---

## Phases & Task Breakdown

### Phase 5: Link-Enhanced Retrieval
When resolving a concept, optionally traverse edges and include linked concept summaries in `relatedContext`.

**Task 5A: Graph — ResolveEnhanced method**
- Add `ResolveEnhanced(slug, direction string)` to `internal/graph/graph.go`
- Traverse all edges from/to the concept, gather linked concept `{slug, name, definition, relation}`
- Return enriched `ResolveResponse` with `relatedContext` property
- TDD: red → green → review
- File scope: `internal/graph/graph.go`, `internal/graph/*_test.go`
- Acceptance: Tests for bidirectional traversal, empty edges, direction filtering

**Task 5B: API — ?enhance=true handler param** (depends on 5A)
- Modify `handleResolve` in `internal/api/handlers.go` to check `?enhance=true`
- Call `ResolveEnhanced` when set, regular `Resolve` otherwise
- TDD: red → green → review
- File scope: `internal/api/handlers.go`, `internal/api/*_test.go`
- Acceptance: httptest tests for enhance=true/false, markdown output includes related context

### Phase 6: Cross-Domain Relation Discovery
Discover semantically similar but unlinked concepts via embedding cosine similarity.

**Task 6A: Graph — DiscoverRelations method**
- New file `internal/graph/relation_discovery.go`
- `DiscoverRelations(threshold float64) []ProposedEdge` — cosine sim between all embeddings, filter > threshold, exclude already-linked
- Optional `AutoApply` to persist proposed edges
- TDD: red → green → review
- File scope: `internal/graph/relation_discovery.go`, `internal/graph/*_test.go`, `internal/models/models.go`
- Acceptance: Tests with known vectors, threshold filtering, existing-link exclusion

**Task 6B: API — POST /discover-relations endpoint** (depends on 6A)
- Add handler + route in `internal/api/handlers.go`, `internal/api/router.go`
- Request: `{"threshold": 0.75, "auto_apply": false}`
- Response: list of proposed edges with similarity scores
- TDD: red → green → review
- File scope: `internal/api/handlers.go`, `internal/api/router.go`, `internal/api/*_test.go`
- Acceptance: httptest tests for discovery, auto_apply=true persists, auto_apply=false doesn't

### Phase 7: Markdown Ingestion
Parse .md files with YAML frontmatter, chunk, embed, and associate with concepts.

**Task 7A: Markdown parser + chunker**
- New `internal/markdown/parser.go`
- Parse YAML frontmatter (`concept: slug`), chunk body by paragraphs (~512 tokens)
- Pure functions, no graph dependency
- TDD: red → green → review
- File scope: `internal/markdown/parser.go`, `internal/markdown/*_test.go`
- Acceptance: Tests for frontmatter extraction, chunking logic, edge cases (no frontmatter, empty body)

**Task 7B: Markdown enricher + API** (depends on 7A)
- New `internal/markdown/enricher.go` — embed chunks via Embedder, store with chunk_index > 0
- Handler: `POST /api/v1/ingest-markdown`
- Config: `CE_MARKDOWN_DIR` for startup scan
- TDD: red → green → review
- File scope: `internal/markdown/enricher.go`, `internal/markdown/*_test.go`, `internal/api/handlers.go`, `internal/api/router.go`, `internal/config/config.go`
- Acceptance: Tests with fake embedder/store, directory scan, API endpoint

### Phase 8: Ontology Builder (NEW)
Auto-generate knowledge graph structure from column definitions + LLM-assisted relationship proposal.

**Task 8A: Domain auto-grouper**
- New `internal/ontology/grouper.go`
- Given column defs, auto-create Domain nodes and memberOf edges based on `domain` field
- Group related columns within domains (e.g., columns sharing name prefixes → higher-level concept)
- TDD: red → green → review
- File scope: `internal/ontology/grouper.go`, `internal/ontology/*_test.go`, `internal/models/models.go`
- Acceptance: Tests that column defs produce correct domains, memberOf edges, prefix grouping

**Task 8B: LLM-assisted relationship proposer** (depends on 8A)
- New `internal/ontology/proposer.go`
- Interface: `Proposer` with `ProposeRelationships(concepts []Concept) ([]ProposedEdge, error)`
- LLM implementation: batch concepts → prompt LLM for semantic groupings, hierarchies, relationships
- Uses embedding similarity as pre-filter (reuse Phase 6 cosine sim), then LLM for high-confidence proposals
- TDD: red → green → review (tests use fake proposer)
- File scope: `internal/ontology/proposer.go`, `internal/ontology/*_test.go`
- Acceptance: Tests for interface contract, fake proposer, pre-filtering logic

**Task 8C: Ontology build pipeline + API** (depends on 8A, 8B)
- New `internal/ontology/builder.go` — orchestrates: load defs → group → propose → apply to graph
- Handler: `POST /api/v1/ontology/build` with `{"source": "column_defs", "llm_assist": true, "dry_run": false}`
- Config: `CE_LLM_URL` or similar for LLM endpoint
- TDD: red → green → review
- File scope: `internal/ontology/builder.go`, `internal/ontology/*_test.go`, `internal/api/handlers.go`, `internal/api/router.go`, `internal/config/config.go`
- Acceptance: End-to-end tests with fakes, dry_run returns proposals without applying, non-dry_run mutates graph

---

## Dependency Graph & Parallelization

```
Phase 5:  5A ──→ 5B
Phase 6:  6A ──→ 6B          (parallel with Phase 5)
Phase 7:  7A ──→ 7B          (parallel with Phases 5, 6)
Phase 8:  8A ──→ 8B ──→ 8C   (parallel with Phases 5, 6, 7)
```

All four phases are independent — max 4 parallel workers.
Within each phase, tasks are sequential (graph layer before API layer).

---

## Execution Plan

1. Create all 10 PESTO tasks with proper dependencies
2. Register/reuse worker agents
3. Launch TDD cycles: for each task, run tdd-red → tdd-green → tdd-review
4. Tasks 5A, 6A, 7A, 8A can all start in parallel (4 workers)
5. As each "A" task completes, its dependent "B"/"C" task becomes claimable

---

## Verification

After all tasks complete:
- `make test` passes with race detector in context engine project
- Manual smoke tests:
  - `curl /api/v1/concepts/customer-churn-rate?enhance=true` → includes relatedContext
  - `curl -X POST /api/v1/discover-relations -d '{"threshold":0.7}'` → proposed edges
  - `curl -X POST /api/v1/ingest-markdown -F file=@test.md` → chunks embedded
  - `curl -X POST /api/v1/ontology/build -d '{"source":"column_defs","dry_run":true}'` → proposed graph structure
