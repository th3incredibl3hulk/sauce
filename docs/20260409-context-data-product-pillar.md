---
Owner: Thibaut Collette
Date: 2026-04-09
Status: Draft -- requesting feedback from all pillars
---

# Aligning on "Context" Across Collibra

## Purpose

This document helps teams align on what "Context" means across Collibra's product pillars, where each team's efforts fit, and how we avoid duplication or gaps. It is intentionally opinionated to provoke discussion -- please challenge, annotate, and propose alternatives.

## The problem: "Context" means different things to different teams

"Context" appears in many conversations across Collibra, but it refers to different things depending on who is talking:

| When someone says...                                                                 | They usually mean...                           | Primary pillar              |
| ------------------------------------------------------------------------------------ | ---------------------------------------------- | --------------------------- |
| "Our agents needs more context" / "I want to make sure agents know about my company" | The LLM's working memory / token window        | Context Engine              |
| "We want to build a Company Knowledge base"                                          | TODO                                           | Context Engine              |
| "We need a semantic layer"                                                           | Governed metric definitions and business logic | Data Product                |
| "We are build a text-to-data"                                                        | TODO                                           | Data Product                |
| "My model shouldn't access specific data"                                            | TODO                                           | AI Gov + Deasy Unstructured |
| "We need to package everything for consumption"                                      | Data Product as the delivery unit              | Data Product                |
| "I want my agents to know what Knowledge Products they can have access to"           | Curated context pieces for agent consumption   | Deasy unstructured          |
| "I want to understand what my agent has access to and limit it"                      | AI Governance capabilities                     | AI Governance               |

Ambiguity is natural at this stage, but it slows us down. Below is a proposed framing to help each team operate in parallel with clear boundaries.

---

## 1. Context Engine

**Owner:** Context Engine team

**What it is:** A context infrastructure layer that makes it easy for teams to assemble, curate, version-control, and deliver precise relevant knowledge to agents -- improving task completion at a given token cost while getting AI projects from pilot to production.

**Scope:** The Context Engine is agent-agnostic and use-case-agnostic. It consists of ingestion pipelines (connectors, harvesters), a knowledge graph, a human-in-the-loop curation workflow, and a retrieval API (REST, MCP, SDKs) that any agent can consume. Collibra is one harvested source out of many.

**Key characteristics:**

- More generic than the existing Collibra catalog scope -- less governance-focused, more knowledge-focused
- Sources include glossaries, unstructured documents, code repos, conversations, and data platforms
- Delivers context via guided and progressive disclosure: lightweight facts first, suggested graph facets
- Designed for both bottom-up (individual analyst) and top-down (enterprise domain) adoption

**Relationship to other pillars:** The Context Engine is the backbone. It does not build agents -- it makes other teams' agents smarter. Data Product context, Knowledge Products, and governance metadata are all potential sources that feed into the engine.

---

## 2. Data Product semantics/context

**Owner:** TBD

**What it is:** The structured, governed context that surrounds a Data Product -- everything a consumer (human or agent) needs to correctly use that data product.

**What Data Product Context includes:**

| Layer                   | Purpose                                           | Example source                                 |
| ----------------------- | ------------------------------------------------- | ---------------------------------------------- |
| Table & schema metadata | Schema, columns, relationships                    | Catalog, DDL                                   |
| Business Layer          | Metric definitions, business rules, semantics     | Glossary, domain experts                       |
| Query patterns          | SQL that is known to work, common joins & filters | Query logs, analyst notebooks, manual sql list |
| Institutional knowledge | Docs, wikis, external references                  | Confluence, Google Drive, MCP                  |
| Learnings               | Error patterns, discovered fixes                  | Agent traces, feedback loops                   |
| Runtime context         | Live schema changes, freshness signals            | Schema introspection, observability            |

**Goal:** Export Data Product Context using existing standards (ODCS, ODPS) and contribute to improving those standards where gaps exist. Ensure any Collibra customer can start data analytics initiatives faster and in a governed way.

**Harvesting initiative:** A parallel workstream should focus on how much context we can automatically harvest to help users build and maintain Data Product context (e.g., inferring definitions from query patterns, extracting business rules from documentation). This initiative complements the Context Engine's ingestion pipeline and should be coordinated closely.

**BI tool exposure:** Exposing Data Product Context inside BI tools should be part of this initiative -- making governed definitions available where analysts already work.

### Position on Data Analytics Agents

The current position is to **not** build a standalone data analytics agent. The rationale:

- Every BI tool will ship its own analytics agent -- Tableau, PowerBI, Looker, Sigma, and dozens of others are all investing here
- Building one forces us into the BI space: stories, notebooks, and eventually dynamic dashboards
- This is not our core differentiation

**However**, not improving our product for analytics use cases or not owning the integration narrative carries risk. The recommended path is to **make Data Products the best possible context source for third-party analytics agents** rather than building the agent ourselves. We should own the context, not the consumption surface.

---

## 3. Knowledge Products (Deasy)

**Owner:** Deasy team

**What it is:** Deasy will expose Knowledge Products -- curated, packaged context pieces designed for agent consumption. These can be thought of as ready-to-use "context bundles" that agents can install or subscribe to.

**Relationship to Context Engine:** Knowledge Products are a delivery format on top of the Context Engine. The go-to-market strategy from Deasy will drive the positioning and packaging decisions here.

**Open question:** How do Knowledge Products relate to Data Product Context? Are they complementary (Knowledge Products = unstructured context, Data Products = structured context) or overlapping? This needs alignment.

---

## 4. AI Governance

**Owner:** AI Governance team

**What it is:** Discoverability of agents, guardian agents, policy enforcement, and compliance tracing.

**Relationship to Context:** At this stage, AI Governance and Context Engine can evolve separately. The workstreams are large enough to warrant independent execution. However, maintaining regular touchpoints is important because:

- Agent traces from governance feed back into the Context Engine (improving context based on real agent behavior)
- Context provenance supports audit and compliance requirements
- Guardian agents will eventually need governed context themselves

---

## 5. Data Access

**What it is:** The infrastructure that controls who (human or agent) can access which data, under what conditions.

**Why it matters now:** As Data Products become the primary unit of consumption and agents begin accessing more data products than ever before, the access control layer becomes critical. An agent querying across 50 data products on behalf of a user must respect the same access policies as the user themselves -- dynamically, at query time.

**Key considerations:**

- Row-level and column-level security must extend to agent-mediated access
- Access policies need to be context-aware (who is the agent acting for? what is the purpose?)
- The volume of access requests will increase by orders of magnitude as agentic workflows scale
- Data Access is a prerequisite for enterprise trust in any context-powered agent deployment

---

## 6. Data Marketplace

**What it is:** The discoverability layer for Data Products -- how humans and agents find the right data product for their task.

**Why it matters now:** When every team publishes governed Data Products and every agent can consume them, the number of available data products will grow significantly. Without a strong discoverability mechanism, the value of well-packaged Data Products is undermined.

**Key considerations:**

- Discoverability must work for both humans (browsing, searching) and agents (programmatic discovery, recommendation)
- Marketplace metadata should include quality signals, usage patterns, freshness, and trust scores
- The Context Engine can power marketplace search and recommendations by leveraging the knowledge graph
- Agent-to-agent discovery (A2A) is a natural extension: agents discovering and consuming other agents' capabilities

---

## Product Marketing: Telling the "Context" Story

The word "Context" risks becoming overloaded externally just as it is internally. Product Marketing needs to help differentiate:

| Concept                  | Audience                   | Message                                                                                           |
| ------------------------ | -------------------------- | ------------------------------------------------------------------------------------------------- |
| **Context Engine**       | Platform / AI teams        | "The infrastructure layer that makes your agents smarter -- without building another agent"       |
| **Data Product Context** | Data teams, analysts       | "Everything your agents need to correctly consume a data product -- definitions, patterns, rules" |
| **Knowledge Products**   | Agent builders, developers | "Pre-packaged business context your agents can install and use immediately"                       |
| **AI Governance**        | CISOs, compliance teams    | "Visibility, control, and trust for your AI agents"                                               |

The unifying narrative: **Collibra delivers trusted business context to AI agents at enterprise scale.** Each pillar addresses a different facet of that promise.

---

## Open Actions

- [ ] Align on a shared definition of "Context" and its sub-parts across pillars
- [ ] Product Marketing to produce messaging that differentiates each workstream externally
- [ ] Confirm ownership of the Data Product Context roadmap
- [ ] Clarify the boundary between Knowledge Products and Data Product Context
- [ ] Align forces and update the Q2 roadmap to reflect parallel workstreams
- [ ] Schedule recurring cross-pillar sync (suggested: biweekly, 30 min)

---

_This is a living document. Please comment directly or bring feedback to the next cross-pillar sync._
