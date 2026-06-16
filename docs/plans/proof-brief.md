# Implementation Brief: Formal Verification Tools for LLM Reasoning over an Enterprise Knowledge Graph

## Context

This brief supports the design of a **formal verification service** that an LLM can call to check whether a conclusion follows provably from a set of facts and rules. The service is backed by an enterprise knowledge graph (RDF, Oxigraph) and a Datalog reasoning engine (Nemo). It also provides code analysis capabilities via tree-sitter.

The core interaction: an LLM has gathered facts from enterprise sources (catalog, documents, APIs). It wants to answer a question. Instead of answering from pattern-matching alone, it calls this service: **"Given facts X and rules R, does conclusion Y follow? If so, prove it."** The service either returns a verified answer with a machine-checkable proof, or says "cannot prove from the given facts and rules."

This is not a system that pre-proves everything in the knowledge graph. It is a verification tool — an affordance the LLM calls when it needs formal certainty.

The target implementation language is **Go (Golang)**, with a **Rust sidecar** for the reasoning engine and RDF store.

---

## Technology Decisions

| Component | Pick | Runner-up | Phase |
|-----------|------|-----------|-------|
| Datalog engine | **Nemo** (Rust, TU Dresden) | Soufflé | PoC |
| RDF store | **Oxigraph** (Rust, SPARQL endpoint) | Apache Jena Fuseki | PoC |
| Proof verification | **Custom Go checker** | — | PoC |
| Proof metadata | **Postgres JSONB proof cache** | — | PoC |
| CLI framework | **cobra** | — | PoC |
| Code analysis | **tree-sitter + native Go graph algorithms** | — | PoC |
| SMT solver | **Z3** (via cgo) | — | Phase 2 |
| Template system | **Chiasmus pattern** (templates, lintSpec, correctionLoop) | — | Phase 2 |
| Formal verification | **Lean 4 export** (Tantow/CertifyingDatalog) | — | Phase 3 |
| Agent integration | **MCP wrapper** over CLI | — | Phase 3 |

---

## Reference Architecture: Chiasmus (Corrected)

The reference architecture is **Chiasmus** ([github.com/yogthos/chiasmus](https://github.com/yogthos/chiasmus)), by Dmitri Sotnikov. A deep source analysis corrected several initial assumptions.

**What Chiasmus actually is:** A TypeScript (90.7%) MCP server that gives LLMs access to formal verification via Z3 (SMT solver) and Tau Prolog, plus tree-sitter-based source code analysis. It is **not** a Clojure project despite the author's association with that community.

**What Chiasmus does NOT have — and what we need to build:**

- **No proof objects.** Chiasmus delegates entirely to Z3 and Tau Prolog and returns their raw output. It does not construct derivation trees, typed proof terms, or independently verifiable certificates. The closest analog is Prolog derivation traces (which rules fired) and Z3 unsat cores (which assertions conflict) — useful evidence, but not proof objects in the formal verification sense.
- **No persistent fact store.** Facts are generated transiently from tree-sitter AST parses per invocation. No knowledge graph, no persistence between calls.
- **No RDF integration.** Facts are ground Prolog atoms (`defines/4`, `calls/2`, `exports/2`) loaded into Tau Prolog's in-memory clause database.
- **No enterprise scale.** Tau Prolog's 1000-step resolution limit caps practical use at hundreds of routines.

**What Chiasmus gets right — and what we preserve:**

- **Clean tool interface.** Chiasmus exposes verification as discrete MCP tool calls with typed inputs/outputs. We preserve this pattern as CLI subcommands — PoC ships `ctx prove`, `ctx list`, `ctx describe`, `ctx query`, `ctx explain`, `ctx code`. Phase 2 adds `ctx verify`, `ctx solve`. An MCP wrapper can be added in Phase 3 as a thin layer over the CLI.
- **Solver delegation, not reimplementation.** Z3 and Prolog/Datalog treated as black-box solvers.
- **Template-based formalization.** The `{{SLOT:name}}` template system with "normalizations" (recipes for transforming domain data into solver-compatible format) helps LLMs construct well-formed verification requests.
- **Iterative correction loops.** The `lintLoop → correctionLoop` pattern feeds unsat cores and structured error classifications back to the LLM for spec repair.
- **Two solver tracks.** Z3 for constraint satisfaction (sat/unsat with models and cores), Datalog for graph traversal and rule-based inference. Both needed; they serve different verification purposes.

**Chiasmus pipeline (as-is):**

```
LLM → MCP call → Tool dispatch → [tree-sitter parse → Prolog facts → Prolog query]
                                   [template select → slot fill → Z3 SMT-LIB spec]
                                → solver output (model/core/trace) → MCP response → LLM
```

**Target pipeline (to-be):**

```
User/Agent → CLI subcommand → [RDF graph query → Datalog evaluation via Nemo]
                               [rule set application → derived facts + proof trees]
                             → verified answer + proof certificate → stdout/JSON
                               [+ Z3 constraint verification → proof logs]  (Phase 2)
```

---

## Technology Selection Detail

### Datalog Engine: Nemo

**Pick: Nemo** ([github.com/knowsys/nemo](https://github.com/knowsys/nemo)), from the Knowledge-Based Systems group at TU Dresden (Markus Krötzsch's team).

Nemo is the only production-viable Datalog engine that satisfies all three requirements simultaneously: high performance, RDF-native data model, and built-in proof tracing with formal verification.

The proof tracing capability is the decisive factor. Nemo generates proof trees as directed acyclic graphs (DAGs) during evaluation, recording which rules fired and which facts were consumed at each derivation step. The EvonNemo work (XLoKR 2024) demonstrated proof tree visualization. Critically, the Tantow paper at ITP 2025 ("Verifying Datalog Reasoning with Lean") formalized Datalog semantics in Lean 4 in two equivalent ways — least models and proofs — and built a certified checker that validates Nemo's JSON proof output. Benchmarks show validation completes in seconds even for millions of derived consequences, because real-world proofs are rarely very deep.

Nemo's data model targets RDF/SPARQL compatibility. It supports stratified negation, aggregation, existential rules, and built-in functions. It reads RDF natively (Turtle, N-Triples, N-Quads) and can import CSV, TSV, and JSON. Written in Rust, open-source, active releases through 2024-2026 including a forthcoming ESWC 2026 paper on "SPARQLing Datalog" for rule-based reasoning over large knowledge graphs.

**Why not the alternatives:**

- **RDFox**: Best production Datalog-over-RDF system. Incremental materialization is a killer feature. But closed-source, commercial license, and no proof/justification output. If RDFox added proof tracing, it would be the clear winner.
- **Soufflé**: Excellent provenance support (1.31× overhead, proof annotations for tens of millions of tuples). But compiles Datalog to C++ (offline batch processor, not embeddable), not RDF-native, and provenance format hasn't been formally verified.
- **Clingo (ASP)**: Powerful for non-monotonic reasoning with `--output=reify` for proof logging. But stable model semantics are more complex than Datalog's least fixpoint, making proof objects harder to verify.

**Go integration:** Rust sidecar — Nemo embedded as a Rust library alongside Oxigraph in a single process, exposing a stable JSON proof API over HTTP. The sidecar accesses Nemo's internal trace data structures directly, bypassing the CLI text output format entirely. The Go CLI consumes structured JSON from the sidecar's HTTP endpoints. This is the architecture recommended by the Nemo trace stability investigation (see Open Questions).

### SMT Solver: Z3 (Phase 2)

**Pick: Z3** via cgo bindings to the C API. Retained from Chiasmus with proof logging enabled.

Since v4.12.0, Z3 supports a proof log format based on an SMT extension of DRUP/DRAT. Proof steps logged as `(infer clause proof_hint)`, `(del clause)`, and `(assume clause)` in extended SMT-LIB2. Proof hints include theory-specific justifications: `tseitin` for propositional transformations, `farkas` for linear arithmetic, `euf` for equality/uninterpreted functions, `rup` for reverse unit propagation.

Z3 includes a built-in self-validator (`solver.proof.check=true`). Proof format is natural deduction style — derivation trees where the root is `⊥` for unsatisfiability proofs. Has been successfully reconstructed in Isabelle/HOL (Böhme's work).

**Key limitation:** Proof generation not supported for all theories; proof size can be very large. For enterprise knowledge graph use cases the SMT problems will typically be small (policy constraint verification, schema validation) so this is acceptable.

**Go integration:** `go-z3` (`github.com/aclements/go-z3`) wraps the C API via cgo. Alternative: subprocess with SMT-LIB2 input files.

### RDF Store: Oxigraph

**Pick: Oxigraph** ([github.com/oxigraph/oxigraph](https://github.com/oxigraph/oxigraph)), run as an HTTP SPARQL endpoint.

Rust-based SPARQL graph database backed by RocksDB. SPARQL 1.1 Query, Update, and Federated Query. RDF 1.2/SPARQL 1.2 support including RDF-star behind a feature flag. Transactional with repeatable-read isolation. Active development (last release April 2026).

**Why Oxigraph:**
- **Embeds as a Rust library** — shares a process with Nemo in the sidecar, no serialization overhead
- **SPARQL 1.1 compliant** — Go communicates via standard HTTP; no custom protocol
- **Lightweight deployment** — single binary, no JVM
- **RDF-star and named graph support** — not needed for PoC but available for Phase 4 (batch materialization with inline provenance, base/derived graph partitioning)

**Fallback:** Apache Jena Fuseki if Oxigraph's query optimizer proves insufficient at scale. The SPARQL endpoint abstraction means we can swap stores without changing the Go service.

**Go integration:** HTTP SPARQL endpoint. Go sends queries/updates via `net/http`. Cleanest integration boundary — no cgo, no FFI, full protocol compliance.

---

## Architecture

```
┌──────────────────────────────────────────────────────────┐
│                     ctx CLI (Go)                          │
│                   cobra subcommands                       │
├──────────┬──────────┬───────────┬────────────────────────┤
│ prove    │ query    │ explain   │ code                   │
│          │          │           │                        │
│ Send     │ SPARQL   │ Fetch     │ tree-sitter            │
│ facts +  │ → sidecar│ cached    │ → CodeFacts            │
│ question │ via HTTP │ proof from│ → Go graph             │
│ → sidecar│          │ Postgres  │ algorithms             │
├──────────┴──────────┴───────────┴────────────────────────┤
│                                                           │
│  ┌────────────────────┐  ┌─────────────────────────────┐  │
│  │  Go Proof Checker  │  │  Proof Cache (Postgres)     │  │
│  │                    │  │                             │  │
│  │  Validates Nemo    │  │  Content-addressed JSONB    │  │
│  │  derivation proof  │  │  proof objects keyed by     │  │
│  │  trees             │  │  sha256 hash (optional)    │  │
│  └────────────────────┘  └─────────────────────────────┘  │
│                                                           │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Rust Sidecar (single process, HTTP API)              │  │
│  │                                                       │  │
│  │  Oxigraph: SPARQL endpoint, persistent fact store     │  │
│  │  Nemo: On-demand Datalog reasoning + proof tracing    │  │
│  │                                                       │  │
│  │  /prove  — load facts, apply rules, trace, return     │  │
│  │  /query  — SPARQL against persistent graph            │  │
│  └───────────────────────────────────────────────────────┘  │
│                                                           │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Rule Store (Postgres)                                │  │
│  │                                                       │  │
│  │  Datalog rule sets                                    │  │
│  └───────────────────────────────────────────────────────┘  │
└───────────────────────────────────────────────────────────┘

Phase 2 adds: ctx solve, ctx verify subcommands; Z3 via cgo;
              template system; normalization recipes; correction loops
Phase 3 adds: Lean 4 export; MCP wrapper; code-to-RDF bridge
```

**Sidecar architecture:** Oxigraph and Nemo are both Rust libraries. The sidecar is a single Rust binary that embeds both, sharing memory. This eliminates N-Triples serialization overhead between store and reasoner, and gives direct access to Nemo's internal trace data structures for structured proof output. The Go CLI communicates with the sidecar over HTTP.

---

## Tool Interface

### Motivation

The primary consumer of `ctx prove` is an LLM using it as a tool — not a human typing commands. The interface must let the LLM express: "given these facts and these rules, is this conclusion provable?" The answer is either a verified derivation or an honest "cannot prove."

The key design decision is separating **rules** (what's derivable) from **goals** (what you want proved). Rules encode domain expertise — transitive reporting chains, policy logic, classification hierarchies. They're curated, versioned, reused across many questions. Goals are ad-hoc selectors: "show me derivations matching this pattern." This separation means the LLM doesn't need to write reasoning logic from scratch. It picks a rule set, gathers facts, and formulates a goal using the predicates that rule set defines.

### `ctx prove`

```
ctx prove --goal "<goal_atom>" \
          [--rules <name_or_file>] \
          [--extra-rules "<inline_rules>"] \
          [--facts <file>] \
          [--extra-facts "<inline_triples>"] \
          [--graph <named_graph>] \
          [--full-proof]
```

**Goal** — A Nemo atom pattern. Variables return all provable bindings with proofs. Ground atoms return a yes/no proof.

```
# Ground check: "is this specific claim provable?"
ctx prove --goal 'reportsTo(<ex:Alice>, <ex:CEO>)'

# Existential: "who does Alice provably report to?"
ctx prove --goal 'reportsTo(<ex:Alice>, ?boss)'

# Complex: LLM defines an ad-hoc query predicate
ctx prove --goal 'answer(?person)' \
  --extra-rules 'answer(?p) :- inDepartment(?p, <ex:Engineering>), isManager(?p) .'
```

**Rules** — Two sources, combinable:
- `--rules org-hierarchy` — loads a named rule set from Postgres (curated, versioned, governed)
- `--rules rules.nemo` — loads from a file
- `--extra-rules "..."` — inline Nemo rules, appended to the loaded rule set. This is how the LLM composes ad-hoc reasoning on top of a curated base.

**Facts** — Three sources, combinable:
- `--graph ex:orgdata/` — references a named graph already in Oxigraph
- `--facts org-data.ttl` — loads triples from a file
- `--extra-facts '<ex:Alice> <ex:reportsTo> <ex:Bob> .'` — inline triples

All fact sources are merged for the proof attempt. File and inline facts are loaded transiently — they don't persist to Oxigraph unless explicitly imported via `ctx query`.

### Output

Default response — concise, structured for LLM consumption:

```json
{
  "provable": true,
  "goal": "reportsTo(<ex:Alice>, ?boss)",
  "bindings": [
    {
      "?boss": "ex:CEO",
      "proofId": "sha256:abc123...",
      "assumptions": ["ex:Alice ex:reportsTo ex:Bob", "ex:Bob ex:reportsTo ex:CEO"],
      "ruleChain": ["directReportsTo", "transitiveReportsTo"]
    }
  ]
}
```

With `--full-proof`: each binding includes the complete proof tree as specified in the Proof Object Specification.

Not provable:

```json
{
  "provable": false,
  "goal": "reportsTo(<ex:Alice>, <ex:CTO>)",
  "reason": "conclusion not entailed by given facts and rules"
}
```

### Trust model

The proof traces through every layer, and each layer carries a different trust level:

- **Base facts** — from Oxigraph or supplied files. Governed, highest trust.
- **Curated rules** — from Postgres rule store. Reviewed, versioned, high trust.
- **LLM-supplied rules** — via `--extra-rules`. Unreviewed, but provably correct *given the premises*. The proof honestly shows these rules being applied.
- **Goal** — just a selector, no trust implications.

The verification response can distinguish "this derivation used only curated rules" from "this derivation includes an LLM-supplied rule." The structural checker validates both equally — the proof is correct regardless of who wrote the rule — but the trust level of the answer depends on the provenance of its rules.

### Discovery: `ctx list` and `ctx describe`

Before calling `ctx prove`, the LLM needs to know what rule sets exist, what predicates they define, what base facts they require, and how to write a goal. This is the affordance surface — the system describing its own shape so the consumer can navigate it.

**`ctx list rules`** — Discover available rule sets:

```json
{
  "ruleSets": [
    {"name": "org-hierarchy", "description": "Organizational hierarchy reasoning"},
    {"name": "data-lineage", "description": "Data product lineage and dependency chains"},
    {"name": "access-policy", "description": "Role-based access control logic"}
  ]
}
```

**`ctx describe --rules org-hierarchy`** — Describe a rule set's affordances:

```json
{
  "ruleSet": "org-hierarchy",
  "description": "Organizational hierarchy — reporting chains, departments, management",
  "predicates": {
    "reportsTo": {
      "arity": 2,
      "args": ["person", "manager"],
      "description": "Direct or transitive reporting relationship",
      "derived": true,
      "requires": ["reportsTo (base facts)"]
    },
    "inDepartment": {
      "arity": 2,
      "args": ["person", "department"],
      "description": "Person belongs to department via reporting chain",
      "derived": true,
      "requires": ["reportsTo (base)", "headOf (base)"]
    },
    "isManager": {
      "arity": 1,
      "args": ["person"],
      "description": "Person has at least one direct report",
      "derived": true,
      "requires": ["reportsTo (base)"]
    }
  },
  "baseFacts": {
    "reportsTo": {
      "arity": 2,
      "args": ["person", "manager"],
      "description": "Direct reporting relationship (must be supplied)"
    },
    "headOf": {
      "arity": 2,
      "args": ["person", "department"],
      "description": "Department head assignment (must be supplied)"
    }
  },
  "examples": [
    {"goal": "reportsTo(<ex:Alice>, ?boss)", "description": "Who does Alice report to?"},
    {"goal": "isManager(?p)", "description": "Who are all the managers?"}
  ]
}
```

This gives the LLM everything it needs: `predicates` for what it can ask about, `baseFacts` for what facts it must supply, `requires` for the dependency chain between derived and base predicates, `args` for semantic argument names, and `examples` for syntax patterns. The LLM reads this once per rule set and reuses it across many `ctx prove` calls.

**LLM workflow:**

1. `ctx list rules` → discover available rule sets
2. `ctx describe --rules org-hierarchy` → read affordances
3. `ctx query "..."` or assemble facts from context → gather base facts
4. `ctx prove --goal '...' --rules org-hierarchy --facts gathered.ttl` → prove

Rule set descriptions are stored in Postgres alongside the rules. For the PoC, manually authored. Predicate names and arities are auto-extractable from Nemo rules; semantic descriptions and examples are human-authored annotations.

**Future note:** `ctx list` and `ctx describe` may be folded into a unified `ctx resolve` command as part of the hypermedia-inspired affordance surface from the pointer graph / HATEOAS design. In that model, `resolve` returns the available actions (provable predicates) and their input requirements (base facts) as a self-describing resource — the same pattern the context engine uses for enterprise domain navigation. The current split into `list` + `describe` is the PoC-pragmatic version of that pattern.

### Other subcommands

**`ctx query`** — SPARQL against Oxigraph. Fact retrieval, no proofs. The LLM uses this to gather facts before calling `ctx prove`.

```
ctx query "SELECT ?name ?role WHERE { ?p ex:name ?name ; ex:role ?role }"
```

**`ctx explain`** — Re-verify a cached proof.

```
ctx explain --proof-id sha256:abc123...
```

**`ctx code`** — Tree-sitter code analysis (see next section). Standalone, no RDF/proof involvement.

---

## Code Analysis (tree-sitter)

Ported from Chiasmus. Standalone mode — code analysis runs in-memory, does not touch the RDF graph or proof pipeline.

**Pipeline:** Source files → tree-sitter parse → AST walk via `LanguageAdapter` → `CodeFacts` structs → in-memory adjacency list → graph query → JSON result to stdout.

**Fact types extracted per file:**

```go
type Defines struct { File, Name, Kind string; Line int }
type Calls   struct { Caller, Callee string }
type Imports struct { File, Source string; Names []string }
type Exports struct { File, Name string }
type Contains struct { Parent, Child string }
```

**Graph algorithms (native Go, no Prolog):**

| Algorithm | What it answers | Implementation |
|-----------|----------------|----------------|
| Callers | Who calls function X? | Reverse adjacency lookup |
| Callees | What does function X call? | Forward adjacency lookup |
| Reachability | Can X reach Y? | BFS/DFS with visited set |
| Dead code | What's defined but never called? | No incoming edges + not entry point |
| Cycles | Are there circular dependencies? | Tarjan's SCC |
| Impact | What's affected if X changes? | Forward reachability from X |

**CLI subcommands:**

```
ctx code graph <path>              # Build and display call graph
ctx code callers <name>            # Who calls this function?
ctx code callees <name>            # What does this function call?
ctx code dead <path>               # Find unreachable code
ctx code cycles <path>             # Detect circular dependencies
ctx code reach <from> <to>         # Can from reach to?
ctx code impact <name>             # What's affected by changes to this?
```

**Language adapters:** One per language, ~100-200 lines each. Each implements `Extract(rootNode, filePath) → CodeFacts` by walking the tree-sitter AST for that language's grammar. Start with Go and TypeScript; add Python, Java as needed. `go-tree-sitter` (`github.com/smacker/go-tree-sitter`) handles grammar loading and AST traversal.

**Future enhancement (Path B):** `ctx code load <path> --into-graph` would serialize `CodeFacts` as RDF triples into Oxigraph, making code structure part of the enterprise knowledge graph. Datalog rules via Nemo could then span code and business context — e.g., "which data products are consumed by functions reachable from this API endpoint?" — with proof-traced answers. The `CodeFacts` structs are the pivot: they serialize to either Go adjacency lists (Path A, now) or N-Triples (Path B, later). This upgrade does not require changes to the code analysis pipeline itself, only an additional serialization target.

---

## Proof Verification: Two-Tier Architecture

The proof verification layer is the novel component. Nothing off-the-shelf provides this.

**PoC — Structural checker (Go):** A lightweight proof checker validates Nemo's JSON proof trees: (a) every leaf is a base fact present in the fact set supplied to `/prove` (the sidecar returns the merged fact set hash alongside the proof), (b) every internal node applies a rule from the rule set used for this proof attempt, (c) rule application is valid — body atoms unify with child conclusions, head matches node conclusion. Structurally simple: tree traversal with pattern matching. The checker doesn't *find* proofs — Nemo did that — it *verifies* they are well-formed.

**Phase 2 — Z3 proof checking:** For constraint proofs, the checker validates that named assertions in unsat cores are present in the constraint set, and optionally re-checks the core by calling Z3 with only the core assertions.

**Phase 3 — Formal verification (Lean 4):** For high-assurance use cases (regulated industries, audit), proof trees exported and verified in Lean 4 using Tantow's formalization. Machine-checked mathematical guarantee. Batch verification, not on the hot path.

---

## Proof Object Specification

**Format: JSON proof trees, produced by the Rust sidecar (our schema, not Nemo's).**

Nemo's native trace output is text, not JSON. The Rust sidecar (Oxigraph + Nemo) accesses Nemo's internal trace data structures and serializes them into this format. We own the schema. The Go CLI consumes it.

**Design principle:** The proof object is *evidence*. Verification is a *judgment* on that evidence. These are separate objects. An unverified proof tree is still a valid proof object — it just hasn't been checked yet.

### Proof Object (cached in Postgres, keyed by `id`)

```json
{
  "@context": "https://collibra.com/ns/proof/v1",
  "id": "sha256:abc123...",
  "type": "derivation",
  "conclusion": {
    "subject": "ex:Alice",
    "predicate": "ex:reportsTo",
    "object": "ex:CEO"
  },
  "factSources": {
    "graphs": ["ex:orgdata/"],
    "files": ["org-data.ttl"],
    "inline": true,
    "mergedHash": "sha256:def456...",
    "asOf": "2026-04-13T14:30:00Z"
  },
  "assumptions": [
    "ex:Alice ex:reportsTo ex:Bob",
    "ex:Bob ex:reportsTo ex:CEO"
  ],
  "rule": "transitiveReportsTo",
  "children": [
    {
      "type": "fact",
      "conclusion": "ex:Alice ex:reportsTo ex:Bob",
      "source": "org-data.ttl"
    },
    {
      "type": "derivation",
      "conclusion": "ex:Bob ex:reportsTo ex:CEO",
      "rule": "directReportsTo",
      "children": [
        {
          "type": "fact",
          "conclusion": "ex:Bob ex:reportsTo ex:CEO",
          "source": "ex:orgdata/"
        }
      ]
    }
  ]
}
```

Key design choices:

- **`type` discriminates `fact` vs `derivation`** instead of `null` rule. Cleaner for Go type switches.
- **`factSources`** records which fact sources were merged for this proof attempt: named graphs, files, and/or inline triples. `mergedHash` is a content hash of the merged fact set, enabling cache invalidation. Replaces the earlier `graphState` field which assumed a single named graph.
- **`source` on leaf facts** identifies where each base fact came from: a file path, a named graph URI, or `"inline"`. This supports mixed provenance — a single proof can trace through facts from different sources.
- **`assumptions`** is a flat list of all leaf facts, extracted from the tree. Enables cheap staleness checking: query the original sources for whether all assumptions still hold, without traversing the tree. **PoC note:** For the PoC, `assumptions` extraction is a nice-to-have. Just store the tree and traverse on demand. At scale this becomes expensive — a 10-deep derivation tree with fan-out 3 has ~59K leaf checks. The flat assumptions list makes staleness O(n) in assumptions rather than O(tree).
- **`@context`** enables JSON-LD compatibility. Postgres stores proof objects as JSONB, queryable via standard JSON operators.
- **No `verified` field on the proof.** Verification status lives in the response object (below).

### Verification Response (returned by `ctx explain` subcommand)

```json
{
  "proofId": "sha256:abc123...",
  "verified": true,
  "verifiedAt": "2026-04-13T14:31:00Z",
  "verifier": "go-checker-v1",
  "assuranceLevel": "structural",
  "stale": false,
  "invalidatedAssumptions": []
}
```

`assuranceLevel` values: `structural` (PoC — Go checker: tree well-formed, rules valid, leaves present in graph), `recheck` (Phase 2 — Z3 re-ran the unsat core independently), `formal` (Phase 3 — Lean 4: mathematically proven correct).

### Constraint Proof — Z3 (Phase 2)

Same envelope, different internals:

```json
{
  "@context": "https://collibra.com/ns/proof/v1",
  "id": "sha256:ghi789...",
  "type": "constraint",
  "conclusion": {
    "statement": "User ex:Alice is authorized to access ex:DataProduct_Revenue",
    "result": "sat"
  },
  "factSources": { "..." },
  "assumptions": [
    "ex:Alice ex:hasRole ex:Analyst",
    "ex:Analyst ex:grantedAccess ex:DataProduct_Revenue"
  ],
  "engine": "z3",
  "specHash": "sha256:spec...",
  "model": { "authorized": true },
  "unsatCore": null
}
```

### Composite Proof (Phase 2)

When an answer depends on both a Datalog derivation and a Z3 constraint check:

```json
{
  "@context": "https://collibra.com/ns/proof/v1",
  "id": "sha256:jkl012...",
  "type": "composite",
  "conclusion": "ex:Alice can access governed revenue data via ex:DataProduct_Revenue",
  "components": [
    { "ref": "sha256:abc123...", "type": "derivation", "role": "fact-derivation" },
    { "ref": "sha256:ghi789...", "type": "constraint", "role": "access-authorization" }
  ],
  "factSources": { "..." },
  "assumptions": ["union of component assumptions"]
}
```

Components are references, not embedded. The Go proof checker validates each independently and confirms composition consistency (same fact sources, no contradictory assumptions).

**Scope note:** Governance proofs (who accessed what, under what policy, with what masking applied) are explicitly deferred. They are operational audit trail events, not derivation trees, and belong in a separate system. They can reference proof objects by `id` when they need to justify a decision.

---

## Proof Storage

Proofs are generated on-demand per question, not pre-computed for every derived fact. Storage is optional caching, not a requirement.

**Proof cache (Postgres):** Proof objects stored as JSONB, keyed by content-addressed `id` (sha256 hash of the proof tree). When the same goal is asked against the same fact set, the cached proof can be returned without re-running Nemo. Cache invalidation is simple: if the merged fact set changes (different `factSources.mergedHash`), cached proofs don't apply.

**Persistent knowledge graph (Oxigraph):** The sidecar's Oxigraph instance stores persistent enterprise facts that can be referenced by `ctx prove` requests. Facts can be loaded via `ctx query` (SPARQL INSERT) or bulk import. The LLM can also supply ad-hoc facts directly in the `ctx prove` request that are loaded transiently for the proof attempt without persisting to the graph.

**No RDF-star provenance required for PoC.** The batch materialization model (where every derived fact needed inline provenance annotations) is replaced by on-demand proof generation. RDF-star provenance on derived facts becomes a Phase 4 concern for pre-materialized knowledge graphs at enterprise scale.

---

## Data Flows

**Prove (primary interaction):**

1. LLM has gathered facts from enterprise sources and wants to verify a conclusion
2. LLM calls `ctx prove --goal 'reportsTo(<ex:Alice>, <ex:CEO>)' --facts facts.ttl --rules org-hierarchy`
3. Go CLI sends facts + rules + goal to Rust sidecar `/prove` endpoint
4. Sidecar loads facts into a transient Nemo session, applies rules with tracing enabled
5. If the conclusion is derivable: sidecar returns the answer + JSON proof tree
6. If not derivable: sidecar returns `{"provable": false, "reason": "conclusion not entailed by given facts and rules"}`
7. Go proof checker validates the proof tree (structural check), returns verification response
8. Optionally: proof cached in Postgres keyed by content hash

**Query (fact retrieval):**

1. LLM needs facts from the persistent knowledge graph
2. LLM calls `ctx query "SELECT ?name ?role WHERE { ?p ex:name ?name ; ex:role ?role }"`
3. Go CLI sends SPARQL to sidecar, returns results as JSON
4. LLM uses these facts as input to a subsequent `ctx prove` call

**Explain (proof inspection):**

1. LLM or user wants to inspect a previously cached proof
2. Calls `ctx explain --proof-id sha256:abc123...`
3. Go CLI fetches proof from Postgres, runs structural verification, returns proof tree + verification response

**Constraint verification (Phase 2):**

1. User runs `ctx solve --template access-check --user ex:Alice --resource ex:DataProduct_Revenue`
2. Go CLI selects verification template, fills slots with context from Oxigraph
3. Z3 evaluates SMT-LIB2 spec with `sat.euf=true` and `solver.proof.check=true`
4. Returns sat/unsat + model/core + proof log
5. Go proof checker validates Z3 output, optionally caches in Postgres

---

## Go Translation from Chiasmus

The TypeScript-to-Go port of Chiasmus components is straightforward:

| Chiasmus Component | Go Equivalent | Complexity | Phase |
|---|---|---|---|
| MCP server shell (`mcp-server.ts`) | `cobra` CLI with subcommands | Low | PoC |
| Tau Prolog | **Replaced by Nemo** (Rust sidecar) + native Go graph algorithms | Medium | PoC |
| Tree-sitter parsing | `go-tree-sitter` | Low | PoC |
| Z3 WASM integration | Z3 C API via cgo (faster) | Medium (build complexity) | Phase 2 |
| Template system (`{{SLOT:name}}`) | `fmt.Sprintf` + Postgres | Low | Phase 2 |
| `lintSpec` validation | Direct port of string validation | Low | Phase 2 |
| `correctionLoop` feedback | Direct port of control flow | Low | Phase 2 |

**Key architectural decision:** Chiasmus uses Prolog for six graph operations (callers, callees, reachability, dead-code, cycles, impact). These become native Go algorithms on adjacency lists for code-analysis use cases, while Nemo (in the Rust sidecar) handles the broader Datalog-over-RDF reasoning with proof tracing. In Phase 2, the Go Prolog library (`github.com/ichiban/prolog`) may serve as fallback for user-submitted Prolog in the `ctx verify` tool.

---

## Go Dependency Map

| Component | Library | Maturity | Phase |
|-----------|---------|----------|-------|
| CLI framework | `github.com/spf13/cobra` | Mature, standard Go CLI | PoC |
| Datalog (Nemo) | Embedded in Rust sidecar | Active, Rust, open-source | PoC |
| RDF store (Oxigraph) | Embedded in Rust sidecar, HTTP SPARQL API | Active, Rust, SPARQL 1.1 compliant | PoC |
| Tree-sitter | `github.com/smacker/go-tree-sitter` | Mature | PoC |
| Postgres | `github.com/jackc/pgx` | Production-grade; proof objects (JSONB), templates, rules | PoC |
| Graph algorithms | Go stdlib (maps, slices, `container/heap`) | Hand-rolled | PoC |
| SPARQL client | `github.com/knakk/sparql` or `net/http` | Lightweight | PoC |
| Z3 SMT solver | `github.com/aclements/go-z3` or Z3 C API via cgo | Mature (Z3); Go bindings less tested | Phase 2 |
| Prolog (fallback) | `github.com/ichiban/prolog` | Active, ISO-compliant | Phase 2 |
| Lean 4 toolchain | `lean4` + CertifyingDatalog formalization | Research-grade | Phase 3 |
| MCP server | `github.com/mark3labs/mcp-go` | Active, production use | Phase 3 |

---

## Phases

### PoC — On-demand formal verification for LLM reasoning + code analysis

**Goal:** An LLM can call `ctx prove` to check whether a conclusion follows provably from a set of facts and rules. The service returns a verified answer with a machine-checkable proof, or a clear "cannot prove." Code analysis works standalone.

**In scope:**
- `ctx prove` — Given facts + rules + goal, attempt Datalog derivation with proof tracing. Return answer + proof tree, or "not provable." Primary interaction.
- `ctx list` / `ctx describe` — Discovery: list available rule sets, describe a rule set's predicates, base fact requirements, and goal examples. The affordance surface the LLM reads before calling `ctx prove`.
- `ctx query` — SPARQL queries against Oxigraph for fact retrieval. LLM uses this to gather facts before calling `ctx prove`.
- `ctx explain` — Fetch a cached proof by ID, re-verify with Go proof checker, return verification response.
- `ctx code` — All six graph analysis operations (callers, callees, reachability, dead-code, cycles, impact) via tree-sitter + native Go graph algorithms.
- Go proof checker — Structural validation of Nemo proof trees (leaves are real facts, rules are valid, applications are correct).
- Rust sidecar — Oxigraph + Nemo in a single process, exposing `/prove`, `/query`, `/describe` HTTP endpoints.
- Proof caching — Optional caching of proof objects in Postgres JSONB for repeated queries.

**Stack:** Go (cobra CLI) + Rust sidecar (Oxigraph + Nemo) + Postgres + tree-sitter

### Phase 2 — Z3 constraint verification + template system

**Goal:** Formal constraint checking ("is this policy consistent?", "can this user access this data product?", "prove no function reaches the database without auth") with proof logging.

**Adds:**
- `ctx solve` — Template-based Z3 constraint verification with proof logs
- `ctx verify` — User-submitted SMT-LIB2 or Prolog verification (Go Prolog fallback for arbitrary queries)
- Z3 via cgo with `sat.euf=true` and `solver.proof.check=true`
- Constraint proof objects (sat/unsat + model/core + proof log) stored in Postgres alongside derivation proofs
- Composite proof format for answers that depend on both Datalog derivation and Z3 constraint checking
- Template & normalization recipe system (Chiasmus's `{{SLOT:name}}` pattern)
- `lintSpec` pre-solver validation
- `correctionLoop` feedback for iterative spec repair
- Code property verification via Z3 (e.g., "no path from X to Y without passing through Z" encoded as SMT constraints)

**New dependencies:** `go-z3` (cgo), `ichiban/prolog` (Go Prolog fallback)

**Opens to resolve before Phase 2:**
- Z3 proof size — benchmark proof generation overhead for the specific constraint patterns the context engine will use
- Dual-solver proof composition — when an answer depends on both Nemo and Z3, how do the two proof objects compose? Stored separately with a composite wrapper, or merged?
- cgo build complexity — Z3 C bindings add cross-compilation friction

### Phase 3 — Lean 4 formal verification + MCP integration

**Goal:** Machine-checked mathematical guarantees for high-assurance environments. Agent-facing interface.

**Adds:**
- Lean 4 proof export — proof trees from Nemo translated to Lean 4's formalization (based on Tantow's CertifyingDatalog work)
- Lean 4 batch verification — formal proof checking as an offline certification process
- `formal` assurance level in verification responses
- MCP server wrapper over the CLI — thin layer exposing `ctx` subcommands as MCP tools for agent integration
- Code facts → RDF (Path B) — `ctx code load --into-graph` serializes code structure as RDF triples into Oxigraph, enabling cross-domain Datalog rules with proof tracing

**New dependencies:** Lean 4 toolchain, `mcp-go` SDK

**Opens to resolve before Phase 3:**
- Lean 4 verification latency — practical for on-demand verification, or batch-only?
- Nemo → Lean 4 proof format translation — Tantow's pipeline uses Python scripts; need Rust or Go equivalent
- MCP protocol surface design — which `ctx` subcommands map to MCP tools, what's the input/output schema for agent consumption

### Phase 4 — Batch materialization, governance proofs + enterprise scale

**Goal:** Pre-computed proof-carrying knowledge graph for enterprise scale. Verifiable audit trails for regulated industries.

**Adds:**
- `ctx materialize` — Batch materialization: pre-derive all consequences of rules over the full knowledge graph, store derived facts with RDF-star inline provenance, cache all proof trees
- RDF-star provenance annotations on derived facts (Tier 1/2/3 metadata encoding from earlier iterations of this brief)
- Named graph partitioning (ex:base/ vs ex:derived/) for SPARQL-level distinction of base vs derived facts
- Governance proof objects — who accessed what, under what policy, with what masking applied. Operational audit trail events that reference derivation/constraint proofs by ID
- Incremental materialization — when base facts change, incrementally update derived facts and invalidate stale proofs rather than full re-materialization
- `assumptions` extraction and staleness monitoring — the flat assumptions list on proof objects, with Postgres queries for detecting when base facts have changed
- Scale target: 100K+ governed assets, 500K+ relationships, <3s materialization with proof tracing

**Biggest risk:** Incremental materialization. Nemo does batch. RDFox has incremental but no proof output and is closed-source. This may require contributing incremental support upstream to Nemo or implementing a delta-tracking layer in the sidecar.

---

## Open Questions (PoC scope)

1. **Nemo trace stability — INVESTIGATED, RESOLVED**: Nemo's trace output is **not a stable documented JSON API**. The actual pipeline has three layers:
   - Nemo's `--trace` CLI flag (introduced v0.4.0) outputs derivation trees as **text to console**, not structured JSON. The trace can target specific atoms (e.g., `--trace 'p(42)'`) or read targets from a file (`--trace-input-file`).
   - The Tantow/CertifyingDatalog pipeline uses **Python conversion scripts** to transform Nemo's text output into a custom JSON format consumed by the Lean 4 checker. The JSON schema is defined by the CertifyingDatalog project ([github.com/knowsys/CertifyingDatalog](https://github.com/knowsys/CertifyingDatalog) v0.2.0), not by Nemo itself.
   - The authors explicitly note limitations: "Database facts are not part of our JSON representation. Instead, we interpret nodes in proof trees or graphs as database facts if they do not have any predecessors. For production use, an explicit representation of the assumed facts would be preferable."
   - The JSON format supports three proof representations: trees (T), unordered graphs (G), and ordered graphs (O). Ordered graphs are most compact; trees can be exponentially larger.
   
   **Resolution:** The Rust sidecar architecture (decided for PoC) resolves this. Nemo is embedded as a library in the sidecar alongside Oxigraph, giving direct access to internal trace data structures. The sidecar exposes a stable JSON proof API that the Go CLI consumes — we control the contract. No dependency on Nemo's CLI text format or the CertifyingDatalog Python scripts. The remaining open is implementing the Rust code that walks Nemo's internal trace structures and serializes them to our proof object JSON schema.

2. **On-demand reasoning latency**: The `ctx prove` interaction runs Nemo per-question, not as a batch pre-computation. For small fact sets supplied by the LLM (hundreds to low thousands of facts), this should complete in milliseconds. For questions that reference the full persistent graph (tens of thousands of facts), reasoning time depends on rule complexity — simple classification rules stay under 1 second, deep transitive closure may take several seconds. Need to benchmark the sidecar's `/prove` endpoint with representative question/fact-set sizes.

3. **Sidecar HTTP API surface — RESOLVED**: The Tool Interface section defines the contract. `/prove` accepts facts via three combinable modes: `--graph` (named graph reference), `--facts` (file), `--extra-facts` (inline triples). Rules via `--rules` (named set or file) and `--extra-rules` (inline). `/query` passes SPARQL through to Oxigraph. The remaining implementation detail is the HTTP request/response encoding of these CLI flags (likely a JSON POST body mirroring the flag structure).

---

## Key Terms

- **EDB**: Extensional Database — base facts (the RDF knowledge graph)
- **IDB**: Intensional Database — facts derived by applying rules to the EDB
- **Proof object / certificate**: machine-checkable witness that a derived fact follows from EDB and rules
- **MLKH**: Multi-Layer Knowledge Hypergraph — the context engine's ontology model
- **OWL-RL**: OWL 2 profile implementable as Datalog rules
- **RDF-star**: W3C extension (now RDF 1.2) allowing statements about statements (quoted triples)
- **Unsat core**: Z3 output identifying the minimal set of conflicting assertions
- **MCP**: Model Context Protocol — potential future integration surface for agent ↔ tool communication; deferred in favor of CLI for PoC
- **Nemo**: Rust-based Datalog engine with proof tracing (TU Dresden)
- **Oxigraph**: Rust-based SPARQL graph database with RDF-star support

---

## References

- Tantow (2025). "Verifying Datalog Reasoning with Lean." ITP 2025, LIPIcs vol. 352. — *Formalizes Datalog proof checking in Lean 4, validates Nemo output*
- Gerlach, Ivliev, Méndez, Meusel, Dachselt, Krötzsch (2024). "EvonNemo: A Symbiosis of Datalog Tracing and Proof Tree Visualization." XLoKR 2024. — *Nemo proof tracing architecture*
- Ivliev, Gerlach, Meusel, Steinberg, Krötzsch (2024). "Nemo: Your Friendly and Versatile Rule Reasoning Toolkit." KR 2024. — *Nemo system paper*
- Ivliev, Krötzsch, Marx (2026). "SPARQLing Datalog for Rule-Based Reasoning over Large Knowledge Graphs." ESWC 2026. — *Nemo + SPARQL integration, forthcoming*
- Zhao, Subotić, Raghothaman, Scholz (2020). "Debugging Large-scale Datalog: A Scalable Provenance Evaluation Strategy." ACM TOPLAS 42(2). — *Soufflé provenance, 1.31× overhead*
- Böhme (2009). "Proof Reconstruction for Z3 in Isabelle/HOL." — *Z3 proof format, Isabelle reconstruction*
- Z3 Proof Logs: microsoft.github.io/z3guide/programming/Proof%20Logs/ — *v4.12.0+ proof logging*
- Z3 Internals: z3prover.github.io/papers/z3internals.html — *Proof log architecture*
- Oxigraph: docs.rs/oxigraph — *SPARQL store API, RDF-star support*
- Chiasmus: github.com/yogthos/chiasmus — *Reference architecture for formal verification via MCP (we use CLI instead)*
- Sotnikov (2026). "Giving LLMs a Formal Reasoning Engine for Code Analysis." yogthos.net — *Chiasmus design rationale*
