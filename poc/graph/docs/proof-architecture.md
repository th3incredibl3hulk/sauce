# Proof Architecture

Reference document for the formal verification subsystem in the Context Engine.

## Overview

The proof subsystem lets an LLM (or human) ask: *"Given facts X and rules R, does conclusion Y follow provably?"* The system either returns a verified derivation with a machine-checkable proof, or honestly says "cannot prove from the given facts and rules."

This is a verification tool — an affordance the LLM calls when it needs formal certainty. It does not pre-prove everything in the knowledge graph.

## Component Diagram

```
┌──────────────────────────────────────────────────────────┐
│                    ce CLI (Go)                           │
│               cobra subcommands                           │
├──────────┬────────────┬───────────┬──────────────────────┤
│  prove   │   query    │  explain  │       code           │
│          │            │           │                      │
│ Send     │ SPARQL     │ Fetch     │ tree-sitter          │
│ facts +  │ → sidecar  │ cached    │ → CodeFacts          │
│ question │ via HTTP   │ proof from│ → Go graph           │
│ → sidecar│            │ Postgres  │   algorithms         │
└──────────┴─────┬──────┴────┬──────┴──────────────────────┘
                 │            │
                 │            ▼
                 │   ┌─────────────────────┐
                 │   │  Proof Cache        │
                 │   │  (Postgres JSONB)   │
                 │   │                     │
                 │   │  Content-addressed  │
                 │   │  proof objects      │
                 │   │  keyed by sha256    │
                 │   └─────────────────────┘
                 │
                 ▼
   ┌─────────────────────────────────────────────┐
   │         Rust Sidecar (HTTP API)              │
   │                                              │
   │  Oxigraph — SPARQL 1.1 endpoint              │
   │             RocksDB-backed                   │
   │             Persistent named graphs          │
   │                                              │
   │  Nemo    — On-demand Datalog reasoning       │
   │             Proof tree generation            │
   │             Reads from Oxigraph in-process   │
   │                                              │
   │  /prove  — facts + rules → proof             │
   │  /query  — SPARQL against persistent graph   │
   └─────────────────────────────────────────────┘

Also in Postgres:
  ┌─────────────────────────────────────────────┐
  │  Rule Store                                  │
  │  Datalog rule sets (name, version, rules)    │
  │  Predicate metadata for ce describe         │
  └─────────────────────────────────────────────┘
```

## Data Flow: `ce prove`

1. CLI reads `--rules` name → fetches Datalog rule text from Postgres rule store
2. CLI reads `--graph` name → passes named graph reference to sidecar
3. CLI assembles transient facts from `--facts` / `--extra-facts`
4. CLI sends `POST /prove` to sidecar with: goal, rules text, graph ref, transient facts
5. Sidecar loads named graph facts from Oxigraph in-process
6. Sidecar merges transient facts
7. Nemo evaluates the goal against merged facts + rules, generates proof tree
8. Sidecar returns structured JSON: `{provable, bindings, proofId, proof?}`
9. CLI optionally caches proof object to Postgres (keyed by sha256)
10. CLI renders result to stdout (JSON or human-readable)

## Technology Choices

| Component | Pick | Rationale |
|-----------|------|-----------|
| Datalog engine | Nemo (Rust) | Proof tracing with formal verification; RDF-native; active development |
| RDF store | Oxigraph (Rust) | Embeds alongside Nemo in same process; SPARQL 1.1; lightweight |
| Proof cache | Postgres JSONB | Already integrated (pgx); content-addressed by sha256 |
| Rule store | Postgres | Versioned, governed, named rule sets |
| Sidecar boundary | HTTP | Clean process boundary; no cgo in Go service |
| Phase 2 | Z3 via cgo | SMT constraint verification (policy, schema) |
| Phase 3 | Lean 4 export | Machine-checkable proof certificates via CertifyingDatalog |

## Sidecar Architecture Detail

Oxigraph and Nemo are both Rust libraries. The sidecar embeds both in a single Rust process, sharing memory. This:
- Eliminates N-Triples serialization overhead between store and reasoner
- Gives direct access to Nemo's internal trace data structures for structured proof output
- Keeps deployment simple (one extra binary, no additional services)

Nemo's proof trace API is internal — not a stable public contract. The sidecar version-pins Nemo and owns the deserialization. See `prove-sidecar/CLAUDE.md` for implementation notes.

## Phased Delivery

**PoC (delivered):**
- CLI subcommands: `ce prove`, `ce query`, `ce list rules`, `ce describe --rules <name>`
- Rust sidecar: `/prove` (Nemo Datalog + proof tracing), `/query` (SPARQL SELECT + UPDATE)
- Go proof checker: structural validation (16 test cases)
- Postgres rule store: CRUD for named Datalog rule sets with predicate metadata
- API endpoints: `POST /api/v1/prove`, `POST /api/v1/query`, `GET/POST /api/v1/rules`
- Docker Compose integration for full stack deployment

**Not yet delivered in PoC:**
- `ce explain` (proof cache retrieval — Postgres proof_objects table not yet migrated)
- Content-addressed proof caching (bead sauce-abj, P2)

**Phase 2:** Z3 integration. `ce solve`, `ce verify`. Template system. Correction loops.

**Phase 3:** Lean 4 proof export (CertifyingDatalog). MCP wrapper over CLI. Code-to-RDF bridge for `ce code`.

## Key Invariants

- Transient facts (inline or file) are never persisted to Oxigraph. Only explicit `ce query` with SPARQL Update modifies the persistent store.
- Proof objects are immutable once stored. Content-addressing (sha256) enforces this.
- The proof honestly reports which rules were applied, including LLM-supplied rules. The system does not hide the provenance of the derivation.
- "Cannot prove" is a valid and correct answer. The system does not hallucinate proof objects.
