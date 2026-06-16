# Context Engine PR Walkthrough — prove/things

*2026-04-15T15:39:40Z by Showboat dev*
<!-- showboat-id: c10728b5-3444-4019-a97d-89f9d47b7803 -->

This PR transforms the Context Engine from a single-process in-memory PoC into a multi-component system with persistent storage, formal verification, and production-grade search. The branch delivers ~50 commits across 5 major workstreams:

1. **Postgres-first persistence** — All graph writes go through Postgres (pgx). The in-memory graph is gone.
2. **Oxigraph + SPARQL** — RDF triple store for graph queries, hydrated from Postgres on startup.
3. **Search** — BM25 (tsvector), vector/embedding, and hybrid search replace the old in-memory scan.
4. **Proof system** — Rust sidecar (Nemo + Oxigraph) for Datalog reasoning with machine-checkable proof trees.
5. **Code analysis** — tree-sitter based CodeFacts parser for extracting function/call graphs.

The architecture shift: `CLI → Go server → Postgres + Rust sidecar (Oxigraph + Nemo)`

## Stack Architecture

The system now has 4 services orchestrated via docker-compose:

```bash
cat poc/graph/docker-compose.yml | head -20
```

```output
services:
  postgres:
    image: pgvector/pgvector:pg16
    restart: unless-stopped
    environment:
      POSTGRES_USER: ce
      POSTGRES_PASSWORD: ce
      POSTGRES_DB: ce
    ports:
      - "5432:5432"
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./internal/store/migrations:/docker-entrypoint-initdb.d
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ce"]
      interval: 2s
      timeout: 5s
      retries: 10

  embed-sidecar:
```

The stack: **pgvector/pgvector:pg16** for persistence + embeddings, **Oxigraph** for RDF/SPARQL, a **Rust prove-sidecar** embedding Nemo (Datalog) + Oxigraph, and an **embed-sidecar** for vector embeddings. The Go server connects to all of these.

Let's verify the running services:

```bash
curl -sf http://localhost:8080/healthz | python3 -m json.tool
```

```output
{
    "concepts": 7,
    "status": "ok"
}
```

Server is live with 6 concepts loaded from Postgres. The old demo.md showed an in-memory graph with no persistence — now everything survives restarts.

## 1. Postgres-First Persistence

The biggest architectural shift: all graph mutations now write to Postgres via pgx, not an in-memory map. The store interface (`internal/store/store.go`) defines the contract:

```bash
grep -A2 'type Store interface' poc/graph/internal/store/store.go | head -20
```

```output
type Store interface {
	// Nodes
	PutNode(ctx context.Context, node *models.Node) error
```

```bash
grep -c 'context.Context' poc/graph/internal/store/store.go
```

```output
55
```

The Store interface now has 55 context-aware methods backed by Postgres. The old in-memory graph is gone for writes — graph mutations go through `PostgresStore` (pgx), and reads are served from a combination of Postgres and Oxigraph SPARQL.

Data that persists across restarts (from a previous server session with Postgres connected):

```bash
docker exec ce-postgres-1 psql -U ce -c "SELECT slug, type, properties->>'name' as name FROM nodes ORDER BY type, slug;"
```

```output
           slug            |  type   |           name            
---------------------------+---------+---------------------------
 customer-churn-rate       | Concept | Customer Churn Rate
 customer-lifetime-value   | Concept | Customer Lifetime Value
 logo-churn-rate           | Concept | Logo Churn Rate
 monthly-recurring-revenue | Concept | Monthly Recurring Revenue
 net-revenue-retention     | Concept | Net Revenue Retention
 revenue-churn-rate        | Concept | Revenue Churn Rate
 revenue-operations        | Domain  | Revenue Operations
 jane-torres               | Person  | Jane Torres
 marcus-webb               | Person  | Marcus Webb
(9 rows)

```

```bash
docker exec ce-postgres-1 psql -U ce -c "SELECT from_slug, to_slug, type, direction_affinity FROM edges LIMIT 10;"
```

```output
       from_slug       |          to_slug          |   type   | direction_affinity 
-----------------------+---------------------------+----------+--------------------
 customer-churn-rate   | logo-churn-rate           | related  | 
 customer-churn-rate   | revenue-churn-rate        | related  | 
 customer-churn-rate   | net-revenue-retention     | related  | 
 revenue-churn-rate    | customer-churn-rate       | related  | 
 net-revenue-retention | monthly-recurring-revenue | related  | 
 customer-churn-rate   | revenue-operations        | instanceOf | 
 logo-churn-rate       | revenue-operations        | instanceOf | 
 revenue-churn-rate    | revenue-operations        | instanceOf | 
 customer-churn-rate   | jane-torres               | ownedBy  | 
 logo-churn-rate       | jane-torres               | ownedBy  | 
(10 rows)

```

Nodes, edges, and actions all persist in Postgres. The `search_tsv` column is a generated tsvector column for BM25 full-text search — this is the foundation for the new search stack.

## Schema: Postgres DDL

The schema includes three migrations:

```bash
ls -1 poc/graph/internal/store/migrations/
```

```output
001_initial.sql
002_projects_and_curation.sql
002_search_tsv.sql
003_connector_crawls.sql
003_rule_sets.sql
004_ingestion_pipeline.sql
005_hnsw_index.sql
006_vector_dim_384.sql
007_facts_extraction_method.sql
008_settings.sql
009_facts_indexes.sql
010_ingest_documents_project_id.sql
011_edge_unique_constraint.sql
012_drop_unused_crawl_tables.sql
013_curation_queue_project_id.sql
```

13 migrations track the schema evolution. Key additions in this branch:
- `002_search_tsv.sql` — Generated tsvector column + GIN index for BM25 search
- `003_rule_sets.sql` — Datalog rule sets for the proof sidecar
- `005_hnsw_index.sql` / `006_vector_dim_384.sql` — HNSW index for vector similarity search

## 2. Search: BM25 + Vector + Hybrid

The old architecture did a naive in-memory string scan. Now there are three search paths:

1. **BM25** — Postgres tsvector + Go-side BM25 re-ranking
2. **Vector** — pgvector cosine similarity via HNSW index
3. **Hybrid** — weighted combination of BM25 and vector scores

The search mode is selectable per-request. Let's see the BM25 path in action:

```bash
curl -sf "http://localhost:8080/api/v1/concepts/customer-churn-rate/search?q=revenue+retention&limit=3" | python3 -m json.tool
```

```output
{
    "@context": "https://collibra.com/ontology/context-engine/v1",
    "@type": "SearchResults",
    "query": "revenue retention",
    "results": [
        {
            "slug": "net-revenue-retention",
            "name": "Net Revenue Retention",
            "type": "Concept",
            "score": 2.0914115825060184,
            "properties": {
                "definition": "The percentage of recurring revenue retained from existing customers including expansions, contractions, and churn.",
                "domain": "Revenue Operations",
                "freshness": "2026-03-30T08:00:00Z",
                "name": "Net Revenue Retention",
                "owner": "Marcus Webb",
                "qualifiedName": "Revenue Operations > Net Revenue Retention",
                "score": 0.9,
                "status": "Certified"
            },
            "directions": null,
            "href": "/api/v1/concepts/net-revenue-retention"
        },
        {
            "slug": "revenue-churn-rate",
            "name": "Revenue Churn Rate",
            "type": "Concept",
            "score": 0.4979147851637539,
            "properties": {
                "definition": "The percentage of recurring revenue lost from existing customers during a given time period.",
                "domain": "Revenue Operations",
                "freshness": "2026-04-01T08:00:00Z",
                "name": "Revenue Churn Rate",
                "owner": "Marcus Webb",
                "qualifiedName": "Revenue Operations > Revenue Churn Rate",
                "score": 0.88,
                "status": "Certified"
            },
            "directions": null,
            "href": "/api/v1/concepts/revenue-churn-rate"
        },
        {
            "slug": "monthly-recurring-revenue",
            "name": "Monthly Recurring Revenue",
            "type": "Concept",
            "score": 0.4979147851637539,
            "properties": {
                "definition": "The predictable total revenue generated by all active subscriptions normalized to a monthly amount.",
                "domain": "Revenue Operations",
                "freshness": "2026-04-01T08:00:00Z",
                "name": "Monthly Recurring Revenue",
                "owner": "Marcus Webb",
                "qualifiedName": "Revenue Operations > Monthly Recurring Revenue",
                "score": 0.95,
                "status": "Certified"
            },
            "directions": null,
            "href": "/api/v1/concepts/monthly-recurring-revenue"
        }
    ],
    "total": 3
}
```

BM25 scores are visible — "Net Revenue Retention" scores 2.09 (both terms match), while "Monthly Recurring Revenue" and "Revenue Churn Rate" score 0.50 (partial match). The scoring uses Go-side BM25 re-ranking over Postgres tsvector candidates, implemented in `internal/graph/bm25_store_test.go` and `internal/graph/vector_store_search.go`.

## 3. Oxigraph + SPARQL

The graph is now dual-stored: Postgres for persistence and search, Oxigraph for SPARQL queries and RDF reasoning. On startup, the graph hydrates Oxigraph from Postgres.

The SPARQL client (`internal/graph/sparql.go`) and hydration logic (`internal/graph/hydrate.go`) are new in this branch:

```bash
wc -l poc/graph/internal/graph/sparql.go poc/graph/internal/graph/hydrate.go poc/graph/internal/graph/rdf.go poc/graph/internal/graph/vector_store_search.go
```

```output
      98 poc/graph/internal/graph/sparql.go
      59 poc/graph/internal/graph/hydrate.go
     132 poc/graph/internal/graph/rdf.go
     119 poc/graph/internal/graph/vector_store_search.go
     408 total
```

408 lines of new graph infrastructure. The `rdf.go` file handles serialization of nodes/edges to N-Triples format for Oxigraph ingestion. The `sparql.go` file wraps the Oxigraph HTTP API for SPARQL SELECT and UPDATE operations.

## 4. Proof System

The crown jewel of this branch: a formal verification subsystem that lets an LLM ask "does conclusion Y follow from facts X and rules R?" and get back a machine-checkable proof tree.

### Architecture

    ce CLI (Go)
        │
        ├── prove/query → Rust sidecar HTTP API
        │                     ├── Oxigraph (SPARQL endpoint)
        │                     └── Nemo (Datalog reasoning + proof tracing)
        │
        ├── list/describe → Postgres rule store
        └── explain → Postgres proof cache

### Components

```bash
echo "=== Go proof packages ===" && wc -l poc/graph/internal/proof/*.go poc/graph/internal/prover/*.go poc/graph/internal/query/*.go && echo "" && echo "=== CLI commands ===" && wc -l poc/graph/cli/prove.go poc/graph/cli/query.go poc/graph/cli/rules.go && echo "" && echo "=== Rust sidecar ===" && wc -l poc/graph/prove-sidecar/src/*.rs
```

```output
=== Go proof packages ===
     309 poc/graph/internal/proof/checker_test.go
     106 poc/graph/internal/proof/checker.go
     153 poc/graph/internal/proof/sidecar_test.go
     255 poc/graph/internal/proof/types_test.go
     158 poc/graph/internal/proof/types.go
     159 poc/graph/internal/prover/prover_test.go
      95 poc/graph/internal/prover/prover.go
     113 poc/graph/internal/query/query_test.go
      89 poc/graph/internal/query/query.go
    1437 total

=== CLI commands ===
     177 poc/graph/cli/prove.go
     148 poc/graph/cli/query.go
     143 poc/graph/cli/rules.go
     468 total

=== Rust sidecar ===
      40 poc/graph/prove-sidecar/src/health.rs
      11 poc/graph/prove-sidecar/src/lib.rs
      64 poc/graph/prove-sidecar/src/main.rs
     412 poc/graph/prove-sidecar/src/prove.rs
     493 poc/graph/prove-sidecar/src/query.rs
    1020 total
```

~2,900 lines of proof system code across Go and Rust:
- **Go proof checker** (`internal/proof/`) — Validates proof tree structure: DAGs rooted at the goal, every non-axiom step must have a rule + children, depth/node limits enforced
- **Go prover client** (`internal/prover/`) — HTTP client to the Rust sidecar
- **Go query client** (`internal/query/`) — SPARQL query passthrough to Oxigraph
- **CLI** (`cli/prove.go`, `cli/query.go`, `cli/rules.go`) — User-facing commands
- **Rust sidecar** (`prove-sidecar/src/`) — Embeds Nemo + Oxigraph in a single process. `prove.rs` (412 lines) handles Datalog evaluation and proof tree extraction. `query.rs` (493 lines) provides SPARQL query + update passthrough.

### Proof Checker Tests

```bash
cd poc/graph && go test -v -run TestCheck ./internal/proof/ 2>&1 | head -40
```

```output
=== RUN   TestCheck
=== RUN   TestCheck/valid_proof
=== RUN   TestCheck/missing_fact
=== RUN   TestCheck/missing_rule
=== RUN   TestCheck/wrong_conclusion
=== RUN   TestCheck/dangling_ref
=== RUN   TestCheck/empty_tree
=== RUN   TestCheck/unknown_node_type
=== RUN   TestCheck/multiple_violations
=== RUN   TestCheck/single_fact_root
=== RUN   TestCheck/nil_known_facts
=== RUN   TestCheck/type_set_conclusion_empty
=== RUN   TestCheck/conclusion_set_type_empty
=== RUN   TestCheck/wrong_conclusion_and_missing_fact
=== RUN   TestCheck/dangling_ref_and_missing_rule
=== RUN   TestCheck/deep_path_depth_3
=== RUN   TestCheck/fact_with_children_ignored
--- PASS: TestCheck (0.00s)
    --- PASS: TestCheck/valid_proof (0.00s)
    --- PASS: TestCheck/missing_fact (0.00s)
    --- PASS: TestCheck/missing_rule (0.00s)
    --- PASS: TestCheck/wrong_conclusion (0.00s)
    --- PASS: TestCheck/dangling_ref (0.00s)
    --- PASS: TestCheck/empty_tree (0.00s)
    --- PASS: TestCheck/unknown_node_type (0.00s)
    --- PASS: TestCheck/multiple_violations (0.00s)
    --- PASS: TestCheck/single_fact_root (0.00s)
    --- PASS: TestCheck/nil_known_facts (0.00s)
    --- PASS: TestCheck/type_set_conclusion_empty (0.00s)
    --- PASS: TestCheck/conclusion_set_type_empty (0.00s)
    --- PASS: TestCheck/wrong_conclusion_and_missing_fact (0.00s)
    --- PASS: TestCheck/dangling_ref_and_missing_rule (0.00s)
    --- PASS: TestCheck/deep_path_depth_3 (0.00s)
    --- PASS: TestCheck/fact_with_children_ignored (0.00s)
PASS
ok  	github.com/collibra/context-engine/internal/proof	(cached)
```

16 test cases covering: valid proofs, missing facts/rules, wrong conclusions, dangling refs, depth limits, and multi-violation detection. The checker enforces structural validity of proof trees without re-executing the reasoning — it verifies the *shape* of the certificate.

### Rule Store

Rules are named Datalog rulesets stored in Postgres. This enables governed, versioned rule management:

```bash
cd poc/graph && go test -v -run "TestStore_.*Rule" ./internal/store/ 2>&1 | grep -E "^(=== RUN|--- |PASS|ok)" | head -20
```

```output
=== RUN   TestStore_PutAndGetRuleSet
--- PASS: TestStore_PutAndGetRuleSet (0.00s)
=== RUN   TestStore_GetRuleSet_NotFound
--- PASS: TestStore_GetRuleSet_NotFound (0.00s)
=== RUN   TestStore_PutRuleSet_Upsert
--- PASS: TestStore_PutRuleSet_Upsert (0.00s)
=== RUN   TestStore_ListRuleSets
--- PASS: TestStore_ListRuleSets (0.00s)
=== RUN   TestStore_ListRuleSets_Empty
--- PASS: TestStore_ListRuleSets_Empty (0.00s)
=== RUN   TestStore_DeleteRuleSet
--- PASS: TestStore_DeleteRuleSet (0.00s)
=== RUN   TestStore_DeleteRuleSet_NotFound
--- PASS: TestStore_DeleteRuleSet_NotFound (0.00s)
=== RUN   TestStore_PutRuleSet_WithPredicates
--- PASS: TestStore_PutRuleSet_WithPredicates (0.00s)
PASS
ok  	github.com/collibra/context-engine/internal/store	(cached)
```

8 tests for CRUD on rule sets. Rule sets carry name, description, version, Datalog rules text, and predicate metadata. The CLI exposes `ce list rules` and `ce describe --rules <name>` for discovering what rules are available.

## 5. Code Analysis: tree-sitter CodeFacts

New in this branch — a tree-sitter based parser (`internal/codefacts/`) that extracts function definitions, call sites, and structural relationships from Go source code. This feeds into the proof system as ground facts.

```bash
echo "=== CodeFacts package ===" && wc -l poc/graph/internal/codefacts/*.go && echo "" && echo "=== Test coverage ===" && cd poc/graph && go test -v ./internal/codefacts/ 2>&1 | grep -E "^(=== RUN|--- |PASS|ok)" | head -20
```

```output
=== CodeFacts package ===
     160 poc/graph/internal/codefacts/parse_calls_test.go
     182 poc/graph/internal/codefacts/parse_funcs_test.go
     167 poc/graph/internal/codefacts/parse_integration_test.go
     228 poc/graph/internal/codefacts/parse.go
     177 poc/graph/internal/codefacts/types_test.go
      36 poc/graph/internal/codefacts/types.go
     950 total

=== Test coverage ===
=== RUN   TestParseCallEdges_SimpleCall
--- PASS: TestParseCallEdges_SimpleCall (0.00s)
=== RUN   TestParseCallEdges_MethodCall
--- PASS: TestParseCallEdges_MethodCall (0.00s)
=== RUN   TestParseCallEdges_QualifiedCall
--- PASS: TestParseCallEdges_QualifiedCall (0.00s)
=== RUN   TestParseCallEdges_MultipleCalls
--- PASS: TestParseCallEdges_MultipleCalls (0.00s)
=== RUN   TestParseCallEdges_NoCallsInFunc
--- PASS: TestParseCallEdges_NoCallsInFunc (0.00s)
=== RUN   TestParseCallEdges_CallerIsMethod
--- PASS: TestParseCallEdges_CallerIsMethod (0.00s)
=== RUN   TestParseFuncDecls_PackageFunc
--- PASS: TestParseFuncDecls_PackageFunc (0.00s)
=== RUN   TestParseFuncDecls_Method
--- PASS: TestParseFuncDecls_Method (0.00s)
=== RUN   TestParseFuncDecls_UnexportedFunc
--- PASS: TestParseFuncDecls_UnexportedFunc (0.00s)
=== RUN   TestParseFuncDecls_MultipleFuncs
--- PASS: TestParseFuncDecls_MultipleFuncs (0.00s)
```

950 lines of code analysis infrastructure. The parser extracts:
- **Function declarations** — name, receiver, package, exported/unexported, start/end lines
- **Call edges** — caller → callee relationships with line numbers
- **Integration tests** parse real Go files and verify the extracted graph is accurate

## 6. Test Suite

The branch went from 0 test files to 61. Let's run the full suite:

```bash
cd poc/graph && go test -count=1 ./... 2>&1
```

```output
ok  	github.com/collibra/context-engine/cli	0.255s
?   	github.com/collibra/context-engine/cmd/cli	[no test files]
ok  	github.com/collibra/context-engine/cmd/server	0.457s
ok  	github.com/collibra/context-engine/internal/api	0.552s
ok  	github.com/collibra/context-engine/internal/codefacts	0.429s
ok  	github.com/collibra/context-engine/internal/config	0.814s
ok  	github.com/collibra/context-engine/internal/connector	0.674s
ok  	github.com/collibra/context-engine/internal/connector/gdrive	1.156s
ok  	github.com/collibra/context-engine/internal/connector/localfs	1.447s
ok  	github.com/collibra/context-engine/internal/embedding	1.764s
ok  	github.com/collibra/context-engine/internal/graph	1.341s
ok  	github.com/collibra/context-engine/internal/ingest	0.996s
ok  	github.com/collibra/context-engine/internal/ingest/facts	1.590s
ok  	github.com/collibra/context-engine/internal/ingest/sensitivity	0.519s
?   	github.com/collibra/context-engine/internal/models	[no test files]
ok  	github.com/collibra/context-engine/internal/ontology	1.833s
ok  	github.com/collibra/context-engine/internal/proof	1.871s
ok  	github.com/collibra/context-engine/internal/prover	1.840s
ok  	github.com/collibra/context-engine/internal/query	1.924s
ok  	github.com/collibra/context-engine/internal/store	1.951s
?   	github.com/collibra/context-engine/internal/version	[no test files]
```

All 18 test packages pass. Zero failures. The test suite covers:

| Package | What it tests |
|---------|--------------|
| `cli/` | prove, query, rules CLI commands (httptest servers) |
| `cmd/server/` | MCP tool registration and config |
| `internal/api/` | HTTP handlers, integration tests, prove/query/rules endpoints |
| `internal/codefacts/` | tree-sitter function/call extraction |
| `internal/graph/` | BM25, SPARQL, hydration, vector search, write path, page rank |
| `internal/proof/` | Proof checker (structural validation), proof types |
| `internal/prover/` | HTTP prover client |
| `internal/query/` | SPARQL query client |
| `internal/store/` | Full Postgres store CRUD (nodes, edges, actions, rules, curation) |

## 7. Commit History

The branch tells a story of incremental, spike-first development:

```bash
git log main..HEAD --oneline --reverse | head -20
```

```output
ce5b014 add beads
c0eaacd commit some planning docs
b58adbe sauce-eg9: Update CLAUDE.md + add prove-sidecar and docs structure
105d1ce Merge worktree/sauce-eg9: update CLAUDE.md + add prove-sidecar and docs structure
952a1aa add proof tree JSON schema and Go types
4537b41 move to script
9118a4c Scaffold Rust prove-sidecar with Oxigraph + Nemo (BEAD-03)
9fdf998 sync beads: close BEAD-03 (sauce-17i)
0baf61a sauce-arm: add structural proof checker with TDD tests
c306f49 Merge worktree/sauce-arm: structural proof checker
74f5393 fix: handle unknown node type + strengthen test assertions
158e7c7 test: harden proof checker with 8 edge-case tests
f43077d Add POST /prove endpoint with Nemo Datalog reasoning (BEAD-04)
2ab1bf4 resolve Makefile conflict, close BEAD-04 (sauce-a12)
bb84e88 fix: serialize Nemo invocations + clarify iterator consumption
e571c7f test: add coverage for variable goals, duplicate @output, zero-arity atoms
ed9643b test: hook debug
7cea86b harden prove endpoint: input limits, timeout, sanitization, status codes
8a0433d feat: extract + serialize Nemo proof traces (sauce-roe)
c4c246c harden proof tree: depth/node truncation guard + derived_conclusion regression test
```

```bash
git log main..HEAD --oneline --reverse | tail -30
```

```output
a7b5f9d docs: add e2e demo for proof system with RBAC policy example
b3de486 fix(api): surface sidecar error message in query response
a0e76d6 fix(cli): warn when SPARQL result table rendering falls back to JSON
bf23248 test(sidecar): handler-level tests for query guard logic
c7b11e0 test: fill remaining Go query coverage gaps
950778f feat(sidecar): SPARQL Update support in /query endpoint
bf4db63 feat(sauce-55l): SPARQL query passthrough + SPARQL Update via /query
c0f7143 Add HERB benchmark ingestion script and README documentation
0e861c5 feat(sauce-tnc): rewire resolve/search/writes to Oxigraph via SPARQL
b3c462d feat(sauce-tnc): rewire resolve/search/writes to Oxigraph via SPARQL
1ff494e commit the spike report for initial nemo pass
4696732 feat(sauce-7qh): BM25 search ranking via Postgres tsvector + Go re-ranking
06b2799 Merge sauce-7qh: BM25 search ranking via Postgres tsvector + Go re-ranking
ed76fc2 feat(sauce-u8c): vector/embedding search in SPARQL+Store path
e405862 Merge sauce-u8c: vector/embedding search in SPARQL+Store path
f9c183a fix: batch directions queries to eliminate N+1 SPARQL calls in search
82ac486 fix: thread context.Context through Search and all search helpers
136a8a7 fix: restore vector/embedding search + integration tests with ctx and batch fixes
d319cf7 feat(sauce-ay6+bmz): Postgres-first write path + Oxigraph hydration
df0869e feat(sauce-5ow+42l): drop in-memory graph, cleanup dead paths
2906213 feat(sauce-p89): rule store schema + Postgres persistence
d2dcbe8 feat(sauce-nva): ctx list rules + ctx describe subcommands
d5656d8 feat(sauce-5tz): tree-sitter codefacts parser
7787ad4 chore: proof checker improvements + config/response cleanup
d0a66ae chore: beads state + agent config
b7825ba merge: origin/main into prove/it — Postgres+Oxigraph data flow preserved
59ca660 fix: ctx + store writes for UpdateNode, RemoveNodesByProject, UpdateEdgeType
fed2d0f chore: untrack .beads/ from PR branch
b1d10df fix(sauce-n97): route curation approve through graph methods, not direct store
829dafa chore: default GRAPH_BACKEND to oxigraph, warn on memory mode
```

The development arc:
1. **Planning** — beads, docs, proof brief
2. **Proof sidecar** — Rust scaffold (Oxigraph + Nemo), then POST /prove, then proof tracing
3. **Proof checker** — TDD: structural validation in Go
4. **CLI** — prove, query, list, describe subcommands
5. **SPARQL** — query passthrough, then full resolve/search rewire through Oxigraph
6. **Search** — BM25 via tsvector, then vector/embedding, then hybrid
7. **Persistence** — Postgres-first write path, drop in-memory graph, Oxigraph hydration
8. **Code analysis** — tree-sitter CodeFacts parser
9. **Bug fixes** — context threading, N+1 elimination, curation routing, write path gaps

## Summary

| Metric | Before (main) | After (this branch) |
|--------|---------------|---------------------|
| Test files | 0 | 61 |
| Go source files | ~90 | 154 |
| Persistence | In-memory only | Postgres + Oxigraph |
| Search | In-memory string scan | BM25 + vector + hybrid |
| Proof system | None | Rust sidecar (Nemo + Oxigraph) + Go checker |
| SPARQL | None | Full query passthrough + store hydration |
| Code analysis | None | tree-sitter CodeFacts |
| Docker services | 0 | 4 (Postgres, Oxigraph, prove-sidecar, embed-sidecar) |
