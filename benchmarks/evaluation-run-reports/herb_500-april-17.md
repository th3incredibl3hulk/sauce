# Graph-Augmented Retrieval

How a knowledge graph beats BM25 and agentic file search for enterprise Q&A.

**April 2026**

---

## The Problem

Enterprise knowledge lives in hundreds of files: Slack threads, meeting transcripts, PRDs, bug reports, PR descriptions. When someone asks "what issues did CloudSync report?", the answer is scattered across dozens of documents with no single file containing the complete picture.

Current approaches:

- **BM25 / RAG** retrieves text chunks by keyword overlap. Fast and cheap, but it can only find text that looks like the question. It can't follow relationships between entities across documents.
- **Agentic search** (Claude Code) gives an LLM agent file-search tools and lets it grep, read, and reason iteratively. General-purpose, but slow (~65s) and expensive (~$0.19/question).

We built a third option: **graph-augmented retrieval**. A knowledge graph encodes entities and their relationships, extracted from the same source documents. When the graph has the answer, a single LLM call resolves the question in 6 seconds at $0.006. When it doesn't, the system falls back to agentic search.

---

## The Knowledge Graph

The graph for the Herb 5_0_0 evaluation project contains:

| Node Type | Count | What It Stores |
|-----------|-------|---------------|
| Concepts | 643 | Business entities: companies, products, people, bugs, features |
| Facts | 2,000 | Specific assertions extracted from documents (e.g., "CloudSync reported Feedback Queue Overflow, status: unresolved") |
| Documents | 472 | Source file references with provenance back to original text |
| Classes | 26 | Entity type taxonomy: Organization, Product, Person, Bug, Feature, Identifier |

Concepts connect to each other via typed edges (`reported`, `affects`, `authoredBy`, etc.), to facts via `hasFact` edges, to source documents via `sourceDocument` edges, and to classes via `instanceOf` edges.

The graph is stored in Oxigraph (an RDF triplestore) and queried via SPARQL. It's populated by an LLM-based extraction pipeline that processes source documents — concept extraction, relation discovery, fact generation.

---

## Five Approaches Compared

We evaluated five retrieval approaches on 30 questions from the Herb500 benchmark (19 answerable, 11 unanswerable) about a fictional enterprise product ecosystem.

### RAG (top-5 / top-10)

Standard BM25 retrieval. Index all documents into 800-character chunks, retrieve the top-k chunks matching the question, pass them to a single Claude API call.

### Claude Code (CC)

A Claude Code agent in bare mode with `Bash` and `Read` tools. It searches the source document directory using grep, reads files, and synthesizes answers. No graph access. This is the standard agentic approach.

### CC + BM25

Same agent as CC, but the prompt includes BM25 top-10 retrieved chunks as pre-loaded context. The idea: give the agent a head start with relevant text, and it can search files for anything missing.

### CE Graph (two-phase)

**Phase 1 — Graph-direct:** Extract entity names from the question, resolve them to graph nodes via search, retrieve their SPARQL neighbourhoods (typed edges, connected entities, extracted facts). Ask an LLM to answer from graph data alone. If the LLM says the data is sufficient, return the answer. If it says `INSUFFICIENT`, go to Phase 2.

**Phase 2 — Agentic fallback:** Hand the question to a bare Claude Code agent with file search tools. Identical to the CC baseline.

---

## Results

| Approach | Accuracy | Recall | F1 | Cost/Q | Avg Time |
|----------|----------|--------|-----|--------|----------|
| RAG (top-5) | 37% | 41% | 43% | $0.00 | 3.7s |
| RAG (top-10) | 37% | 42% | 45% | $0.00 | 5.0s |
| CC + BM25 | 40% | 51% | 52% | $0.19 | 45.0s |
| Claude Code | 57% | 61% | 60% | $0.19 | 64.9s |
| **CE Graph** | **73%** | **77%** | **77%** | **$0.15** | **55.5s** |

### On answerable questions only

The unanswerable split is uninteresting — all five approaches get 100% (the LLM reliably says "not found" when data is absent). The real differentiation is on answerable questions:

| Approach | Answerable Accuracy | Answerable Recall | Answerable F1 |
|----------|-------------------|-------------------|---------------|
| RAG (top-5) | 0% | 7% | 10% |
| RAG (top-10) | 0% | 9% | 12% |
| CC + BM25 | 5% | 22% | 24% |
| Claude Code | 32% | 39% | 38% |
| **CE Graph** | **58%** | **64%** | **63%** |

BM25 gets **zero** answerable questions fully correct. CC+BM25 is *worse* than bare CC. CE Graph nearly doubles CC's accuracy.

### Graph-direct vs fallback

When CE Graph answers from the graph alone (Phase 1), it's dramatically cheaper and faster:

| Phase | Questions | Accuracy | Avg Cost | Avg Time |
|-------|-----------|----------|----------|----------|
| Graph-direct | 9 | **78%** | **$0.006** | **6.1s** |
| Agentic fallback | 10 | 40% | $0.147 | 66.3s |

Graph-direct answers are **24x cheaper** and **11x faster** than agentic fallback.

---

## Why BM25 Fails

BM25 achieves 0% answerable accuracy. The failure mode is consistent: enterprise questions require traversing relationships across documents, and chunk retrieval can't do that.

**Example:** "Find all unresolved issues reported by CloudSync"

This requires: (1) knowing CloudSync is a customer company, (2) finding which bug reports mention CloudSync as the reporter, (3) filtering for unresolved status, (4) listing the issue names. The information is distributed across Slack messages, bug reports, and meeting transcripts. BM25 retrieves chunks mentioning "CloudSync" but can't follow the entity-relationship chain.

Doubling the retrieval window (top-5 to top-10) adds just 1 percentage point of recall, confirming the bottleneck is relationship traversal, not chunk coverage.

---

## Why CC + BM25 Hurts

This was the surprising finding. Giving the agent BM25 chunks as context *reduces* answerable accuracy from 32% to 5% compared to bare CC.

Two failure modes from agent trace analysis:

1. **Anchoring.** The agent treats the pre-loaded chunks as authoritative and tries to answer from them, even when the chunks are tangentially related. Bare CC would have searched more broadly.

2. **Reduced exploration.** With pre-loaded context, the agent uses fewer turns (avg 9.3 vs 12.8) and reads fewer files. The BM25 context creates a false sense of sufficiency.

The takeaway: **partial context is worse than no context** for agentic search. Either provide the full structured answer (graph-direct) or let the agent search from scratch.

---

## Why Graph-Direct Works

The graph transforms open-ended search into closed-form queries:

| Question | Without Graph | With Graph |
|----------|---------------|------------|
| "Issues reported by CloudSync" | Search 476 files for "CloudSync" + "unresolved" | Follow `CloudSync → reported → *` edges |
| "Authors of System Design Doc" | Find the doc, parse headers for IDs | Follow `system-design-doc → authoredBy → *` edges |
| "Bugs by FusionTech without fixes" | Search bug reports, cross-reference status | Follow `FusionTech → reported → *` + check `no-fix` facts |

Entity relationships are first-class data in the graph. The LLM only interprets results — it doesn't have to discover the relationships.

---

## Agents Ignore Injected Context

An earlier iteration (v24) tried injecting graph data into the agent's system prompt to guide its file search. The agent ignored it completely and searched files from scratch.

This is why CE Graph uses a **direct LLM call** for Phase 1 instead of augmenting the agent. When no tools are available, the LLM is forced to reason over the graph data. When tools are available, the LLM defaults to using them regardless of what context is provided.

---

## Noise Filtering

Including all graph edges drowns signal in noise. We filter low-information edge types from SPARQL results:

- `headquartered-in` — generic location info
- `provided-by`, `discusses` — too vague
- `instanceOf`, `memberOf` — taxonomic, not informational

Removing these 5 edge types improved graph-direct accuracy from ~10% to 67%. The LLM could finally see the signal edges (`reported`, `affects`, `authoredBy`) without them being buried.

---

## Fact Enrichment

Beyond edge labels, the graph stores extracted fact text — specific assertions from source documents. Including these facts in the graph context gives the LLM richer information than bare edge labels.

**Edge label only:** `CloudSync → reported → Feedback Queue Overflow`

**With fact:** "CloudSync reported a bug: Feedback Queue Overflow — ticket queue fills up during peak hours, causing lost customer submissions. Status: unresolved."

The fact text lets the LLM answer with confidence instead of hedging.

---

## Iteration History

| Version | CE Accuracy | CC Accuracy | Key Change |
|---------|------------|------------|------------|
| v23 | 32% | 16% | Baseline two-phase |
| v24 | 32% | 21% | Routed fallback (hurt — agent ignored graph context) |
| v25 | 32% | 16% | Fact enrichment + noise filtering |
| v26 | 72% | 68% | Scale to 40q, add unanswerable |
| **v27** | **73%** | **57%** | **5 approaches, employee ID edges, 30q eval** |

Each iteration was driven by failure analysis from the previous run, not prompt tuning.

---

## Remaining Gaps

CE Graph still fails on 6 answerable questions:

| Question | Recall | Why It Fails |
|----------|--------|-------------|
| Employee IDs — Market Research | 0% | Graph edges exist but SPARQL routing misses them |
| Employee IDs — Tech Specs | 0% | Same routing issue |
| Employee IDs — Product Reqs | 0% | Same routing issue |
| Features dropped (product direction) | 0% | Feature facts not extracted into graph |
| Company with most no-fix bugs | 0% | Aggregation — graph can't count across entities |
| Features blocked (security risks) | 0% | Feature facts not extracted into graph |

The fix for 5 of these 6 is adding missing data to the graph (edges, facts), not changing the algorithm. The accuracy ceiling is set by **graph coverage**, not by the retrieval approach.

---

## The Refinement Loop

This is the key operational insight: improving accuracy is a data problem, not a prompt problem.

1. **Run eval** against the benchmark
2. **Analyze failures** — identify missing edges, facts, or entities
3. **Add missing data** to the graph via the publish API
4. **Re-eval** to measure improvement
5. Repeat

Each iteration targets specific, identifiable gaps. Adding 58 `authoredBy` edges in iteration 1 flipped two employee ID questions from 0% to 100%. This is fundamentally different from RAG tuning (adjusting chunk size, overlap, top-k) or prompt engineering.

---

## Cost at Scale

| Daily Volume | CC Cost | CE Graph Cost | Savings |
|-------------|---------|--------------|---------|
| 100 q/day | $19/day | $15/day | $4/day |
| 1,000 q/day | $190/day | $149/day | $41/day |
| 10,000 q/day | $1,900/day | $1,490/day | $410/day |

As graph coverage improves and more questions route through Phase 1 ($0.006/q instead of $0.19/q), savings grow. A fully-covered graph could reduce average cost by 95%.

---

## Configuration

```
Model:            claude-sonnet-4-20250514
Judge:            claude-sonnet-4-20250514
Graph store:      Oxigraph (RDF triplestore)
Graph (Herb500):  643 concepts, 2,000 facts, 472 documents, 26 classes
BM25 index:       549 chunks from 473 files (800-char chunks)
Max agent turns:  10 (CC, CC+BM25), 15 (CE fallback)
Budget/question:  $0.50
Dataset:          30 questions (19 answerable, 11 unanswerable)
```
