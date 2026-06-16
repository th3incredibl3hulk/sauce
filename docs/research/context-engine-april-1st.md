---
Owner: Thibaut Collette
Date: 2026-04-01
Status: Under review
---
**What is Context?**
Context is everything an LLM needs to predict the right tokens and achieve the task at hand. What is everything? Well, that heavily depends on the agent and on the task to be done.

Generically, when thinking about context you can find different pieces:

- **Semantics / Ontology**: Ground truth for business meaning -- what terms mean, how entities relate, what constraints apply
- **Knowledge and data**: Actual documents, structured datasets, institutional knowledge, and domain-specific facts
- **Tools**: Registered APIs & actions the agent can invoke
- **Identity**: Agent auth & trust chains
- **Governance**: Live guardrails & policy enforcement

This document focuses on the first two -- semantics and knowledge -- because they are the foundation everything else depends on.

# Why

**AI agents without business context never make it to production.** The missing layer isn't more model intelligence -- it's trusted, retrievable business context.

This is not a theoretical claim. OpenAI, building over 600 petabytes and 70,000 datasets, found that answer quality is determined almost entirely by the quality of context[1]. Uber arrived at the same conclusion processing 1.2M queries monthly[2]. Snowflake's internal benchmarks show 51% accuracy without context grounding vs. ~90-95% with a semantic model.[3]

**Context infrastructure becomes critical to LLM.** Models need to know what data they have at their disposal in order to perform. They need the "map" to the company. Whoever makes it easiest for teams to assemble, curate, version-control, and deliver rich context to agents will own a very valuable and defensible position.

Today:
- Most agent builders and testers stitch context together manually. Engineers copy-paste business definitions from wikis into system prompts. Creating a lot of token inefficiency and governance issues. 
- Teams moving agents to production build large embedding pipelines without a strong ontology to guide retrieval, so results are noisy and somewhat unpredictable. 
- Context goes stale without anyone noticing -- a metric definition changes but the prompt doesn't. 
- Different sources give conflicting answers and there is no mechanism to detect or resolve the conflict. 

The result: AI agents don't make it to production.

# What: the enterprise context engine 

The Enterprise Context Engine is a **(graph-powered) infrastructure layer** that delivers governed business context to AI agents.

It is **not** an agent. 
It is **not** a conversational interface for end-users. 
It is **not** "AI Governance". 
It is the context backbone that boost agent task completion-rate while improve the token consumption for individual tasks.

We will first focus on making **Data Analysis** and **Data Engineering** agents smarter.

## High-level
### Context split
In order to operate we will simplify how information is ingested into the context and how it is actually structured.

Context is split between **Ontology**, **Rules** and **facts**

- **Ontology** defines the structure: what entities exist, how they relate, what properties they have. It's the skeleton of a domain's knowledge -- the types of things, the types of relationships, and the constraints between them.
- (**Rules** encode business logic and behavior: how metrics are calculated, what filters apply, what exceptions exist, what policies govern decisions.)
- **Facts** are specific instances of knowledge that are not necessarily generic but can be important in specific cases. "Revenue = SUM(amount) WHERE status = 'completed'", "Table X has duplicates -- dedup on user_id and event_date", "The Q3 migration changed country code encoding."

An ontology without rules or facts is an empty schema. Rules/facts without an ontology are unstructured noise. Together they form actionable, retrievable context, the map to the data.

### Context hierarchy

Not all context lives at the same level. Some knowledge is universal to an entire business domain -- the entities, the canonical metric definitions, the cross-cutting rules. Other knowledge is local to a specific use case -- the join hints for a particular set of tables, the quirks of a specific pipeline, the instructions that make one agent effective. Mixing both into a flat store creates noise. Separating them into a hierarchy keeps retrieval precise and governance manageable.

```
┌─────────────────────────────────────────────────────────────────────┐
│  **DOMAIN**                                                         │
│                                                                     │
│  Ontology: entity types, relationships, constraints                 │
│  Rules: glossary terms, metric definitions, policies, conventions   │
│  Facts: domain-wide truths, caveats                                 │
│                                                                     │
│  ┌──────────────┐  ┌──────────────┐  ┌────────────┐                 │
│  │  PROJECT A   │  │  PROJECT B   │  │ PROJECT C  │                 │
│  │              │  │              │  │            │                 │
│  │ Scoped, local│  │ Scoped, local│  │ Scoped     │                 │
│  │ knowledge    │  │ knowledge    │  │ knowledge  │                 │
│  │              │  │              │  │            │                 │
│  │ Inherits     │  │ Inherits     │  │ Inherits   │                 │
│  │ from Domain  │  │ from Domain  │  │ from Domain│                 │
│  └──────────────┘  └──────────────┘  └────────────┘                 │
└─────────────────────────────────────────────────────────────────────┘
```

**Domain** = broad, shared, governed knowledge. Updated by data teams and governance workflows. Covers an entire business area. Contains the ontology, cross-cutting rules, and canonical facts. Think of it as the "reference library."

**Project** = specific, local, agent-level knowledge. A project can be a **set of data products within a domain**, scoped for a specific agentic use case. Contains project-specific facts (e.g., join hints, quirks, sample queries in the case of the data product), has its own evals, and agent-specific instructions.

Projects **inherit** from their Domain. An agent working within a Project gets the Domain ontology + rules as foundation, plus the Project's local facts and overrides. If a Project fact conflicts with a Domain fact, it is flagged (not silently overridden).

Over time, a Project evolves from a passive context container into a full agent deployment unit -- bundling context, tools, and instructions into something that can act autonomously. More on this below.

### Context pipeline

Whether building Domain-level or Project-level context, the pipeline follows the same three stages:

```
Ingestion --> Graph creation --> Context retrieval
```

- **Ingestion**: Ingest content from different sources (catalog, structured, unstructured)
- **Graph creation**: Build and version a Domain's ontology + rules/facts, then scope into Projects
- **Context retrieval**: Expose context via MCP servers, Skills, SDKs, and direct integrations

An admin **Studio** (CLI + UI) allows configuration of the system.

Traces are a critical part of the pipeline -- they capture how context was used by agents, what worked and what didn't. This feedback loop is what keeps context alive and improving. More on traces in the deep-dive below.

## Deep-dive

### Ingestion

Sources feed into the **Ontology, rules and facts builder** -- the pipeline that processes raw inputs into structured domain knowledge.

| Source                      | What It Provides                                                       | Example                                                                            |
| --------------------------- | ---------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| **Glossaries**              | Business term definitions, approved vocabulary, disambiguation         | "Revenue" means net revenue after refunds, not gross bookings                      |
| **Data catalog**            | Table/column schemas, lineage, data quality scores, ownership          | Column `country_code` is VARCHAR(3), owned by Data Platform, freshness SLA = 24h   |
| **Unstructured data**       | Documents, contracts, knowledge articles split into knowledge product  | Compliance policies, onboarding docs, Slack-exported tribal knowledge              |
| **Code repo and pipelines** | Transformation logic, DAG structure, dbt models, pipeline dependencies | dbt model `fct_orders` joins on `customer_id` and filters `status != 'cancelled'`  |
| **Data platforms**          | Historical SQL queries, Jupyter/Collibra notebooks                     | Usage patterns, common joins, popular filters -- the "institutional muscle memory" |
### Domain Layer
The Domain layer holds the broad, shared knowledge about a business domain -- the canonical definitions, relationships, and rules that all Projects and agents within that domain inherit. It is curated by domain owners and governance workflows, and serves as the single source of truth that keeps every downstream agent grounded in consistent business meaning.

#### Domain ontology
The ontology defines the **structure** of a domain's knowledge:
- Entity types (e.g., Customer, Order, Product, Campaign)
- Entity attributes (e.g., Customer.region, Order.status, Product.tier)
- Relationship types (e.g., "Customer places Order", "Campaign targets Segment")
- Hierarchy (e.g., Product Pillar > Product Group > Feature > Component)

The ontology is built **semi-automatically**: use existing structured data (Business Glossary, ODCS/ODPS .yaml files, relational schemas) as the skeletal ontology, then use unstructured data and LLMs to populate and extend it.

#### Domain rules
Rules encode the **behavior and logic** of a domain:
- Metric definitions ("Active Users = users who logged in at least once in the last 30 days, excluding test accounts and internal employees")
- Business logic ("For Tier 4+ accounts, churn is defined as ARR dropping below 80% of prior year")
- Conventions ("Summary fields follow the pattern [Team] - Description")
- Policies ("All PII fields must be masked in non-production environments; data older than 2023 uses ISO-2 country codes; 2023+ uses ISO-3")
- Exceptions ("All-you-can-eat customers (~16 accounts with >10,030 licenses) are excluded from utilization analyses")

#### Properties
- All changes are versioned: Every change is tracked. Rollback is possible. Git-like history. No branching to start with
- Can be manually edited: Human experts refine auto-generated content. Manual edits are stored separately so they can be added on top of a newly generated graph.
- Conflicting facts are highlighted by an agent. Detected by cron agent as well as through traces

### Project Layer
A **Project** is a scoped working context for a specific agentic use case. It sits within a Domain and inherits the Domain's ontology and rules.

**E.g.: A Project is a set of Data Products within a Domain.**

Each Project contains:

| Component                    | Description                                                                        |
| ---------------------------- | ---------------------------------------------------------------------------------- |
| **Description**              | What this project is for, what agents should know before operating                 |
| **Inherited Domain context** | Ontology + Rules from the parent Domain (read-only from the Project's perspective) |
| **Project-specific Facts**   | Local knowledge: join hints, quirks, sample queries, corrections from users        |
| **Evals**                    | Test cases to measure agent quality within this project's scope                    |
| **Agent instructions**       | Specific prompts, tool configurations, behavioral guidelines                       |

**Exposure:**
- Built and exposed as a **Skill** (e.g., Claude Code skill, OpenAI custom GPT)
- `search_context` tool exposed via MCP
- **One MCP server with different API key per Project**

### Facts

Facts are atomic pieces of verified knowledge. You can find them at Domain or Project level

- **Domain Rules**: when a fact is general enough to be canonical ("Table X always requires dedup on user_id"), it gets promoted to the Domain level through a governance workflow
- **Project Rules**: when a fact is local ("For this specific analysis, exclude Q3 2024 data due to migration"), it stays at the Project level

Some facts are permanent ("Table X always requires dedup on user_id"). Others are temporal and carry an expiration date ("Exclude Q3 2024 data due to migration" -- valid until backfill is complete). Expired facts are automatically flagged for review.

Facts are generated by:
- Human experts (manual editing via Studio)
- Dedicated API / tool 'Add facts', 'Remove facts' (user says "that's wrong, revenue excludes refunds" -- correction becomes a fact)
- New ingestion algorithm

### Traces (and their importance)

Traces are execution logs of agent reasoning and decisions:
- What context was retrieved
- What tools were called
- What decisions were made and why
- What the outcome was
  
Traces are of critical importance. They are the mechanism that keeps context aligned with the reality of the business. When trace analysis reveals recurring patterns -- e.g., "agents consistently fail on queries involving table Y" -- those patterns can be captured as new **Facts**. When traces surface conflicting or outdated context, they trigger warnings to the Domain or Project maintainers. Without traces, context is static and decays silently.

*More importantly, traces are the natural bridge to **AI Governance**. Once traces are fully integrated into the context lifecycle, they provide the visibility, auditing, and compliance layer that AI Gov needs. This is likely the inflection point where Context Engine and AI Gov efforts converge -- the Context Engine produces and governs the context, AI Gov monitors and enforces how agents use it.* 

### From projects to agents

**Agents** are the actual consumers of project context. Today, Projects and agents are loosely coupled -- an agent queries a Project's context but is defined elsewhere. The natural evolution is for Projects to become full agent definitions: a Project already bundles context, tools, instructions, and evals -- the exact ingredients an agent needs to operate. Once this mapping is formalized, Collibra becomes an **A2A / ACP-compatible agent catalog** where each Project is a deployable, governed agent.


---

## Zoom: Data Product context

#### Context dimensions of a successful Data Agent

Building an effective data analysis agent requires context across 8 distinct categories. 

| #     | Category                              | What it contains                                                                                    | Why an agent fails without it                                                                                  | Context piece | Example                                                                                                                                                                                         |
| ----- | ------------------------------------- | --------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- | ------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **1** | **Business & General Context**        | What the data product is, who owns it, its purpose, the business domain it serves                   | Agent doesn't know *what* to analyze or *why*                                                                  | Ontology      | "This data product covers ARR and renewal data for the Sales Analytics team. Primary consumer is the QBR deck for the board"                                                                    |
| **2** | **Metrics Definitions**               | Governed calculations, formulas, the "20% of the semantic layer that matters"                       | Agent invents its own metric definition. CFO gets a wrong number. Trust collapses                              | Rules         | "Net Revenue Retention = (ARR at end of period - contraction - churn + expansion) / ARR at start of period. Exclude 'all-you-can-eat' accounts (>10,030 licenses)"                              |
| **3** | **Joins & Relationships**             | Valid join paths, cardinality, dedup logic, which tables should never be joined directly            | Agent makes incorrect join assumptions, silently duplicating or excluding rows                                 | Rules         | "Always join `orders` to `customers` via `customer_id`. Never join `orders` directly to `sessions` -- use the `order_sessions` bridge table, dedup on `session_id`"                             |
| **4** | **Business Logic & Filters**          | Standard filters, time grains, transformations, segmentation rules, edge cases                      | Agent applies wrong filters. "Active users" means something different in every company                         | Rules         | "Active User = logged in within 30 days AND `exclude_from_reporting_c` is FALSE AND `account_type` != 'Former Customer'. For V3 licenses, use `total_writers_c`; for V4, use `total_creator_c`" |
| **5** | **Event Types & Lifecycle**           | What events exist, their states, transitions, what triggers them                                    | Agent misinterprets event data, confuses states, or queries the wrong lifecycle stage                          | Facts         | "Opportunity stages: Prospecting → Qualification → Proposal → Negotiation → Closed Won/Lost. Renewal opportunities have `opportunity_type = 'Renewal'`"                                         |
| **6** | **Data Quality & Caveats**            | Known issues, freshness, encoding changes, null semantics, temporal boundaries                      | Agent confidently reports from stale or broken data                                                            | Facts         | "Table `usage_daily` updates at 3am UTC. Values before 2023 use ISO-2 country codes. Column `amount` is nullable but should not be -- treat nulls as $0 for aggregation"                        |
| **7** | **Sample Queries & Patterns**         | Golden SQL examples, common analytical patterns, frequently used CTEs                               | Agent writes syntactically correct but semantically wrong SQL. Few-shot examples dramatically improve accuracy | Content       | "To calculate monthly churn: [golden SQL]. To segment by ARR tier: [golden SQL with tier definitions]"                                                                                          |
| **8** | **Organizational & Tribal Knowledge** | Who asks for what, institutional quirks, undocumented conventions, the knowledge in analysts' heads | Agent produces technically correct analysis that misses the point entirely                                     | Facts         | "When leadership says 'engagement' they mean DAU/MAU. The 'Moments That Matter' framework requires joining `mtm_events` with `renewal_dates`. QBR decks always show trailing 4 quarters"        |
This taxonomy partially comes from analyzing 370 real SQL notebooks from Collibra's own Product Analytics team (see [Context Analysis - Data Analysis at Collibra.md](Context Analysis - Data Analysis at Collibra.md)). The hidden dimensions (4-8) are as important as the obvious ones (1-3), because they determine *what* to analyze and *how to interpret it*, not just how to write SQL.

#### Data Products project context

A Data Product is a specific kind of source that allows exposing as much context as possible about this data. It heavily relies on existing standards like Data Contracts (ODCS) and potentially the Data Product specification ODPS but also the semantic/metrics layers like OSI, Cortex, Databricks, ...

```
Data Product
├── Output Port
│    └─Tables ──→ Columns
│       └── Notebooks (table-level)
├── Business Terms
├── Notebooks (product-level)
└── Other linked item
```


---

# How: the project
## Key milestones and dates

| Milestone                                | Date             |
| ---------------------------------------- | ---------------- |
| Approach validated                       | **April 8**      |
| Board presentation (+ a basic prototype) | **April 17**     |
| Scope 1 working prototype                | **End of April** |
| First customers using                    | **May/June**     |
| First ARR                                | **Q3 2026**      |
| $500K ARR target                         | **EoY**          |
| (ideally) $10M ARR                       | **Y2**           |
| (ideally) $100M ARR                      | **Y5**           |
## Scopes
### Scope1
A versioned context built from
- Ontology builder from Glossary and Knowledge Products (as text files)
- Projects context builder focused on Data Agent use case

Project context available as a (readonly) git repository with a hierarchy of .md files
`search_context(project, version, query)` available through HTTP or MCP
Project context can be exported into a "skill" Claude

**Infrastructure:**
- Docker compose stack (backend + studio)
- Studio allows manual file edition (+ basic chat to test context retrieval?)
- LiteLLM BYOM + BYO Embedding for the context builder
- Available in SaaS (one click) or on-premise

**Evaluation goal:** Publish a whitepaper about impact on writing SQL -- task achievement rate and token consumption on the Data Product scope, using external eval tools (Spider 2.0, etc.). Evals are run in distinct tooling

### Scope 2: Improved retrieval

Potentially upgrade from grep-based `search_context` to:
- Full graph traversal
- Embedding-based semantic search
- Hybrid retrieval (graph + vector)

First integrations:
- Collibra, Purview, ?(Databricks, Snowflake, Atlan, Alation)
- Deasy Knowledge Products
- Ideally: Claude, Copilot, OpenAI?

### Scope 3: Facts 
Add new apis and MCP tools to add/remove facts to any projects.
Agent to automatically suggest new rules and facts to be added or removed through a PR-like system.

### Scope 4: Agents

- Projects become "Agents" that are **ACP and/or A2A-compatible**
	- The partnership element and the discoverability are critical
- Agents are defined with system prompt, context and tools
- Basic evals at the agent level
- **First integration with AI Gov**

### Future
- Deeper integrations (catalog connectors, BI tools, orchestration platforms)
- Full trace lifecycle: collection, analysis, fact extraction, governance handoff
- Down the road: a complete agentic runtime where the Context Engine is not just the knowledge layer but the orchestration backbone for enterprise agents

## Question: investment level for Data Product context and agentic behavior
- How much are we investing in the specificities of analytics agent?
- Should it happen from Context team or Data Product team?
- Should it be displayed from the main product as soon as the next releases?

## Responsibilities of each team related to Context

| Stream                   | Responsibility                                                                                                                                                                                                                                |
| ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Context Engine**       | Build and operate the infrastructure layer that powers agentic workflows. Define the context model (ontology, rules, facts), the pipeline, and the retrieval APIs. Own alignment on what "context" means across the platform                  |
| **Data Product team**    | Provide the richest possible ODCS/ODPS definitions and dense relationships within Data Products. Make it easy for Data Product Owners to create high-quality data products from catalog integrations -- ideally with agent-assisted authoring |
| **AI Gov**               | Parse and display agent traces for company-wide visibility. Expose a "Guardian Agent" system for policy enforcement. Primary consumer of trace data produced by the Context Engine                                                            |
| **Maestro**              | Automate work inside Collibra that creates or enriches context pieces (e.g., auto-tagging, relationship extraction, quality scoring)                                                                                                          |
| **Data Analytics teams** | Build the internal Analytics agent as a first-party use case. Stress-test the context architecture against real analytical workflows. Act as the internal dogfooder for quality feedback                                                      |
| **Marketing**            | Position the platform as context-ready ahead of product launches. Build the narrative around Data Products and Semantics as context products -- this messaging should start now, not after GA                                                 |

# Operating Model
### Team

| Role             | Person              | Focus                                                                                                |
| ---------------- | ------------------- | ---------------------------------------------------------------------------------------------------- |
| Builder          | Thibaut (full time) | Product definition, field iteration, customer campaigns, product marketing content, code with agents |
| Builder          | Connor              | TBD                                                                                                  |
| Builder          | Leo                 | TBD                                                                                                  |
| Engineering      | Charlie             | TBD                                                                                                  |
| Support/Research | Erkan               | Evals, iterations, content creation                                                                  |
| FDEs             | ???                 | 3 roleS?                                                                                             |
### Budget (to be decided)
- Extensive token usage for development and demos
- Fixed budget pool to easily test different tools without need for approvals

### Key Principles
- Small team, high speed
- Pivot-ready: single focus with ability to change direction
- Outside of the main pillars in terms of architecture, processes and releases

## Competitive Landscape

### Direct Competitors

| Company        | Threat Level           | What They Do                                                                                                                                                        | Why It Matters                                                                                                                                                                                                                                                                                                 |
| -------------- | ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Atlan**      | High                   | "The context layer for the AI-native enterprise." 80+ connectors, MCP server, AI Governance Studio, OSI founding member                                             | Owns the category narrative. Broadest connector ecosystem. Pivoted their entire marketing strategy around Context. "Context Studio" ships with evals and traces from day one. Their data-product-centric approach may limit flexibility, but they are first to market with the right story                      |
| **Alation**    | Medium                 | "Knowledge semantic layer." Document Hubs for glossaries and metrics. Acquired Numbers Station AI (May 2025) for agentic capabilities                               | Deep enterprise adoption (Cisco, Nasdaq, Pfizer). Numbers Station acquisition adds agentic AI capability. Added "talk with your data" features inside the platform. No clear signal yet that Collibra customers are asking for this -- but the capability gap is real                                          |
| **Snowflake**  | Medium (platform risk) | Semantic Views + Cortex Analyst. OSI co-lead. Gravitational center for the ecosystem (Honeydew, RelationalAI, AtScale all build on Snowflake directly)              | Platform owns the data. Native execution = zero data movement = massive distribution advantage. Can bundle context capabilities "for free." Weaker on unstructured data. New CEO is AI-focused with a search-engine background -- expect aggressive moves                                                      |
| **Databricks** | High                   | Unity Catalog + Metric Views (GA mid-2026) + AI/BI Genie. Metrics as first-class assets in Unity Catalog                                                           | Same platform advantage as Snowflake. Unity Catalog is strong for lineage and discovery. Genie signals an ambition to become the AI-native BI layer. Combined with their ML/AI ecosystem, they can offer end-to-end context-to-agent without leaving the platform                                              |


### Interesting Projects (watch, learn from, potentially partner)

| Company                   | What They Do                                                                                                                                                                            | Why They're Interesting                                                                                                                                                                                            |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Credible**              | "Context engine for the AI era." Built on Malloy (open-source, from ex-Looker team). Git-based version control for semantic models. Early access only                                   | Closest to our vision architecturally. Malloy is a credible open standard. Code-first governance approach. Watch for product evolution                                                                             |
| **Jedify**                | "Semantic Fusion" -- auto-generates adaptive context from structured + unstructured data. Deep research agent. Live enterprise customers in gaming and e-commerce                       | Unique fusion of unstructured business context with structured data. Research agent is rare. Their approach to auto-generation informs our ontology builder                                                        |
| **Collate/OpenMetadata**  | RDF-based Semantic Intelligence Graph + AI Studio + AI SDK + MCP server. 3000+ deployments, open-source foundation. OSI member (Feb 2026)                                               | Open-source moat. RDF-based graph is formally rigorous. AI Studio no-code agent builder is a compelling pattern. Watch their open-source-to-commercial conversion                                                  |
| **Zaimler**               | "Context infrastructure for the agentic era." Founded by ex-LinkedIn KG architect + ex-Visa VP Eng. Knowledge-distilled models, ontology automation. Stealth/seed stage                 | Exceptional founding team pedigree for this exact problem. Their knowledge graph approach could leapfrog catalog-based competitors. Very early but could become a threat                                           |
| **Rippletide**            | Decision Context Graph -- typed hypergraph for facts, provenance, policies, intent, and causal traces. Runtime governance with policy-as-code. MCP-based context graph for agent memory | Closest to the "decision traces" concept from Foundation Capital. Their temporal validity model is strong. Their context graph MCP tools (remember, recall, relate, invalidate) are a reference for our API design |
| **RelationalAI**          | Knowledge graph system with formal ontologies running natively in Snowflake. Declarative reasoning language (Rel). Graph neural networks for predictive analytics                       | Most formally rigorous approach. Ontological reasoning + constraint enforcement goes beyond semantic layers. High barrier to entry but deep-tech differentiation for complex domains                               |
| **TrustGraph**            | "Context Cores" -- portable, versioned bundles of processed context. Treats context like code (build, test, version, promote, rollback)                                                 | Their versioning model aligns with our git-clonable approach. Context Cores concept directly maps to our Domain + Project model                                                                                    |
| **Schemantic**            | Schema-driven context for LLMs. Translates database schemas into LLM-friendly representations with business context layered on top                                                      | Lightweight, schema-first approach validates that structure matters more than embeddings. Interesting reference for our ontology-from-schema pipeline                                                              |
| **Neo4j (Context Graph)** | Open-source `create-context-graph` toolkit. Builds knowledge graphs from documents and exposes them as LLM context via graph traversal                                                  | Graph-native retrieval is directly relevant to our architecture. Neo4j's brand gives the "graph for context" pattern legitimacy. Watch for adoption signals                                                        |
| **Zep**                   | Long-term memory and context engine for AI assistants. Extracts facts from conversations, builds knowledge graphs, provides temporal context retrieval                                  | Their fact extraction from conversations maps to our traces-to-facts pipeline. Temporal validity model is mature. Strong open-source community                                                                     |
|                           |                                                                                                                                                                                         |                                                                                                                                                                                                                    |
# Technical Considerations

### How Ontology Building Works (Scope 1)

The ontology builder is **LLM-assisted with strong human-in-the-loop**. It is NOT a fully automatic pipeline.

#### The process

1. If a Business Glossary exist, it tries to convert existing Business Terms and their relations into an ontology-like format.
2. Same for metrics
3. Domain ontology agent then runs
	1. Suggests new entity and relations
	2. Suggests duplicates
	3. Suggests rules
	4. Suggests facts
4. Domain owner can review the suggestion and bulk add them, or edit them
5. Domain owner can add missing facts
6. Approved ontology is versioned
7. New facts can be added
==TODO add a graph==
#### Key design decisions

1. **LLM generates, humans approve.** The LLM drafts the ontology structure and proposes file organization. Humans (domain owners) review via a PR-like workflow. 
	1. An "impact score" decides if a change needs human approval.

2. **PR model for changes.** When new docs are ingested, or when an agent discovers a correction, the system generates a proposed change (like a git diff). This change is routed to the **Owner** of the affected Domain or Project. The owner can approve, edit, or reject -- just like a code PR.

3. **Triggered updates.** PRs are generated when:
   - A new source is added/removed to the ingestion pipeline (new table, new document)
   - An agent or user submits a fact correction
   - A scheduled re-scan detects schema drift or new data
   - The LLM identifies an improvement to the ontology structure

4. **File organization is LLM-proposed, human-validated.** The LLM decides how to split and organize the `.md` files (by entity, by metric category, by domain area). The human validates that the organization makes sense for the domain. This is important because the file structure directly affects grep-based retrieval quality in Scope 1.

5. **Incremental, not big-bang.** The ontology starts small (seed from Business Glossary + ODCS .yaml) and grows through use. Each fact correction, each new source, each human edit makes it richer. The PR model ensures quality doesn't degrade as it grows.

### Other Technical Considerations

1. **Retrieval strategy** - Starts with a "grep with progressive disclosure" while we investigate how our GraphRAG can perform. 

2. **Token efficiency** -- TODO

3. **Versioning** - Treat context like code. TrustGraph's "Context Cores" concept (portable, versioned bundles of processed context) aligns with our git-clonable approach. 

4. **Incremental updates vs. rebuilds** -- Incremental updates are critical early in the process to guarantee that not too many changes are pushed through. The PR model provides a natural quality gate.

---

# NOT VALIDATED 
## Skills Registry: Company-Wide Context Distribution

The Components Drawing flags "Skills Registry ???" as an open question. After considering the architecture and the GTM implications, the answer is: **yes, and it may be one of the most important features to include early.**

### What is the Skills Registry?

A Skills Registry is a **company-wide catalog of published context packages** (Skills) that any agent or conversation can discover, subscribe to, and consume. Each Skill is a versioned, governed bundle of context from a Project -- exposed via MCP, Claude Skills, OpenAI custom GPTs, or direct API.

```
┌─────────────────────────────────────────────────────┐
│                 SKILLS REGISTRY                     │
│  Company-wide catalog of published context packages │
│                                                     │
│  ┌──────────┐  ┌──────────┐  ┌──────────────────┐   │
│  │ Sales    │  │ Product  │  │ Engineering      │   │
│  │ Analytics│  │ Telemetry│  │ Jira + Codebase  │   │
│  │ Context  │  │ Context  │  │ Context          │   │
│  │ v2.3     │  │ v1.1     │  │ v4.0             │   │
│  └──────────┘  └──────────┘  └──────────────────┘   │
│       │              │               │              │
│       ▼              ▼               ▼              │
│  Any agent, any conversation, any tool              │
│  (Claude, ChatGPT, Copilot, custom agents)          │
└─────────────────────────────────────────────────────┘
```

### Why this matters

1. **Boosts all agents and conversations company-wide.** A Skill published from the Sales Analytics Domain doesn't just help the data agent -- it helps the CFO asking Claude a question, the PM in ChatGPT, the analyst in Copilot. Every AI interaction in the company gets smarter because context is available, not siloed.

2. **Enables AI Governance naturally.** Every Skill is versioned, has an owner, and tracks who consumes it. This means:
   - **Visibility**: governance teams can see what context is being served to which agents
   - **Control**: owners can approve/revoke access, version changes go through PRs
   - **Auditability**: traces can reference which Skill version was used for a given answer
   - **Compliance**: context packages can be reviewed and certified (e.g., "this metric definition is board-approved")

3. **Creates the distribution mechanism we need.** The invisible value problem (section 15) is that context layers get no credit. A Skills Registry makes context **visible and discoverable** -- users can browse available Skills, see what context their agents have access to, and request new Skills for uncovered domains.

4. **Context-as-code meets context-as-product.** Each published Skill is:
   - **Versioned** (v1.0, v1.1, v2.0 -- like a software release)
   - **Owned** (a team or individual is responsible for its accuracy)
   - **Pushed** (actively deployed to agent configurations, not passively available)
   - **Tested** (evals run before publishing to ensure quality doesn't regress)

### How it connects to the architecture

| Architecture Component | Skills Registry Role |
|---|---|
| **Domain** | A Domain can publish one or more Skills from its ontology + rules |
| **Project** | A Project's context becomes a publishable Skill when the owner marks it as ready |
| **Facts** | User corrections in one Skill flow back to the Project, improving future versions |
| **Traces** | Trace metadata includes the Skill ID + version, enabling AI Gov to track context lineage |
| **Studio** | Studio is where owners manage, version, and publish Skills |

### When to build it?

**Not Scope 1, but designed for from the start.** Scope 1 delivers one MCP server per Project with an API key. The Skills Registry is the natural evolution: it adds discovery, versioning, access control, and company-wide distribution on top of that primitive.

If the Context Engine delivers value, the first request from enterprise customers will be: "How do I make this available to all my teams?" The Skills Registry is the answer. Building the underlying data model (Skill = versioned Project Context + owner + access policy + evals) into Scope 1 -- even if the registry UI comes later -- avoids a painful retrofit.

### Open questions for Skills Registry

- **Discovery model**: flat catalog, or organized by Domain? Search-based, or browsable?
- **Push vs. pull**: are Skills automatically available to all agents, or do agents/users subscribe?
- **Cross-domain composition**: can an agent consume multiple Skills simultaneously? How are conflicts resolved?
- **Certification workflow**: can a Skill be "certified" by governance as the single source of truth for a given topic?
- **External Skills**: can third-party context packages (e.g., industry ontologies, regulatory frameworks) be imported into the registry?




**Question from Felix**
- How to be included in Foundry
- 