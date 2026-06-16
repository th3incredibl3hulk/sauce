# E2E Demo: Proving Access Control Policies

This walkthrough runs a live proof against an RBAC (role-based access control) policy expressed in Datalog. The proof system determines _whether_ a conclusion holds, and returns a machine-readable derivation tree showing _why_.

## Prerequisites

- Go 1.26+ (managed by mise)
- Rust nightly-2025-09-14 (managed by mise: `mise install`)
- No Postgres required (server runs in-memory mode)

## Architecture

```
ce CLI
    │  POST /api/v1/prove
    ▼
Go server (:8080)
    │  POST /prove
    ▼
Rust prove-sidecar (:8082)
    ├── Nemo (Datalog reasoning + proof tracing)
    └── Oxigraph (SPARQL store, unused in this demo)
```

## 1. Start the Stack

Terminal 1 — Rust sidecar:

```bash
cd poc/graph/prove-sidecar
cargo build --release
./target/release/prove-sidecar
# => prove-sidecar listening on 0.0.0.0:8082
```

Terminal 2 — Go server:

```bash
cd poc/graph
CE_PROVER_ENABLED=true go run ./cmd/server
# => prove sidecar enabled  url=http://localhost:8082
# => server listening        addr=:8080
```

## 2. The Policy

Save these files (or pass them inline). The scenario models an organization where:

- **Employees** and **managers** belong to departments
- Departments **own** resources (repos, datasets)
- **Sensitive** resources require explicit **approval** to access
- **Public** resources are accessible to anyone who can read them
- Only **managers** can write to resources they own

### facts.dl

```prolog
employee(alice, engineering).
employee(bob, finance).
manager(carol, engineering).
manager(dave, finance).

owns(engineering, repo_backend).
owns(finance, dataset_revenue).

sensitive(dataset_revenue).
approved(alice, dataset_revenue).
public(repo_backend).
```

### rules.dl

```prolog
has_role(?P, engineer) :- employee(?P, ?D).
has_role(?P, mgr)      :- manager(?P, ?D).
member_of(?P, ?D)      :- employee(?P, ?D).
member_of(?P, ?D)      :- manager(?P, ?D).

can_read(?P, ?R)       :- member_of(?P, ?D), owns(?D, ?R).
can_read(?P, ?R)       :- approved(?P, ?R).
can_write(?P, ?R)      :- has_role(?P, mgr), member_of(?P, ?D), owns(?D, ?R).

can_access(?P, ?R)     :- can_read(?P, ?R), sensitive(?R), approved(?P, ?R).
can_access(?P, ?R)     :- can_read(?P, ?R), public(?R).
```

## 3. Prove: Can Carol Access the Backend Repo?

Carol is a manager in engineering. The backend repo is public and owned by engineering.

```bash
ce prove \
  --facts @facts.dl \
  --rules @rules.dl \
  --output markdown \
  "can_access(carol, repo_backend)"
```

Output:

```
## Proved: `can_access(carol, repo_backend)`

### Proof Tree

can_access(carol, repo_backend)  [rule: can_access(?P, ?R) :- can_read(?P, ?R), public(?R) .]
├── can_read(carol, repo_backend)  [rule: can_read(?P, ?R) :- member_of(?P, ?D), owns(?D, ?R) .]
│   ├── member_of(carol, engineering)  [rule: member_of(?P, ?D) :- manager(?P, ?D) .]
│   │   └── manager(carol, engineering)  [fact: inline]
│   └── owns(engineering, repo_backend)  [fact: inline]
└── public(repo_backend)  [fact: inline]
```

The derivation reads bottom-up: Carol is a manager in engineering (base fact), which makes her a member of engineering (rule), which combined with engineering owning repo_backend gives her read access (rule), and since repo_backend is public, she can access it (rule).

## 4. Prove: Can Alice Access the Revenue Dataset?

Alice is an engineer, not in finance. But she has explicit approval for the sensitive dataset.

```bash
ce prove \
  --facts @facts.dl \
  --rules @rules.dl \
  --output json \
  "can_access(alice, dataset_revenue)"
```

```json
{
  "proved": true,
  "goal": "can_access(alice, dataset_revenue)",
  "proof": {
    "type": "derivation",
    "conclusion": "can_access(alice, dataset_revenue)",
    "rule": "can_access(?P, ?R) :- can_read(?P, ?R), sensitive(?R), approved(?P, ?R) .",
    "children": [
      {
        "type": "derivation",
        "conclusion": "can_read(alice, dataset_revenue)",
        "rule": "can_read(?P, ?R) :- approved(?P, ?R) .",
        "children": [
          {
            "type": "fact",
            "conclusion": "approved(alice, dataset_revenue)",
            "source": "inline"
          }
        ]
      },
      {
        "type": "fact",
        "conclusion": "sensitive(dataset_revenue)",
        "source": "inline"
      },
      {
        "type": "fact",
        "conclusion": "approved(alice, dataset_revenue)",
        "source": "inline"
      }
    ]
  }
}
```

The `can_access` rule for sensitive resources requires three things: read permission, the resource being sensitive, and explicit approval. Alice satisfies all three — her read access comes from the approval itself (the `can_read :- approved` rule), not from department membership.

## 5. Prove: Can Carol Write to the Backend Repo?

Write access requires manager role + department membership + department ownership.

```bash
ce prove \
  --facts @facts.dl \
  --rules @rules.dl \
  --output json \
  "can_write(carol, repo_backend)"
```

```json
{
  "proved": true,
  "goal": "can_write(carol, repo_backend)",
  "proof": {
    "type": "derivation",
    "conclusion": "can_write(carol, repo_backend)",
    "rule": "can_write(?P, ?R) :- has_role(?P, mgr), member_of(?P, ?D), owns(?D, ?R) .",
    "children": [
      {
        "type": "derivation",
        "conclusion": "has_role(carol, mgr)",
        "rule": "has_role(?P, mgr) :- manager(?P, ?D) .",
        "children": [
          { "type": "fact", "conclusion": "manager(carol, engineering)", "source": "inline" }
        ]
      },
      {
        "type": "derivation",
        "conclusion": "member_of(carol, engineering)",
        "rule": "member_of(?P, ?D) :- manager(?P, ?D) .",
        "children": [
          { "type": "fact", "conclusion": "manager(carol, engineering)", "source": "inline" }
        ]
      },
      {
        "type": "fact",
        "conclusion": "owns(engineering, repo_backend)",
        "source": "inline"
      }
    ]
  }
}
```

Note how `manager(carol, engineering)` appears twice — once to derive `has_role(carol, mgr)` and once to derive `member_of(carol, engineering)`. The proof tree is a tree, not a DAG, so shared facts appear at each point of use.

## 6. Not Provable: Can Bob Write to the Backend Repo?

Bob is a finance employee. He's not a manager, and he's not in engineering.

```bash
ce prove \
  --facts @facts.dl \
  --rules @rules.dl \
  --output json \
  "can_write(bob, repo_backend)"
```

```
goal "can_write(bob, repo_backend)" is not provable
```

Exit code 1, no proof tree. Bob fails on two counts: he doesn't have the `mgr` role (he's an employee, not a manager), and he's not a member of engineering (he's in finance). The system doesn't speculate about _why_ — it simply reports that no derivation path exists.

## 7. Using curl Directly

You can also hit the API without the CLI:

```bash
curl -s -X POST http://localhost:8080/api/v1/prove \
  -H "Content-Type: application/json" \
  -d '{
    "facts": "manager(carol, engineering). owns(engineering, repo_backend). public(repo_backend).",
    "rules": "member_of(?P, ?D) :- manager(?P, ?D). can_read(?P, ?R) :- member_of(?P, ?D), owns(?D, ?R). can_access(?P, ?R) :- can_read(?P, ?R), public(?R).",
    "goal": "can_access(carol, repo_backend)"
  }'
```

## Reading a Proof Tree

Every proof tree node is one of two types:

| Type | Meaning | Fields |
|------|---------|--------|
| `fact` | A base fact from the input | `conclusion`, `source` |
| `derivation` | A rule application | `conclusion`, `rule`, `children` |

Read from leaves to root: leaf facts are your assumptions, each derivation node shows which rule fired and what it concluded, and the root is your goal. If the tree exists, the goal is _provably_ entailed by the facts and rules — not merely plausible, but logically necessary.

## Proof Tree Schema

The proof tree JSON matches the schema in `docs/proof-schema.md` and the Go types in `internal/proof/types.go`. The `conclusion` field is a Datalog atom string (e.g., `can_access(carol, repo_backend)`). The `rule` field is the full rule text when rules are unnamed, or the rule name when Nemo `@rule` annotations are used.

## Limitations

- **Ground goals only**: Variable goals (e.g., `can_access(carol, ?R)`) can check provability but cannot return a proof tree.
- **Single proof**: When multiple derivation paths exist, the system returns one valid proof, not all of them.
- **No negation**: Nemo supports stratified negation, but the `@trace` directive interaction is untested. Positive-only rules are fully supported.
- **Tree depth**: Proof trees are truncated at depth 100 or 10,000 nodes. Deep chains (>150 levels) may hit Nemo's internal stack limit.
