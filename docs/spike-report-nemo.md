# Spike Report: Nemo + Oxigraph — Go/No-Go

**Bead:** sauce-7ti  
**Date:** 2026-04-13  
**Verdict:** **GO** — all three gate questions pass

## Gate Questions

### Q1: Can Nemo + Oxigraph coexist? — PASS

Both libraries coexist in a single Rust binary (`prove-sidecar`). Oxigraph 0.5 provides an in-memory RDF/SPARQL store; Nemo (vendored from TU Dresden) provides Datalog reasoning with proof tracing. They share no global state with each other.

**Evidence:**
- `prove-sidecar` compiles and runs with both dependencies (`Cargo.toml`)
- `/health` endpoint reports both `oxigraph_ready` and `nemo_ready` independently
- 17 integration tests pass with both initialized

**Caveats:**
- Nemo requires nightly Rust (`slice_swap_unchecked`), pinned to `nightly-2025-09-14`
- Nemo is vendored with local patches for spargebra 0.4.6 compatibility
- Nemo's global `TimedCode` singleton requires serialization via `NEMO_LOCK` mutex

### Q2: Can we load facts, apply rules, query derivations? — PASS

The `POST /prove` endpoint accepts `{facts, rules, goal}`, loads them into Nemo, runs forward-chaining Datalog reasoning, and checks whether the goal is derivable. Ground goals check exact row matches; variable/existential goals check for any binding.

**Evidence:**
- Transitive ancestor: `parent(alice,bob) + parent(bob,carol)` → `ancestor(alice,carol)` proved ✓
- Not-provable: `ancestor(alice,dave)` correctly returns `proved: false` ✓
- Empty facts: correctly not provable ✓
- Direct fact (no rules): base fact proved without rule application ✓
- Variable goals: `ancestor(alice, ?Y)` checks existential provability ✓
- Input hardening: 256KB size limit, 30s timeout, `@import/@source/@export/@trace` sanitization

**Caveats:**
- Nemo's async API is `!Send` — requires a dedicated `current_thread` runtime per invocation
- Zero-arity atoms require explicit parentheses (`wet()` not `wet`)
- All Nemo calls serialized through a global mutex (throughput bottleneck under load)

### Q3: Can we extract proof trees? — PASS

Nemo ships a built-in tracing module (`nemo::execution::tracing`). After reasoning, `engine.trace(vec![goal_fact])` returns an `ExecutionTrace` DAG, and `trace.tree(handle)` produces a recursive `ExecutionTraceTree` that maps directly to our JSON proof schema.

**No fallback approaches were needed.** Instrumented rule rewriting, explanation APIs, and iterative query reconstruction were not required.

**Evidence:**
- Transitive-closure proof tree serializes correctly to JSON schema
- Direct-fact proof produces a single leaf node
- 3-level transitive closure (alice→bob→carol→dave) produces correct depth-4 tree
- Go `SidecarProveResponse` deserializes sidecar JSON; checker validates tree
- `derived_conclusion` regression test covers multiple predicates/arities

**Caveats:**
- Proof extraction only works for ground goals (variable goals return `proved=true, proof=null`)
- Rule names fallback to full rule text when unnamed (e.g., `ancestor(?X, ?Y) :- parent(?X, ?Y) .`)
- `TraceTreeRuleApplication::to_derived_atom()` is private; we replicate its logic
- Proof trees bounded by `MAX_PROOF_DEPTH=100` / `MAX_PROOF_NODES=10,000` with truncation
- Nemo's own `trace_recursive` stack-overflows on chains >150 levels (debug mode)

## Architecture Validated

```
POST /prove {facts, rules, goal}
  → sanitize input, parse goal
  → build Nemo program (facts + rules + @output)
  → load_string() → reason() → predicate_rows() [check provability]
  → engine.trace() → trace.tree() [extract proof]
  → convert ExecutionTraceTree → ProofNode JSON
  → {proved: true, goal: "...", proof: {type, conclusion, rule, children, source}}
```

## Test Coverage Summary

| Component                            | Tests       | Coverage                                                                                                                                                                                                                 |
|--------------------------------------|-------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Rust sidecar (`prove_test.rs`)       | 17          | Provable, not-provable, empty facts, direct fact, malformed goal, variable goals, duplicate @output, zero-arity, proof tree shape, derived_conclusion regression, depth guard, 3-level depth, variable goal + proof null |
| Go proof types (`types_test.go`)     | 9           | Node traversal, Object construction, deterministic ID, round-trip JSON, ProveResult variants                                                                                                                             |
| Go checker (`checker_test.go`)       | 17 subtests | All violation codes, deep paths, edge cases                                                                                                                                                                              |
| Go sidecar deser (`sidecar_test.go`) | 3           | Proof response, not-provable, direct fact                                                                                                                                                                                |

## What's Unblocked

With the spike passing, the following beads are now ready:

- **sauce-dua** (P1): Server-side prover client + API endpoint — wire Go HTTP client to sidecar
- **sauce-5tz** (P2): tree-sitter integration + CodeFacts types
- **sauce-p89** (P2): Rule store schema + Postgres persistence

## Known Risks for Phase 2+

1. **Nemo throughput**: Global mutex serialization limits to one proof at a time. Acceptable for PoC; needs connection pooling or process-per-request for production.
2. **Nemo stability**: Vendored with patches. Upstream updates require manual re-patching of the `Lateral` variant in `sparql/queries.rs`.
3. **Nightly Rust**: Unstable features pin us to a specific nightly. Breakage possible on toolchain updates.
4. **Oxigraph integration**: Oxigraph is initialized but not yet wired for SPARQL fact loading (sauce-55l). Named graph fact attribution (`source` field) depends on this.
5. **Rule management**: Rules are currently inline strings. Rule store (sauce-p89) needed for versioning, discovery, and named rule sets.
