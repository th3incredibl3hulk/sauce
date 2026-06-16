# Proof Object Schema

Reference for the proof object JSON format produced by the Rust sidecar and cached in Postgres.

The sidecar accesses Nemo's internal trace data structures and serializes them into this schema. The Go CLI owns consumption. Postgres stores proof objects as JSONB, queryable via standard JSON operators, keyed by `id` (sha256 content hash).

## Design Principles

- **Proof object = evidence.** Verification = judgment on evidence. These are separate objects. An unverified proof tree is still valid — it just hasn't been checked yet.
- **`type` discriminates `fact` vs `derivation`** instead of null-checking `rule`. Clean for Go type switches.
- **`factSources`** captures what was merged for this proof attempt (graphs, files, inline). `mergedHash` enables cache invalidation.
- **`assumptions`** is a flat list of all leaf facts extracted from the tree. Cheap staleness check without traversing the full tree. (PoC: nice-to-have — store the tree, traverse on demand. At scale, the flat list makes staleness O(n) in assumptions.)
- **No `verified` field on the proof.** Verification status lives in the Verification Response, not the proof object.

---

## Derivation Proof Object

Produced by Nemo-backed `/prove` calls.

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

### Field reference

| Field | Type | Description |
|-------|------|-------------|
| `@context` | string | JSON-LD context URI |
| `id` | string | Content-addressed sha256 of the canonical proof JSON |
| `type` | `"derivation"` \| `"fact"` \| `"constraint"` \| `"composite"` | Discriminator |
| `conclusion` | object | The fact or atom this proof establishes |
| `factSources.graphs` | string[] | Named graph URIs queried from Oxigraph |
| `factSources.files` | string[] | File paths loaded as transient facts |
| `factSources.inline` | bool | Whether inline `--extra-facts` were supplied |
| `factSources.mergedHash` | string | sha256 of the merged fact set |
| `factSources.asOf` | ISO8601 | Timestamp of fact snapshot |
| `assumptions` | string[] | Flat list of all leaf (base) facts in the tree |
| `rule` | string | Name of the Datalog rule applied at this node |
| `children` | ProofNode[] | Sub-derivations or base facts that support this node |

### ProofNode (leaf — type: "fact")

```json
{
  "type": "fact",
  "conclusion": "ex:Alice ex:reportsTo ex:Bob",
  "source": "org-data.ttl"
}
```

`source` is one of: a file path, a named graph URI (`ex:orgdata/`), or `"inline"`.

---

## Constraint Proof Object (Phase 2)

Produced by Z3-backed constraint verification.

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

`result` is `"sat"` or `"unsat"`. For `"unsat"`, `unsatCore` is a list of the conflicting assertions.

---

## Composite Proof Object (Phase 2)

When an answer depends on both Datalog derivation and Z3 constraint check. Components are references, not embedded.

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
  "assumptions": ["...union of component assumptions..."]
}
```

The Go proof checker validates each component proof independently, then confirms composition consistency (same `mergedHash`, no contradictory assumptions).

---

## Verification Response

Returned by `ctx explain --proof-id <id>`. Separate from the proof object.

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

### `assuranceLevel` values

| Value | Phase | Description |
|-------|-------|-------------|
| `structural` | PoC | Go checker: tree is well-formed, rules are valid, leaves present in merged fact set |
| `recheck` | Phase 2 | Z3 re-ran the unsat core independently |
| `formal` | Phase 3 | Lean 4 machine-checked proof via CertifyingDatalog (Tantow ITP 2025) |

### Staleness

`stale: true` means at least one assumption in the flat `assumptions` list no longer holds in its named source graph. `invalidatedAssumptions` lists the specific triples that are gone or changed. An answer can be correct-at-proof-time but stale if the underlying facts changed — the proof remains valid as evidence of what was true when proved.

---

## Postgres Schema

### Delivered: Rule Sets (`003_rule_sets.sql`)

```sql
CREATE TABLE rule_sets (
    name        TEXT PRIMARY KEY,
    version     INT NOT NULL DEFAULT 1,
    description TEXT,
    rules       TEXT NOT NULL,           -- Nemo Datalog rules text
    predicates  JSONB,                   -- predicate metadata for ctx describe
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
```

Rule sets are versioned but mutable. Full CRUD via Store interface and API.

### Planned: Proof Objects (bead sauce-abj)

```sql
CREATE TABLE proof_objects (
    id          TEXT PRIMARY KEY,        -- sha256:...
    type        TEXT NOT NULL,           -- derivation | constraint | composite
    conclusion  JSONB NOT NULL,
    proof       JSONB NOT NULL,          -- full proof tree
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
```

Proof objects will be append-only (content-addressed, immutable by definition). Not yet migrated — proofs are currently returned inline from the sidecar but not cached.
