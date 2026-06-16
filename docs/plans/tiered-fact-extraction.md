# Plan: Tiered Fact Extraction for Context Engine

## Context

The current concept extraction produces generic, high-level "business concepts" (e.g. "Data Governance", "Revenue Operations") because the LLM prompt asks for broad concepts and the LLM fills gaps with its own world knowledge. For a **general-purpose context engine** serving AI agents across coding, analytics, PM, onboarding, and other domains — the value is in **specific, corpus-unique facts**: things the LLM doesn't already know.

The pipeline infrastructure (`internal/ingest/pipeline_run.go`) is 75% built (extract → chunk → embed → label → cluster) but the critical Phase 5 (fact extraction) has no LLM implementation and there's no structural extraction tier at all.

**Goal**: Produce discriminate, specific knowledge with provenance, using a tiered approach that minimizes LLM cost while maximizing recall.

**Status**: Implemented (2026-04-10)

---

## What Changes

### 1. Expand fact types and add provenance fields

**Files**: `internal/ingest/facts/types.go`, `internal/ingest/pipeline.go`, `internal/store/ingest_models.go`

Current types (too limited for a general context engine):
```
definition, relationship, constraint, policy
```

New types (domain-agnostic, covers coding + analytics + PM + onboarding):
```
definition      — what something IS in this org/system
relationship    — how two entities connect
constraint      — rules, limits, invariants
policy          — governance, compliance rules
pattern         — recurring practice or approach
convention      — agreed-upon rules ("always X", "never Y")
decision        — why something was chosen (ADRs, rationale)
entity          — a named thing: service, metric, team, table, dashboard
api-contract    — endpoint, interface, integration point
dependency      — what depends on what (imports, services, teams)
configuration   — env vars, settings, thresholds, parameters
metric          — KPIs, SLAs, measurements with definitions
process         — workflows, steps, procedures
ownership       — who owns/maintains/reviews what
```

Add `ExtractionMethod string` ("grep", "embedding", "llm") to `RawFact`, `Fact`, `FactResult`, and `FactInput` for provenance tracking.

### 2. Implement Grep Tier — zero-cost structural extraction

**New file**: `internal/ingest/grep_extractor.go`

Pre-compiled regex patterns that run on every chunk text with zero external calls. Domain-agnostic patterns:

| Category | Pattern sketch | FactType | Use case |
|---|---|---|---|
| HTTP routes | `(GET\|POST\|PUT\|DELETE) /path` | api-contract | coding, PM |
| Env vars / config | `os.Getenv("KEY")`, `KEY=value` | configuration | coding |
| Metric definitions | `\b\w+\s+(rate\|ratio\|score\|count\|total\|percentage)\b` | metric | analytics, PM |
| Ownership markers | `owner:\|maintained by\|contact:\|@team-` | ownership | onboarding, PM |
| Convention markers | `\b(always\|never\|must\|must not\|required)\b.{0,100}` | convention | all |
| TODO/FIXME/NOTE | `(TODO\|FIXME\|HACK\|NOTE):` | decision | coding |
| Process steps | `step \d+:\|phase \d+:\|first,.*then,` | process | PM, onboarding |
| SLA/threshold | `\b(SLA\|SLO\|timeout\|TTL\|expires?\s+after)\b` | constraint | analytics, coding |
| SQL/schema | `(CREATE TABLE\|FROM\|JOIN) tablename` | entity | analytics, coding |
| Import/dependency | `import "path"`, `require('pkg')` | dependency | coding |
| Acronyms/terms | `\b[A-Z]{2,5}\b\s*[-—:]\s*.+` (inline definitions) | definition | all |

Each match produces a `FactResult` with `ExtractionMethod: "grep"`, `Confidence: 1.0`.

Runs as **Phase 4.75** — after clustering (so facts inherit `ClusterID` for domain association), before LLM extraction.

### 3. Implement LLM FactProposer

**New file**: `internal/ingest/facts/llm_proposer.go`

The missing implementation that makes the pipeline's Phase 5 functional. Called **only on cluster representative chunks** (~5 per cluster, ~25 total per crawl batch regardless of corpus size).

Key difference from current `ontology/llm_extractor.go`: the prompt demands **corpus-specific facts**, not generic concepts.

**Prompt** (domain-agnostic — works for code docs, business docs, analytics docs):

```
Extract facts from the text below. A fact must be:
- SPECIFIC to this organization/system (not general knowledge)
- CONCRETE (mentions real names, values, paths, teams, metrics)
- ACTIONABLE (helps someone understand how things work HERE)

For each fact, return:
- "subject": the primary entity (service, metric, team, process, config key, etc.)
- "statement": one precise sentence about how it works HERE
- "fact_type": one of: definition, relationship, constraint, pattern, convention, 
  decision, entity, api-contract, dependency, configuration, metric, process, ownership
- "confidence": 0.0-1.0

BAD: "Authentication is important for security" (generic)
BAD: "The team uses best practices" (vague)
GOOD: "UserService auth tokens expire after 24h; refresh tokens stored in Redis key user:{id}:refresh"
GOOD: "Q3 churn target is <2%; measured weekly by Revenue Ops using the retention-dashboard"

Return: {"facts": [...]}
```

Follows `domain_labeler.go` HTTP client pattern. Anthropic auto-detection. 60s timeout.

### 4. Wire into pipeline_run.go

**File**: `internal/ingest/pipeline_run.go`

Updated phase order:
```
Phase 1:    Extract (text from files)
Phase 2:    Chunk (512 tokens, markdown-aware)
Phase 3:    Embed (batch via sidecar)
Phase 4:    Label (sensitivity/PII regex)
Phase 4.5:  Cluster (HDBSCAN via sidecar)
Phase 4.75: Grep (structural extraction on all chunks) ← NEW
Phase 5:    Facts (LLM on cluster representatives only) ← NOW WIRED
Phase 6:    Concepts (facts → graph operations)
```

Grep runs after clustering so every fact gets the correct `ClusterID` and inherits the cluster's domain label.

### 5. Enrich fact-to-concept converter

**File**: `internal/ingest/facts/converter.go`

Extend `ToConceptOps` switch for new fact types. All types get `extractionMethod`, `confidence`, `factType` in their node properties for provenance.

New edge types: `dependsOn` (dependency), `ownedBy` (ownership), `measures` (metric).

### 6. Fix the onboarding harvest prompt

**File**: `internal/ontology/llm_extractor.go`

Replace the generic "Extract business concepts" prompt with the same corpus-specific prompt philosophy. This fixes the Onboarding Harvest path (used via `/curate` handler) with a one-line prompt change — no structural code changes needed.

### 7. Wire LLM FactProposer in main.go

**File**: `cmd/server/main.go`

After `SetDomainLabeler`, add `SetFactExtractor` with the new `LLMFactProposer`. Small adapter to bridge `facts.FactExtractor` → `ingest.FactExtractorIface`.

---

## Build Order

1. `internal/ingest/facts/types.go` — new FactType constants + ExtractionMethod field
2. `internal/store/ingest_models.go` + `ingest_fake.go` — ExtractionMethod on FactInput
3. `internal/ingest/pipeline.go` — PhaseGrep constant, ExtractionMethod on FactResult
4. `internal/ingest/grep_extractor.go` + test — zero-dependency, can test immediately
5. `internal/ingest/pipeline_run.go` — insert Phase 4.75, wire GrepExtractor in NewPipeline
6. `internal/ingest/facts/llm_proposer.go` + test — LLM fact proposer with new prompt
7. `internal/ingest/facts/converter.go` — new FactType branches, provenance properties
8. `internal/ontology/llm_extractor.go` — replace prompt (fixes harvest path)
9. `cmd/server/main.go` — wire LLM FactProposer into pipeline
10. Full test suite: `make test`

---

## Verification

1. Rebuild: `go build -o bin/server ./cmd/server`
2. Restart Go server with env vars
3. Run crawl on a mixed corpus (code docs + business docs)
4. Check pipeline logs for grep facts extracted count
5. Check pipeline logs for LLM facts extracted count  
6. Query graph via `/api/graph` — verify nodes have `factType`, `extractionMethod`, `confidence` in properties
7. Test onboarding harvest flow — verify concepts are specific, not generic
8. Verify provenance: nodes link back to source documents via `sourceDocument` edges

## Key Design Decisions

- **No new NodeTypes** — use existing `Concept` with `factType` property. Avoids frontend changes.
- **Grep after clustering** — so facts inherit ClusterID/domain without a second pass.
- **LLM only on representatives** — ~25 calls per batch regardless of corpus size. Scalability win.
- **Domain-agnostic patterns** — grep patterns cover code, business, analytics, PM use cases.
- **Same prompt philosophy everywhere** — both pipeline (FactProposer) and harvest (LLMExtractor) use the "corpus-specific, not general knowledge" framing.
