# Glean Waldo vs Context Engine: Competitive Analysis - TODO ADD Glean Enterprise Search + Context Layer in this folder

_April 28, 2026 — triggered by [Glean's Waldo launch post](https://www.glean.com/blog/waldo-launch)_

## The shared problem

Both Glean and Collibra (Context Engine) are solving the same thing: **how does an AI agent get the right enterprise context to do its job?**

Glean's answer: index everything, train a routing model on usage patterns, hand curated context to the LLM.
Our answer: build structured knowledge with a tagging engine (Deasy) and knowledge graph (Context Engine), let agents navigate it, verify claims formally.

Same problem. Different bets on what "right context" means. Different stages of maturity.

## What Waldo is

A fine-tuned 30B-parameter model (3B active, based on NVIDIA Nemotron 3 Nano) that sits in front of frontier LLMs and handles search planning. It decides what to search, which tools to call, when enough evidence exists, then passes structured context to the reasoning model. It never generates user-facing responses.

Key numbers: **50% lower latency, ~25% fewer tokens**, same answer quality.

Training: DPO on anonymized production tool-use traces (which tools called, in what order, did the plan work), then RL with outcome-based rewards (did the search surface documents the production system ultimately cited). Never trains on customer documents.

Operates over a fixed toolset: Glean Search, employee search, web search. Sits on top of Glean's "Enterprise Graph" (people, content, systems) and semantic search models trained on company language.

### What Waldo doesn't measure

Waldo's reward signals are all retrieval metrics: binary termination (did the tools suffice) and recall/F1 (did the search surface documents the production system ultimately cited). Neither measures whether the agent actually completed its task. Glean is a search company — their success metric is "did we find the right document," not "did the agent do the right thing with it."

Finding the right document ≠ completing the task. You can surface perfect documents and still fail if the agent misinterprets unstructured content, relationships between concepts aren't explicit, or governance context is missing.

Neither Glean nor we measure task completion today. But it's the metric that actually matters, and neither of us is tracking it.

## Where we actually stand

Let's be honest about the gap before talking strategy.

| | Glean | Context Engine |
|---|---|---|
| **Stage** | Production, shipping to customers | Prototype, runs on localhost |
| **Scale** | Enterprise deployments, real query volume | Benchmarks on curated datasets |
| **Feedback loop** | Trains on production traces (DPO + RL) | None — no usage signal captured |
| **Cost/latency proof** | 50% latency, 25% fewer tokens — shipped | 40x cheaper in eval — not deployed |
| **Graph structure** | "Enterprise Graph" (people, content, systems) — built from indexing | Typed ontology (concepts, facts, domains, classes) — built from curation + LLM extraction |
| **Formal verification** | None | Datalog proof sidecar exists (PoC, unused in real workflows) |
| **Tagging pipeline** | None (index what they crawl) | Deasy exists but is not connected to CE |

**Glean is ahead on execution. We have architectural bets that are unproven.**

## What matters for us

### 1. They're closing the feedback loop — we're not

Waldo trains on production traces. Every query improves routing quality. The Context Engine improves through manual curation and ontologist pipeline runs, but captures zero signal from actual agent usage. Which resolve → get → traverse paths led to good answers? We don't know.

Glean compounds from deployment. We compound from manual effort. This is the biggest gap and has nothing to do with architecture.

### 2. They proved the market, not just the tech

50% latency, 25% fewer tokens, same quality — shipped to production. The business case for "smart context selection beats dump-everything-in" is now validated by a credible player with real customers. This helps us sell the same thesis internally. We don't need to prove the problem exists anymore.

### 3. "Structure beats learned routing" is a thesis, not a fact

The argument: Waldo needs a trained model because Glean's graph is built from document indexing (weak structure). If your graph is built from explicit classification and formal ontology, the topology itself constrains the search space, so you don't need a fine-tuned routing model.

This sounds right. We have no evidence it's true at scale. Our eval shows graph routing beats raw Claude Code on recall (48% vs 40%) on a benchmark with ~100 questions. That's encouraging but it's not proof that structure replaces learned routing in production.

The bet: **invest in graph quality (via Deasy tagging + ontologist pipeline) instead of learned routing (via trace-trained models).** This only pays off if the structure is actually good enough to make routing trivial. We haven't demonstrated that yet.

### 4. The proof system is a potential edge, not a current one

CE has a Datalog proof sidecar that can formally verify claims against rules and facts. Glean has nothing like this. For regulated industries (Collibra's home turf), "AI proved this" beats "AI found a doc that says this."

But: proveit has never been used in a real governance workflow. It's a PoC capability. Calling it a moat is premature — it's a moat if we build real workflows on top of it and customers use them. Right now it's concrete that hasn't been poured yet.

## The Deasy + Context Engine thesis

This is the strategic argument for why we could make Waldo's approach redundant. It's a thesis, not a product. The pieces exist separately and are not connected today.

### The argument

Glean has one pipeline: crawl → index → search → route (Waldo) → reason (frontier LLM).

We could have two coordinated systems:
- **Deasy** classifies and tags unstructured data at scale (entity extraction, PII detection, topic classification, custom taxonomies)
- **Context Engine** ingests that structured output and builds navigable ontology (typed entities, classified edges, domain hierarchies)

Waldo exists because Glean's graph is built from weak signals — document co-occurrence, org chart relationships, access patterns. The graph lacks semantic precision, so they need a smart model to compensate during query routing.

If Deasy pre-classifies content with real semantic tags before it enters the knowledge graph, the graph itself becomes the router. Typed edges, entity classes, and domain boundaries tell the agent where to look. You don't need a learned routing model when the structure already encodes the relationships.

**Deasy's classification would be the upstream equivalent of Waldo's learned routing.** Waldo learns post-hoc which documents matter. Deasy tags pre-hoc what content means.

### What this combination could enable (doesn't exist yet)

1. **Governed context, not just retrieved context.** Deasy tags PII, classification levels, retention policies. CE exposes this as graph structure. An agent gets the document plus its governance metadata and applicable policies. Glean returns documents; we'd return governed knowledge.

2. **Provable claims.** CE's proof system verifies that conclusions are derivable from known facts and rules. Deasy ensures the input facts are classified. Together: "ARR is $X, proven from tagged source data" vs. "we found a doc that mentions ARR."

3. **Ontology-driven completeness.** When Deasy tags new content, CE's ontologist detects missing relationships and flags gaps. The graph improves structurally, not just by volume.

4. **Classification-aware filtering.** Deasy's taxonomy (PII, sensitivity, topic) as search filters in CE. An agent asking about revenue never sees HR documents, even if semantically similar. Governance-aware context selection.

### What's missing to make this real

- **The Deasy → CE pipeline doesn't exist.** They're separate products. No live connection. Tagging output doesn't flow into the graph automatically.
- **No feedback loop between them.** CE traverse patterns don't inform Deasy's classification. Deasy tag conflicts don't flag curation in CE.
- **No task completion measurement.** Neither system tracks whether the agent accomplished its goal. We measure retrieval quality, same as Glean.
- **No production deployment.** CE is a prototype. The architectural advantages are theoretical until real agents use it at scale.

## What we should actually do

### Immediate (prove the thesis)

- **Connect Deasy to CE.** A live pipeline where Deasy tag output flows into CE as curate operations. This is table stakes — without it, the "two coordinated systems" argument is just a slide deck.

- **Measure task completion, not just retrieval.** Design evals where the metric is "did the agent complete the task correctly" — not "did it find the right documents." This is the metric neither we nor Glean tracks, and it's the one that actually matters. First mover on this metric defines the category.

- **Log MCP call patterns.** Every resolve → get → traverse sequence, with whatever outcome signal we can capture. Even without training a model, this data shows where graph structure is weak. This is the minimum viable version of what Glean does with Waldo's training data.

### Near-term (close the gap)

- **Ship CE to real users.** The architecture means nothing at localhost scale. Get it deployed, get usage, get the feedback signal. Glean's advantage isn't Waldo — it's production query volume.

- **Prove proveit in a real workflow.** Pick one governance use case (e.g., "prove this metric definition complies with policy X") and build it end-to-end. If it works, it's the differentiator. If it doesn't work in practice, stop calling it a moat.

- **Latency budget.** Waldo runs at 250ms. Our MCP tools hit Postgres + Oxigraph + embedding sidecar. Profile the hot path and set a latency target.

### Medium-term (build the moat if the thesis holds)

- **Graph quality scoring from traces.** Use logged MCP patterns to find weak spots: concepts frequently resolved but rarely useful (bad definitions), dead-end traversal paths (missing edges), low-coverage domains (need more Deasy ingestion).

- **Cross-customer ontology templates.** If Deasy sees tagging patterns across customers and CE sees ontology patterns across deployments, new customers could bootstrap with industry-specific graph templates. Glean would need months of crawling to approximate this.

- **Portable context layer.** If Waldo-style routing becomes commoditized (every LLM provider ships one), the defensible asset is the structured, governed, provable knowledge underneath. Position CE as infrastructure that any routing model can sit on top of.

## Summary

Glean is ahead on execution. They have production scale, a feedback loop, and validated cost/latency numbers. Waldo is well-engineered and solves a real problem.

We have an architectural thesis: pre-hoc classification (Deasy) + formal ontology (CE) + provable claims (Datalog) makes learned routing unnecessary. This is plausible but unproven. The pieces exist separately and aren't connected.

Neither of us measures task completion — the metric that actually matters. Both measure retrieval quality in different ways. Whoever tracks and optimizes for "did the agent do the right thing" first will define the category.

The risk isn't that Glean builds better routing. It's that we never ship, never get usage data, and the architectural thesis stays theoretical while they compound from real production traces.

**The critical path is not architecture. It's: connect Deasy → CE, deploy to real users, measure task completion, and prove the thesis or kill it.**
