---
Owner: Thibaut Collette
Date: 2026-04-08
Status: Under review
---

**What is Context?**
Context is everything an LLM needs to predict the right tokens and achieve the task at hand. What is everything? Well, that heavily depends on the agent and on the task to be done.

AI agents don't fail because models aren't smart enough. They fail because they don't know what data they have access to, what a specific term means for this company, this business unit or this user.

The missing layer isn't more intelligence — it's trusted, retrievable business context.

**Task completion rate collapses without structured context.**
Snowflake's internal benchmarks show 51% accuracy without context grounding vs. ~90–95% with a semantic model[^1]. OpenAI, building over 600 petabytes and 70,000 datasets, found that answer quality is determined almost entirely by the quality of context[^2]. Google Research formalized this in an ICLR 2025 paper, showing that when context is sufficient, hallucination drops dramatically — and when it isn't, even RAG can increase hallucination by making the model overconfident[^3]. This is true on all benchmarks.

**Token consumption explodes without organized context.** Multi-turn conversations routinely balloon to 10k+ tokens when only a fraction would be required for the very specific task[^4]. This might be acceptable when a human starts the conversation, but at agentic scale where hundreds of tool calls are autonomously executed, that inefficiency compounds into context exhaustion and outright failure. Anthropic's own evaluations found that structured context management reduced token consumption by 84% [^5] in 100-turn workflows — the difference between an agent that completes the task and one that stalls mid-run.

In parallel, most AI projects never make it past the pilot stage. Enterprises report that 80–90% of generative AI proofs-of-concept fail to reach production -- not because the models can't perform, but because hallucination rates remain too high and task completion too unreliable for business-critical workflows. Without structured context, teams spend months fine-tuning prompts and building guardrails that address symptoms rather than the root cause: the agent simply doesn't know enough about the business to act correctly.

Today, individual users are trying home-made solutions. Engineers copy-paste business definitions from wikis into system prompts. Marketing teams share a library of skills in Notion. The most advanced teams build embedding pipelines that are hard to maintain. But patterns are emerging. Andrej Karpathy recently outlined a personal LLM wiki that incrementally compile raw sources into structured, interlinked markdown wikis — persistent knowledge bases that compound over time instead of rediscovering context from scratch on every query[^6].

Whoever makes it easiest for teams to assemble, curate, version-control, and deliver precise business context to agents will improve task completion at given token cost while finally getting AI projects from pilot to production.

# What: DeasyLabs context engine

The DeasyLabs context engine is a **context infrastructure layer** that delivers business context to AI agents.

## Definitions

### Projects

All context is organized into **Projects**. A Project is a self-contained unit of knowledge scoped to a specific use case, agent, or user.

```
┌──────────────┐  ┌──────────────┐  ┌────────────┐
│  PROJECT A   │  │  PROJECT B   │  │ PROJECT C  │
│              │  │              │  │            │
│ Ontology     │  │ Ontology     │  │ Ontology   │
│ Facts        │  │ Facts        │  │ Facts      │
│ Instructions │  │ Instructions │  │ Instructions│
│ Evals        │  │ Evals        │  │ Evals      │
└──────────────┘  └──────────────┘  └────────────┘
```

**Project** = a scoped collection of knowledge -- ontology, facts, agent-specific instructions, and evals. Contains everything an agent needs: entity definitions, join hints, quirks, sample queries, and operational rules.

The "Project" scope is by definition "mutable", can target different architectures, and is the critical feature that will enable two parallel go-to-market motions. See [[#^a5601a|Go to market]].

Also, **everything is hypermedia.** Every entity in the knowledge graph is a concept with a canonical URL. Each concept carries **properties** (data about where you are), **directions** (links to where you can go next), and **actions** (what you can do here). This means agents don't need a map of the entire graph upfront; they discover what's available by following links, the same way a browser navigates the web.

### Facts

## Pipeline

The value of the Context Engine is not just building the knowledge base -- it's **keeping it alive**. Context decays the moment it's created. The pipeline is designed around continuous maintenance, not one-shot ingestion.

The pipeline has four parts: **Creation**, **Retrieval**, **Maintenance**, and **Human in the loop** .

### 1. Creation: bootstrapping the knowledge graph

The **Creation Agent** builds the initial ontology and facts from existing sources. It is an LLM-assisted process with human review.

| Source                      | What It Provides                                                       | Example                                                                            |                                 |
| --------------------------- | ---------------------------------------------------------------------- | ---------------------------------------------------------------------------------- | ------------------------------- |
| **Glossaries**              | Business term definitions, approved vocabulary, disambiguation         | "Revenue" means net revenue after refunds, not gross bookings                      | Collibra, Atlan, Alation, ...   |
| **Unstructured data**       | Documents, knowledge articles split into knowledge products            | Compliance policies, onboarding docs, Slack-exported tribal knowledge              | Confluence, GDrive, Notion, ... |
| Local folders               | Project files, internal datasets, exported reports, ad-hoc analyses    | CSV exports, Excel models, local dbt projects, analyst notebooks                   |                                 |
| **Code repo and pipelines** | Transformation logic, DAG structure, dbt models, pipeline dependencies | dbt model `fct_orders` joins on `customer_id` and filters `status != 'cancelled'`  |                                 |
| Spreadsheets and tables     | Metric definitions, mapping tables, lookup values, business rules      | Finance model with ARR calculations, mapping of region codes to business units     | Google Sheets, Excel            |
| Conversations               | Tribal knowledge, decision rationale, clarifications, edge cases       | "We exclude APAC from that metric because of the FX adjustment" buried in a thread | Slack, Teams                    |
| **Data platforms**          | Historical SQL queries, Jupyter/Collibra notebooks                     | Usage patterns, common joins, popular filters -- the "institutional muscle memory" |                                 |

The Creation Agent:

1. Converts structured and unstructured sources into a skeletal ontology
2. Parses unstructured documents to extract entities, relationships, and facts
3. Proposes a file organization for the knowledge graph (.md files by domain area)
4. Submits the result as a PR-like proposal for the Domain owner to review, edit, or approve

The output is a **Domain knowledge graph** containing:

- **Ontology**: entity types (e.g., Customer, Order, Product), attributes (e.g., Customer.region, Order.status), relationship types (e.g., "Customer places Order"), and hierarchies (e.g., Product Pillar > Product Group > Feature)
- **Facts**: metric definitions, business logic, conventions, policies, exceptions, domain-wide truths, caveats, temporal knowledge

Creation is a starting point, not an end state. The knowledge graph is designed to grow and improve continuously through the Maintenance Agent and human editing.

### 2. Maintenance: keeping context alive

This is where most of the ongoing value lives. The **Maintenance Agent** continuously incorporates new knowledge, detects problems, and proposes improvements to the knowledge graph. Critically, the backend tracks the **provenance of every fact** -- which source document, query, or conversation it was extracted from. When a source file changes, is deleted, or introduces a conflict, the system can trace back to the origin and flag affected facts for review, pointing domain owners to the exact sources that need reconciliation.

#### Inputs to the Maintenance Agent

| Input                            | How it works                                                                                                                                                                                                                               | Example                                                                                             |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------- |
| **`add_fact` / `remove_fact`**   | A user or agent submits a fact via API or MCP tool. The Maintenance Agent places it at the right location in the graph (Domain or Project level) and proposes the change.                                                                  | User says "revenue excludes refunds" → agent creates a fact in the correct metric definition file   |
| **Fact expiration**              | Facts can carry an expiration date. When a fact expires, the Maintenance Agent flags it for review -- the domain owner can renew, update, or remove it. This prevents stale context from silently degrading agent performance.             | Fact "Q4 target is $12M" expires on 2026-01-01 → agent flags it for the Revenue domain owner        |
| **Changes to unstructured docs** | When a document is added or updated in a connected source, the agent parses it and extracts new facts or ontology extensions. For updates, it diffs against previously extracted facts and proposes additions, modifications, or removals. | New compliance policy is uploaded → agent extracts PII masking rules and proposes them as new rules |
| **Agent traces**                 | Execution logs from agents using the context. The agent analyzes patterns to surface missing or incorrect context                                                                                                                          | Agents consistently fail on queries involving table Y → agent proposes a new fact about table Y     |

#### What the Maintenance Agent does

- **Incorporates new facts** at the right location in the graph, respecting the Domain/Project hierarchy
- **Detects contradictions and discrepancies**: when a new fact conflicts with an existing one, the agent flags both and proposes a resolution
- **Suggests edits** to the knowledge graph: corrections, clarifications, merges of duplicate concepts
- **Suggests structural changes**: reorganizing files, splitting overgrown entities, ...
- **Flags stale content**: expired temporal facts, facts contradicted by recent traces, orphaned entities

All proposals from the Maintenance Agent go through a **PR-like review workflow**. An "impact score" determines whether a change can be auto-approved or needs human review.

### 3. Human editing: the knowledge graph, exposed as files

The source of truth is a **rigorous graph structure** -- typed entities, validated relationships, and enforced constraints that power search, traversal, and retrieval at scale. But the graph is **exposed to users as .md files** -- a deliberate choice that maximizes adoption and lowers the barrier to contribution. Users read and edit familiar markdown; the engine keeps the graph in sync behind the scenes, giving agents the performance and search capabilities of a structured graph without forcing humans to interact with one directly.

This means:

- Domain owners can edit context directly in **Studio** (CLI + UI) or in any text editor
- Manual edits are first-class citizens, tracked the same way as agent-generated changes
- The file structure directly affects retrieval quality -- organization matters and is itself a reviewable, editable artifact

At any point, a human can override, refine, or restructure what the agents have produced. The system is designed so that **human expertise and agent automation reinforce each other**, not compete.

### About the studio

A dedicated web UI where users browse the knowledge graph, review agent suggestions, manage PRs, and edit content. The underlying storage is abstracted -- users interact through the Studio, not with raw files.

- **Purpose-built review UX**: diffs, impact scores, bulk approve/reject for agent suggestions
- **Rich context for every proposal**: "why did the Maintenance Agent propose this?", linked traces, conflict visualizations
- **Accessible to non-technical domain owners**: no CLI or git knowledge required
- **Optimized for the review/edit loop**: full control over the experience, designed specifically for knowledge graph curation
- **Full version history**: every change is tracked and reversible

### 4. Retrieval: getting context to agents

Each Project's knowledge graph is available through three channels, each with increasing capability:

- **A git repository** -- clone the knowledge graph as a set of .md files. Developers can grep, search, and integrate context into existing workflows with zero new tooling. Ideal for adoption: works with any editor, any CI pipeline, any agent that can read files.
- **A synchronized folder** -- a local folder that stays in sync with the knowledge graph. Similar to git but even simpler: drop it into an agent's working directory and it has context. No git knowledge required.
- **An API and MCP server** -- the most powerful channel. Unlike the file-based options above, the API and MCP server leverage the underlying graph directly. They enable **graph traversal**: instead of flat file search, agents can follow relationships between entities, and the server actively suggests next actions ("you asked about churn -- here are the related segments, drivers, and operational metrics you likely need next").

This innovative **progressive disclosure** is the key of the retrieval mechanism. Instead of dumping the entire knowledge graph into an agent's context window, retrieval starts narrow and expands on demand:

1. First, return the most relevant facts for the query (lightweight, token-efficient) alongside weights of "probable next interesting facts"
2. If the agent needs more, it can request related entities, or facts

```
         Progressive Disclosure: Entity → Facts → Directions

   ┌─────────────┐        ┌─────────────┐        ┌─────────────┐
   │     E1      │───────▶│     E2      │───────▶│     E3      │
   │ Churn Rate  │        │  Customer   │        │  Contract   │
   └──────┬──────┘        └──────┬──────┘        └──────┬──────┘
          │                      │                      │
     ┌────┴────┐            ┌────┴────┐            ┌────┴────┐
     │ F1: def │            │ F3: key │            │ F5: renewal│
     │ F2: excl│            │ F4: seg │            │ F6: terms  │
     └─────────┘            └─────────┘            └─────────┘

   Step 1: Agent asks "churn" → gets E1 + F1, F2 (lightweight)
   Step 2: Agent needs more  → follows edge to E2 + F3, F4
   Step 3: Agent goes deeper → traverses to E3 + F5, F6
```

**Example API response** -- the hypermedia-inspired design means every response gives an agent three things:

1. **Properties** -- data about where you **are**: the concept's definition, domain, owner, status, freshness
2. **Directions** -- links to where you can **go** next: faceted views discovered from the graph's edges
3. **Actions** -- what you can **do** here: submit a correction, request a deeper explanation, flag a contradiction

This triumvirate -- data, links, actions -- is what makes the API self-navigating. An agent doesn't need a schema or a manual; it follows the response itself to decide its next move.

The example below is serialized as JSON, but the format is just one representation. The same response can be rendered as Markdown, YAML, or any structured format an agent prefers -- the hypermedia contract stays the same.

```json
{
  "@context": "https://collibra.com/ontology/context-engine/v1",
  "@type": "SearchResults",
  "query": "churn",
  "results": [
    {
      "slug": "net-revenue-retention",
      "name": "Net Revenue Retention",
      "type": "Concept",
      "score": 0.9,
      "properties": {
        "definition": "The percentage of recurring revenue retained from existing customers including expansions, contractions, and churn.",
        "domain": "Revenue Operations",
        "freshness": "2026-03-30T08:00:00Z",
        "owner": "Marcus Webb",
        "qualifiedName": "Revenue Operations > Net Revenue Retention",
        "status": "Certified"
      },
      "directions": [
        {
          "slug": "segments",
          "href": "/api/v1/concepts/net-revenue-retention/segments",
          "edgeTypes": ["has_segment_dimension"]
        },
        {
          "slug": "trend",
          "href": "/api/v1/concepts/net-revenue-retention/trend",
          "edgeTypes": ["has_time_series"]
        },
        {
          "slug": "drivers",
          "href": "/api/v1/concepts/net-revenue-retention/drivers",
          "edgeTypes": ["has_correlation"]
        },
        {
          "slug": "operational",
          "href": "/api/v1/concepts/net-revenue-retention/operational",
          "edgeTypes": ["has_pipeline", "has_schema"]
        },
        {
          "slug": "governance",
          "href": "/api/v1/concepts/net-revenue-retention/governance",
          "edgeTypes": ["has_policy", "has_certification"]
        }
      ],
      "actions": [
        {
          "name": "add_fact",
          "method": "POST",
          "href": "/api/v1/concepts/net-revenue-retention/facts",
          "description": "Submit a new fact about this concept"
        },
        {
          "name": "flag_issue",
          "method": "POST",
          "href": "/api/v1/concepts/net-revenue-retention/issues",
          "description": "Flag a contradiction or inaccuracy"
        },
        {
          "name": "request_detail",
          "method": "GET",
          "href": "/api/v1/concepts/net-revenue-retention?depth=full",
          "description": "Load full context including all related facts"
        }
      ],
      "href": "/api/v1/concepts/net-revenue-retention"
    },
    {
      "slug": "revenue-churn-rate",
      "name": "Revenue Churn Rate",
      "type": "Concept",
      "score": 0.88,
      "properties": {
        "definition": "The percentage of recurring revenue lost from existing customers during a given time period.",
        "domain": "Revenue Operations",
        "freshness": "2026-04-01T08:00:00Z",
        "owner": "Marcus Webb",
        "qualifiedName": "Revenue Operations > Revenue Churn Rate",
        "status": "Certified"
      },
      "directions": [
        {
          "slug": "segments",
          "href": "/api/v1/concepts/revenue-churn-rate/segments",
          "edgeTypes": ["has_segment_dimension"]
        },
        {
          "slug": "trend",
          "href": "/api/v1/concepts/revenue-churn-rate/trend",
          "edgeTypes": ["has_time_series"]
        },
        {
          "slug": "drivers",
          "href": "/api/v1/concepts/revenue-churn-rate/drivers",
          "edgeTypes": ["has_correlation"]
        },
        {
          "slug": "operational",
          "href": "/api/v1/concepts/revenue-churn-rate/operational",
          "edgeTypes": ["has_pipeline", "has_quality_rule"]
        }
      ],
      "actions": [
        {
          "name": "add_fact",
          "method": "POST",
          "href": "/api/v1/concepts/revenue-churn-rate/facts",
          "description": "Submit a new fact about this concept"
        },
        {
          "name": "flag_issue",
          "method": "POST",
          "href": "/api/v1/concepts/revenue-churn-rate/issues",
          "description": "Flag a contradiction or inaccuracy"
        }
      ],
      "href": "/api/v1/concepts/revenue-churn-rate"
    },
    {
      "slug": "logo-churn-rate",
      "name": "Logo Churn Rate",
      "type": "Concept",
      "score": 0.85,
      "properties": {
        "definition": "The percentage of customer accounts (logos) lost during a given time period, regardless of revenue impact.",
        "domain": "Revenue Operations",
        "freshness": "2026-04-01T08:00:00Z",
        "owner": "Jane Torres",
        "qualifiedName": "Revenue Operations > Logo Churn Rate",
        "status": "Certified"
      },
      "directions": [
        {
          "slug": "segments",
          "href": "/api/v1/concepts/logo-churn-rate/segments",
          "edgeTypes": ["has_segment_dimension"]
        },
        {
          "slug": "governance",
          "href": "/api/v1/concepts/logo-churn-rate/governance",
          "edgeTypes": ["has_policy", "has_classification"]
        }
      ],
      "actions": [
        {
          "name": "add_fact",
          "method": "POST",
          "href": "/api/v1/concepts/logo-churn-rate/facts",
          "description": "Submit a new fact about this concept"
        }
      ],
      "href": "/api/v1/concepts/logo-churn-rate"
    }
  ],
  "total": 3
}
```

**Directions** are faceted views of a concept, discovered from the graph's edges -- not configured manually. Each direction (`/segments`, `/trend`, `/drivers`, `/operational`, `/governance`) projects a subset of the concept's relationships and provides direction-specific context and actions scoped to that facet. When an edge is added (e.g., someone connects engagement data), a new direction appears automatically; when an edge is removed, the direction disappears. **Actions** are similarly contextual: the available operations depend on the concept's state, the user's permissions, and the current direction. Agents follow directions and invoke actions to progressively deepen their understanding and contribute back to the graph -- without loading irrelevant context.

This keeps token consumption low for simple tasks while still supporting complex reasoning when needed.

### 5. Provenance: full change history

Every change to the knowledge graph (and the exposed . md file) -- whether made by the an agent or a human editor -- is recorded with full provenance:

- **What** changed (the diff)
- **Why** it changed (source: which document, API call, trace, or human edit triggered it)
- **When** it changed (timestamp, version)
- **Who** made or approved the change

This makes the knowledge graph fully auditable. Users and governance teams can ask questions like:

- "Where did this fact come from?"
- "Why was this metric definition changed last week?"
- "Which agent traces led to this correction?"
- "Show me every change to the Revenue definition over time"

Provenance is not a separate system -- it's baked into the versioning layer. Every version of the knowledge graph carries its full history.

### From projects to agents

**Agents** are the actual consumers of project context. Today, Projects and agents are loosely coupled -- an agent queries a Project's context but is defined elsewhere. The natural evolution is for Projects to become full agent definitions: a Project already bundles context, tools, instructions, and evals -- the exact ingredients an agent needs to operate. Once this mapping is formalized, Collibra becomes an **A2A / ACP-compatible agent catalog** where each Project is a deployable, governed agent.

# Go to market

^a5601a

Everything starts from a **Project**. Whether a single analyst creating a personal knowledge base or an enterprise team governing an entire domain, the entry point is always the same: create a Project, add context, and connect it to your agents.

**Bottom-up: Prosumer adoption.** A single analyst or data engineer starts by creating a Personal knowledge graph -- adding facts, corrections, and context from their daily work. No org-wide buy-in needed. The value is immediate: their agents get smarter, their queries get better. As more individuals in a team adopt, their Personal graphs start overlapping. Ideally, everything can be run locally. At that point, the natural next step is to **connect graphs together** -- merging shared facts into a Project, promoting common rules upward. Growth happens organically: individual → team → cross-team, each step adding more value and making the next step obvious.

**Open question**: Is open source mandatory for prosumer adoption? An open-source core could accelerate grassroots adoption and build trust (users can inspect how context is stored and retrieved), but it also introduces competitive risk. A freemium model with a generous free tier may achieve similar adoption without exposing the full engine. This decision shapes the entire GTM motion and should be resolved before launch.

**Top-down: Enterprise sales.** In parallel, we sell the full Domain-level story to data leaders and governance teams: ingest an entire business domain, build a shared ontology, govern it centrally, expose it to all agents company-wide. This is the traditional enterprise motion -- shared context, access control, versioning, compliance.

```
Bottom-up (Prosumer)              Top-down (Enterprise)

Individual user                   Domain owner
  → Personal graph                  → Full domain ingestion
  → Team discovers overlap          → Shared ontology + rules
  → Graphs connect into Project     → Projects scoped for teams
  → Project grows into Domain       → Governed, company-wide

        ╲                        ╱
         ╲                      ╱
          ▼                    ▼
      Same platform, same hierarchy
      Prosumer graphs merge into enterprise domains
```

Both motions converge on the same platform. A prosumer who started alone ends up inside a governed Domain. An enterprise deployment gets richer because individual users keep feeding facts from the ground. The hierarchy (Domain → Project → Personal) is what makes this possible -- it's not just an information architecture, it's an adoption architecture.

Over time, a Project evolves from a passive context container into a full agent deployment unit -- bundling context, tools, and instructions into something that can act autonomously. More on this below.

## Integrations

- **API** -- RESTful API for programmatic access. Any agent or application can query the knowledge graph, submit facts, and traverse entity relationships. The primary integration path for custom-built agents.
- **MCP Server** -- Model Context Protocol server that exposes the knowledge graph as tools any MCP-compatible agent can call (`search`, `get_concept`, `follow_direction`, `add_fact`). Drop-in integration for Claude, Cursor, Windsurf, and any MCP client.
- **Claude Marketplace** -- Publish Projects as installable context packages in Anthropic's marketplace. Users can add domain-specific context to Claude with one click.
- **Copilot Marketplace** -- Same distribution model for GitHub Copilot extensions. Developers get context-aware code assistance scoped to their domain.
- **OpenAI (GPTs / Assistants)** -- Integration via the API layer, enabling OpenAI-powered agents to consume the same governed context as Claude-based ones. Platform-agnostic context delivery.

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

## Competitive Landscape

### Direct Competitors

| Company        | Threat Level           | What They Do                                                                                                                                           | Why It Matters                                                                                                                                                                                                                                                                             |
| -------------- | ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Atlan**      | High                   | "The context layer for the AI-native enterprise." 80+ connectors, MCP server, AI Governance Studio, OSI founding member                                | Owns the category narrative. Broadest connector ecosystem. Pivoted their entire marketing strategy around Context. "Context Studio" ships with evals and traces from day one. Their data-product-centric approach may limit flexibility, but they are first to market with the right story |
| **Alation**    | Medium                 | "Knowledge semantic layer." Document Hubs for glossaries and metrics. Acquired Numbers Station AI (May 2025) for agentic capabilities                  | Deep enterprise adoption (Cisco, Nasdaq, Pfizer). Numbers Station acquisition adds agentic AI capability. Added "talk with your data" features inside the platform. No clear signal yet that Collibra customers are asking for this -- but the capability gap is real                      |
| **Snowflake**  | Medium (platform risk) | Semantic Views + Cortex Analyst. OSI co-lead. Gravitational center for the ecosystem (Honeydew, RelationalAI, AtScale all build on Snowflake directly) | Platform owns the data. Native execution = zero data movement = massive distribution advantage. Can bundle context capabilities "for free." Weaker on unstructured data. New CEO is AI-focused with a search-engine background -- expect aggressive moves                                  |
| **Databricks** | High                   | Unity Catalog + Metric Views (GA mid-2026) + AI/BI Genie. Metrics as first-class assets in Unity Catalog                                               | Same platform advantage as Snowflake. Unity Catalog is strong for lineage and discovery. Genie signals an ambition to become the AI-native BI layer. Combined with their ML/AI ecosystem, they can offer end-to-end context-to-agent without leaving the platform                          |

| **Glean** | High | Enterprise Work AI platform with a comprehensive knowledge graph ("Enterprise Graph") indexing 100+ apps. Powers AI assistants and autonomous agents (Glean Agents) with hybrid semantic + lexical search. $200M ARR, $7.2B valuation | Explicitly markets a "System of Context" for enterprise AI -- the exact positioning we're targeting. Massive distribution advantage through existing enterprise search deployments. Their Personal Graph layer captures individual work context, similar to our prosumer motion. Well-funded and aggressive on agent capabilities (Agentic Engine 2, MCP/SDK access). Primary threat: they could bundle context-for-agents "for free" on top of their search install base |

### Interesting Projects (watch, learn from, potentially partner)

| Company                   | What They Do                                                                                                                                                                                                                 | Why They're Interesting                                                                                                                                                                                                                                        |
| ------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Credible**              | "Context engine for the AI era." Built on Malloy (open-source, from ex-Looker team). Git-based version control for semantic models. Early access only                                                                        | Closest to our vision architecturally. Malloy is a credible open standard. Code-first governance approach. Watch for product evolution                                                                                                                         |
| **Jedify**                | "Semantic Fusion" -- auto-generates adaptive context from structured + unstructured data. Deep research agent. Live enterprise customers in gaming and e-commerce                                                            | Unique fusion of unstructured business context with structured data. Research agent is rare. Their approach to auto-generation informs our ontology builder                                                                                                    |
| **Collate/OpenMetadata**  | RDF-based Semantic Intelligence Graph + AI Studio + AI SDK + MCP server. 3000+ deployments, open-source foundation. OSI member (Feb 2026)                                                                                    | Open-source moat. RDF-based graph is formally rigorous. AI Studio no-code agent builder is a compelling pattern. Watch their open-source-to-commercial conversion                                                                                              |
| **Zaimler**               | "Context infrastructure for the agentic era." Founded by ex-LinkedIn KG architect + ex-Visa VP Eng. Knowledge-distilled models, ontology automation. Stealth/seed stage                                                      | Exceptional founding team pedigree for this exact problem. Their knowledge graph approach could leapfrog catalog-based competitors. Very early but could become a threat                                                                                       |
| **Rippletide**            | Decision Context Graph -- typed hypergraph for facts, provenance, policies, intent, and causal traces. Runtime governance with policy-as-code. MCP-based context graph for agent memory                                      | Closest to the "decision traces" concept from Foundation Capital. Their temporal validity model is strong. Their context graph MCP tools (remember, recall, relate, invalidate) are a reference for our API design                                             |
| **RelationalAI**          | Knowledge graph system with formal ontologies running natively in Snowflake. Declarative reasoning language (Rel). Graph neural networks for predictive analytics                                                            | Most formally rigorous approach. Ontological reasoning + constraint enforcement goes beyond semantic layers. High barrier to entry but deep-tech differentiation for complex domains                                                                           |
| **TrustGraph**            | "Context Cores" -- portable, versioned bundles of processed context. Treats context like code (build, test, version, promote, rollback)                                                                                      | Their versioning model aligns with our git-clonable approach. Context Cores concept directly maps to our Domain + Project model                                                                                                                                |
| **Schemantic**            | Schema-driven context for LLMs. Translates database schemas into LLM-friendly representations with business context layered on top                                                                                           | Lightweight, schema-first approach validates that structure matters more than embeddings. Interesting reference for our ontology-from-schema pipeline                                                                                                          |
| **Neo4j (Context Graph)** | Open-source `create-context-graph` toolkit. Builds knowledge graphs from documents and exposes them as LLM context via graph traversal                                                                                       | Graph-native retrieval is directly relevant to our architecture. Neo4j's brand gives the "graph for context" pattern legitimacy. Watch for adoption signals                                                                                                    |
| **Zep**                   | Long-term memory and context engine for AI assistants. Extracts facts from conversations, builds knowledge graphs, provides temporal context retrieval                                                                       | Their fact extraction from conversations maps to our traces-to-facts pipeline. Temporal validity model is mature. Strong open-source community                                                                                                                 |
| **Nia** (Nozomio Labs)    | Context-augmentation layer for AI coding agents (YC S25). Indexes GitHub repos, documentation, and packages, then serves grounded context to agents via MCP. Claims 43% hallucination reduction and 27% accuracy improvement | Validates the "context over intelligence" thesis with measurable benchmarks. Strong backing ($6.2M seed from CRV, angels include Paul Graham). Currently focused on developer/coding context -- adjacent to our broader business context play but could expand |

-

[^1]: Snowflake, "Cortex Analyst: Evaluating Text-to-SQL Accuracy for Real-World BI" — https://www.snowflake.com/en/engineering-blog/cortex-analyst-text-to-sql-accuracy-bi/

[^2]: OpenAI, "Inside Our In-House Data Agent" — https://openai.com/index/inside-our-in-house-data-agent/

[^3]: https://arxiv.org/abs/2411.06037

[^4]:

[^5]: https://www.anthropic.com/news/context-management

[^6]: Andrej Karpathy, "LLM Knowledge Bases" — [original tweet](https://x.com/karpathy/status/2039805659525644595), [full spec](https://karpathy.ai/llm-wiki.html)
