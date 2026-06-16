# Spike Report: Proof Trace Extraction from Nemo

**Bead:** sauce-roe  
**Date:** 2026-04-13  
**Status:** Complete — approach validated

## Objective

Extract proof traces from the Nemo Datalog engine and serialize them as JSON proof trees matching the schema defined in `docs/proof-schema.md`.

## Approach: Direct Nemo Tracing API

Nemo (TU Dresden) ships a built-in tracing module at `nemo::execution::tracing`. After reasoning completes, the engine exposes:

```rust
engine.trace(facts: Vec<Fact>) -> Result<(ExecutionTrace, Vec<TraceFactHandle>), Error>
```

This returns an `ExecutionTrace` DAG. For each traced fact, calling `trace.tree(handle)` produces an `ExecutionTraceTree`:

```rust
enum ExecutionTraceTree {
    Fact(GroundAtom),                                    // leaf: base fact
    Rule(TraceTreeRuleApplication, Vec<ExecutionTraceTree>),  // internal: rule fired
}
```

This maps directly to our proof tree schema:
- `ExecutionTraceTree::Fact` → `{"type": "fact", "conclusion": "...", "source": "inline"}`
- `ExecutionTraceTree::Rule` → `{"type": "derivation", "conclusion": "...", "rule": "...", "children": [...]}`

**No alternative approaches were needed.** The direct API works cleanly. Instrumented rule rewriting, explanation APIs, and iterative query reconstruction (listed in the bead description as fallbacks) were not required.

## Validation

The transitive-closure proof tree validates correctly:

```
ancestor(alice, carol)          [derivation]
├── parent(alice, bob)          [fact: inline]
└── ancestor(bob, carol)        [derivation]
    └── parent(bob, carol)      [fact: inline]
```

- Rust sidecar: 13 tests pass (3 new proof-tree tests)
- Go types: `SidecarProveResponse` deserializes the sidecar JSON correctly
- Go checker: validates the proof tree against known facts and rules

## Implementation Details

### Sidecar changes (`prove-sidecar/src/prove.rs`)

1. Added `ProofNode` struct matching Go `proof.Node` JSON schema
2. Added `trace_tree_to_proof_node()` to convert Nemo's `ExecutionTraceTree` → `ProofNode`
3. Added `extract_proof_tree()` — parses goal as `Fact`, calls `engine.trace()`, converts tree
4. Extended `ProveResponse` with optional `proof` field (omitted when not provable)
5. After confirming `proved=true`, extracts proof trace; logs warning if extraction fails but still returns `proved=true`

### Go changes (`internal/proof/types.go`)

Added `SidecarProveResponse` type to deserialize the sidecar's JSON response shape.

### Borrow management

The `engine.predicate_rows()` iterator holds a mutable borrow on the engine. Proof tracing also needs `&mut engine`. Solution: scoped the rows check in a block so the borrow drops before tracing.

## Limitations

1. **Nemo global state**: The `NEMO_LOCK` mutex serializes all Nemo invocations. Tracing adds a second engine call per proved goal, increasing lock hold time.

2. **Nightly Rust**: Nemo requires unstable features (`slice_swap_unchecked`). Pinned to `nightly-2025-09-14`.

3. **!Send futures**: Nemo's async API produces `!Send` futures, requiring a dedicated `current_thread` runtime per invocation.

4. **Rule names**: Nemo rules are unnamed by default. The proof tree uses the full rule text (e.g., `ancestor(?X, ?Y) :- parent(?X, ?Y) .`) as the rule identifier. Named rules (via Nemo's `@rule` annotation) would use the name instead.

5. **Variable goals**: Proof extraction only works for ground goals. For existential/variable goals, the sidecar confirms provability but cannot extract a specific proof tree (would need to identify which binding to trace).

6. **Source attribution**: All facts are currently tagged `source: "inline"`. When Oxigraph named graph integration lands, facts from SPARQL queries will need proper graph URI attribution.

7. **Private API surface**: `TraceTreeRuleApplication::to_derived_atom()` is private in Nemo. We replicate its logic (clone head atom, apply substitution, format). This is fragile if Nemo's internals change.

8. **Proof tree size**: Serialized proof trees are bounded by `MAX_PROOF_DEPTH` (100) and `MAX_PROOF_NODES` (10,000). Trees exceeding these limits are truncated with a synthetic `{"type": "truncated"}` node. However, Nemo's own `trace_recursive` is itself recursive and will stack-overflow on chains deeper than ~150 (debug mode) before our guard applies. This is an upstream limitation.

9. **`derived_conclusion` regression risk**: We replicate `TraceTreeRuleApplication::to_derived_atom()` since it's private. A multi-predicate regression test verifies the output matches goals exactly, but this is only as good as the test coverage. Pinned to the vendored Nemo commit.

## Risks for Production

- **Performance**: Tracing re-walks the derivation after reasoning. For large programs this could be significant. Mitigation: the 30-second timeout covers both reasoning and tracing.
- **Memory**: `ExecutionTraceTree` clones rules and substitutions at every node. Mitigated by `MAX_PROOF_NODES` (10,000) truncation limit.
- **Nemo stability**: Vendored with local patches. Upstream changes require manual re-patching.
- **Nemo stack overflow**: Deep derivation chains (>150 levels in debug) overflow Nemo's own async recursion. No mitigation short of increasing thread stack size or patching Nemo to use iterative tracing.

## Investigated Concerns

1. **Does `Fact::parse` reject variable-containing strings?** Yes — confirmed by test. `Fact::parse("ancestor(alice, ?Y)")` returns a parse error. No risk of silently treating variables as constants and producing misleading proof trees. The error is caught, logged, and the response returns `proved=true, proof=null`.

2. **`trace.tree(handles[0])` returns one arbitrary proof — intended?** Yes. Nemo's `trace_recursive` finds the first valid derivation path by walking rule history. It does not enumerate all possible proofs. For "show the user *a* proof that the conclusion holds," one valid derivation is correct. Enumerating all proofs or finding the shortest proof would require a different API (not needed for Phase 1).

3. **Can `head()[head_index]` panic on out-of-bounds?** No. `TraceTreeRuleApplication` is constructed by Nemo's own `trace_recursive`, which iterates `rule.head().iter().enumerate()` and only creates the application after successful unification at a valid index. `head_index` is always within bounds by construction.

## Go/No-Go Recommendation

**Go.** The direct tracing API works reliably for the transitive-closure use case. The approach is sound for Phase 1 (inline facts, ground goals). Limitations are well-understood and addressable in later phases.
