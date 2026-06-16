## what it is

A graph-powered infrastructure layer that delivers governed business context to AI agents. It is **not** an agent, assistant, or end-user UI — it's the context backbone that makes other people's agents smarter.

## core pipeline

```
Ingestion → Graph Creation → Context Retrieval
```

An admin **Studio** (CLI + UI) configures the system. Context is delivered via **MCP servers**, **Skills**, **SDKs**, and **REST APIs**.

## key concepts

- **Domain** — top-level org unit (maps to a business division or use case). Each gets its own context graph and MCP server.
- **Connector** — ingestion integration pulling content from an external source into a domain.
- **Context graph** — ontology-based knowledge graph + vector embeddings, built per domain from ingested content.
- **MCP server** — per-domain server (or agent) exposing context retrieval as tools via the Model Context Protocol.
- **Skill** — packaged integration delivering context tools into a specific AI platform (Claude, OpenAI, Microsoft Foundry).

## pipeline breakdown

### 1. ingestion

Connectors pull data from external sources. V1 connectors: Collibra Business Glossary, Collibra Data Product, Deasy Knowledge Product, GitHub, Confluence, S3 (supporting .txt, .pdf, .xlsx, .docx, .pptx, .md, .yaml, .sql, .py, .json).

### 2. graph creation

Transforms ingested content into a queryable context graph:

- Auto-generated skeletal ontology per domain (seeded from connector structures, e.g. glossary → Term, Definition, Synonym entities)
- LLM-based entity/relationship extraction constrained by the ontology
- Vector embeddings for semantic search
- Graph versioning (snapshots, rollback, compare)

Research tracks (not in V1): GraphRAG, entity resolution, agentic search, community detection.

### 3. context retrieval

How agents query the graph. V1 ships hybrid search (semantic + keyword) with relevance scoring. Key capabilities:

- Semantic search (vector similarity)
- Keyword search (BM25)
- Relevance scoring + ranking
- Context window management (configurable token budgets)
- Subgraph extraction (return relevant graph neighborhoods, not just chunks)

Research tracks: GraphRAG retrieval, graph-structural matching, agentic retrieval.

## delivery & integration

- **MCP servers** — one per domain, tools: `search_context`, `get_entity_details`, authenticated per-server
- **Skills** — push to Claude (Anthropic API), OpenAI (function calling), Microsoft Foundry
- **SDKs** — Python, TypeScript
- **REST API** — core retrieval + admin endpoints

## studio (admin UI)

Domain management, connector configuration, graph version management, MCP server management, skill management, graph explorer, settings (LLM providers, API keys), user management.

---

## user flow

```
1. Admin creates a Domain in Studio (e.g. "Finance Data")
2. Admin configures Connectors for that domain
   → e.g. Collibra Business Glossary + Confluence pages + S3 bucket
3. Ingestion runs — content is pulled from sources
4. Admin triggers Graph Creation
   → Ontology is auto-generated, entities/relationships extracted, embeddings created
   → Graph stored in Neo4J + Qdrant
5. MCP Server is auto-provisioned for the domain
   → Available at: http://$BACKEND_URL/mcp?domain=$domainSlug
6. Admin can optionally publish as a Skill to Claude/OpenAI
7. External AI agents connect to the MCP server (or SDK/API)
   → Call `search_context` with a query → get relevant context back
   → Call `get_entity_details` for specific entities
```

---

## how context retrieval works for specific agent types

### data engineering agent

**Likely domains:** a domain populated from Collibra Data Products, GitHub repos (pipeline code), and the Business Glossary.

**Retrieval pattern:**

- `search_context("what tables feed the monthly revenue report")` → returns data lineage subgraph: source tables, transformations, dependencies
- `get_entity_details("customer_transactions")` → returns the governed definition, schema, owner, upstream/downstream links
- `search_context("PII columns in the warehouse")` → returns tagged entities with classification metadata

**What the agent gets:** governed metadata (table definitions, column descriptions, data classifications), lineage and dependency graphs, business glossary terms mapped to physical assets. This lets the agent write pipelines that respect naming conventions, understand upstream dependencies before making changes, and flag governance issues.

### data analytics agent

**Likely domains:** a domain populated from the Business Glossary, Confluence (documentation, metric definitions), and Collibra Data Products.

**Retrieval pattern:**

- `search_context("how is churn rate calculated")` → returns the governed metric definition, the formula, which tables it uses, and any caveats documented in Confluence
- `search_context("quarterly revenue dimensions")` → returns relevant business terms, their relationships, and the data products that expose them
- `get_entity_details("ARR")` → returns the full definition, synonyms, related KPIs, and which dashboards reference it

**What the agent gets:** business context to write correct SQL (using the right tables, the right filters, the right metric definitions), disambiguated business terms (e.g. "revenue" → which revenue?), and documentation context that prevents the agent from making incorrect assumptions.

### CEO agent

**Likely domains:** a domain populated from Confluence (strategy docs, board decks, OKRs), the Business Glossary (KPI definitions), and potentially S3 (reports, PDFs).

**Retrieval pattern:**

- `search_context("Q3 strategic priorities")` → returns relevant content from strategy documents and OKR pages
- `search_context("what does net revenue retention mean for us")` → returns the company-specific governed definition (not a generic one), tied to how the metric is actually calculated internally
- `get_entity_details("Series C milestones")` → returns the entity with related goals, status, and linked documents

**What the agent gets:** company-specific strategic context (not generic knowledge), governed definitions of business metrics as the company defines them, and cross-referenced relationships between strategy, KPIs, and operational data. This prevents the CEO agent from hallucinating metrics or using public definitions that don't match internal methodology.

---

## non-goals (V1)

No end-user assistant UI, no agent orchestration, no evaluation framework, no real-time streaming ingestion, no cross-domain query routing, no decision trace capture, no agent memory layer.