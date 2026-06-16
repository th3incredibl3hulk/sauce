# Proof Tree Schema

Reference documentation for the proof tree JSON schema used between the Rust reasoning sidecar and the Go verification/API layer.

Go types: `poc/graph/internal/proof/types.go`

## Overview

A proof tree is a recursive structure:
- **Fact nodes** (leaves) — base facts supplied as input
- **Derivation nodes** (internal) — rule applications whose children prove the rule's body

The tree is wrapped in an **Object** envelope carrying metadata about the proof attempt.

## Node

```json
{
  "type": "fact" | "derivation",
  "conclusion": "<atom string>",
  "source": "<origin>",         // fact only
  "rule": "<rule name>",        // derivation only
  "children": [<Node>, ...]     // derivation only
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `type` | `"fact"` or `"derivation"` | yes | Discriminator |
| `conclusion` | string | yes | The atom this node proves (Datalog atom syntax) |
| `source` | string | fact only | Where the fact came from: file path, named graph URI, or `"inline"` |
| `rule` | string | derivation only | Name of the rule that fired |
| `children` | array of Node | derivation only | Sub-proofs satisfying the rule body |

## Object (envelope)

```json
{
  "@context": "https://collibra.com/ns/proof/v1",
  "id": "sha256:<hex>",
  "factSources": { ... },
  "assumptions": ["<atom>", ...],
  "tree": <Node>
}
```

| Field | Type | Description |
|-------|------|-------------|
| `@context` | string | JSON-LD context URI (fixed) |
| `id` | string | Content-addressed SHA-256 hash of the tree JSON |
| `factSources` | FactSources | Which fact sources were merged for this proof |
| `assumptions` | array of string | Flat list of all leaf facts (extracted from tree) |
| `tree` | Node | Root of the proof tree |

### FactSources

```json
{
  "graphs": ["ex:orgdata/"],
  "files": ["org-data.ttl"],
  "inline": true,
  "mergedHash": "sha256:<hex>",
  "asOf": "2026-04-13T14:30:00Z"
}
```

| Field | Type | Description |
|-------|------|-------------|
| `graphs` | array of string | Named graphs referenced in Oxigraph |
| `files` | array of string | File paths loaded as facts |
| `inline` | boolean | Whether inline facts were supplied |
| `mergedHash` | string | Content hash of the merged fact set (for cache invalidation) |
| `asOf` | string (RFC 3339) | When the facts were assembled |

## ProveResult

Returned by `POST /api/v1/prove`:

```json
{
  "provable": true,
  "goal": "ancestor(alice, carol)",
  "verdict": "proved",
  "proof": { <Object> }
}
```

Not provable:

```json
{
  "provable": false,
  "goal": "ancestor(alice, dave)",
  "verdict": "not_proved",
  "reason": "conclusion not entailed by given facts and rules"
}
```

## Worked Example

Given facts and rules:

```
parent(alice, bob).
parent(bob, carol).

directAncestor:    ancestor(X, Y) :- parent(X, Y).
transitiveAncestor: ancestor(X, Y) :- parent(X, Z), ancestor(Z, Y).
```

Goal: `ancestor(alice, carol)`

Proof tree (visual):

```
ancestor(alice, carol)          [derivation: transitiveAncestor]
├── parent(alice, bob)          [fact: inline]
└── ancestor(bob, carol)        [derivation: directAncestor]
    └── parent(bob, carol)      [fact: inline]
```

Full JSON output:

```json
{
  "@context": "https://collibra.com/ns/proof/v1",
  "id": "sha256:aab3b6f8526ae8ea18fa709d82520e5e5ce06f6217fa9b50d0574f918920abbd",
  "factSources": {
    "inline": true,
    "mergedHash": "sha256:factsabc",
    "asOf": "2026-04-13T14:30:00Z"
  },
  "assumptions": [
    "parent(alice, bob)",
    "parent(bob, carol)"
  ],
  "tree": {
    "type": "derivation",
    "conclusion": "ancestor(alice, carol)",
    "rule": "transitiveAncestor",
    "children": [
      {
        "type": "fact",
        "conclusion": "parent(alice, bob)",
        "source": "inline"
      },
      {
        "type": "derivation",
        "conclusion": "ancestor(bob, carol)",
        "rule": "directAncestor",
        "children": [
          {
            "type": "fact",
            "conclusion": "parent(bob, carol)",
            "source": "inline"
          }
        ]
      }
    ]
  }
}
```

## Design Decisions

1. **Tree nested under `tree` key** — the brief inlines root node fields at the envelope level, but separating them produces cleaner Go types (no struct embedding ambiguity) and clearer JSON (metadata vs. proof structure are visually distinct).

2. **String conclusions** — for the PoC, conclusions are Datalog atom strings (`ancestor(alice, carol)`). The brief shows structured RDF-style conclusions for Phase 4. The string form is simpler and matches what Nemo actually produces.

3. **Content-addressed ID** — SHA-256 of the canonical tree JSON (just the tree, not the envelope). Same tree always produces the same ID regardless of when or how the proof was requested.

4. **Assumptions extracted from tree** — the flat `assumptions` list is derived from the tree's leaves. For the PoC this is computed on construction. At scale (Phase 4), storing it avoids O(tree) traversal for staleness checks.
