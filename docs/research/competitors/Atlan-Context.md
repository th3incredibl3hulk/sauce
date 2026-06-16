# Atlan Context Layer Demo Summary

## 1. Introduction (Minutes 0-8)

Atlan’s core thesis: AI models are getting exponentially smarter, but not exponentially more useful. While model intelligence has compounded roughly 1000x over the last decade, organizational context has barely moved. This context is locked in dashboards, Slack threads, documents, and employees’ heads.

They introduce the analogy of “Maya,” a new employee who takes three months of wikis, training, mistakes, and mentorship to become effective. AI agents face the same onboarding problem.

Effective agents need three things:

- Knowledge: what is true
- Skills: how to act
- Tools: where and how to take action

## 2. Context Layer Architecture (Minutes 8-10)

The architecture is presented as five layers:

- Data Layer: systems of record, analytics, engagement tools, and document stores
- Context Layer: enterprise memory and learning that observes, learns, and reflects
- Agent Layer: the agent runtime, including model, harness, and context window
- Protocol Layer: connectors such as MCP, SQL, APIs, filesystem, and agent-to-agent protocols
- Control Layer: identity, vault, sandbox, gateway, and observability

The Context Layer builds a data graph of organizations, concepts, and entities.

## 3. Bootstrapping Context: Connectors and Lineage (Minutes 10-13)

The demo shows Atlan connecting to Databricks through a connector.

They then demonstrate automated column-level lineage for a `subscription_health` table, showing upstream sources and downstream consumers.

## 4. Context Agents (Minutes 13-21)

This is the centerpiece of the demo.

They begin with a `subscription_health` table that has no metadata: no descriptions and no owners.

They then show a “Popular SQL Assets” dashboard identifying 100 high-activity tables with only 8% metadata coverage.

After running Context Agents, the same table has:

- Rich AI-generated column descriptions
- A comprehensive README
- Full documentation

They also show Knowledge Folders, where six SOP PDFs are ingested into the Context Layer, including refund policies, fraud prevention guidance, and escalation routing.

The demo then introduces a Business Glossary / Ontology: an auto-built semantic graph with entities such as Subscription, Invoice, and Payment Method; metrics such as MRR and Lifetime Charge Count; and relationships such as “is billed by” and “has property.”

An “AI Flywheel” slide shows how context quality compounds by combining:

- The Enterprise Data Graph: lineage, SQL, annotations
- The Enterprise Semantic Graph: BI logic and business systems

## 5. Building an Agent with Context (Minutes 21-24)

The demo shows a live sequence where Cursor is used to build a contact center agent with the prompt:

“Build me a contact centre agent using the context in Atlan.”

The agent automatically queries Atlan through MCP and discovers 426 relevant assets.

The finished agent is deployed in the Anthropic Claude Console as the “McContext Tier-1 Support Agent,” running Claude Sonnet 4.6.

They then show a side-by-side comparison of two agents handling the same customer crisis involving an allergen incident.

The raw-SQL agent gives a generic $50 refund.

The Atlan-enriched agent:

- References the child by name
- Issues a targeted $35 refund
- Redelivers an allergen-safe order
- Extends the subscription
- Schedules follow-up wellness checks

## 6. Context Engineering Studio (Minutes 25-28)

The Context Engineering Studio is presented as the operational hub for managing context.

It includes Context Repositories containing:

- Semantic models, represented as YAML files for customer, order, subscription, and related objects
- Skills, such as severity triage, customer reading, and remedy sizing

The demo shows simulation and evaluation against 15 business questions, with a 66.7% pass rate and visibility into which questions failed.

Observability includes traces for every agent run, including:

- Latency, with P95 at 123m
- Token usage, averaging 2.2K tokens
- Per-session details

The system also generates automated improvement suggestions from traces, such as:

- “Pin one canonical SQL pattern for double-charge detection” with 92% confidence, saving around 7m 28s
- “Refund authority tier thresholds drift between runs” with 89% confidence

## 7. Customer Spotlight: Elastic (Minutes 29-35)

The demo includes an interview with Jessie Buelteman from Elastic discussing Elastic’s experience with Atlan’s Context Layer.

## 8. Open Context Ecosystem (Minutes 36-42)

Atlan presents an openness strategy across three pillars:

- App Framework: prebuilt apps, developer tooling, UI extensions, and marketplace
- Context Lakehouse: Iceberg-native storage, bring-your-own-compute, and hybrid search
- Context Portability: SQL, API, SDK, and MCP

They also show integration demos with:

- Cyera: automated PII and data classification, including SSNs and emails
- Immuta: data access governance with request and approval workflows on Snowflake

## 9. AI Chat and Closing (Minutes 42-49)

The demo closes with Atlan’s built-in AI assistant, powered by Claude Sonnet 4.6, for natural language data discovery.

Example query:

“Do we have relevant data for customer orders?”

The session ends with closing remarks around the broader Context Layer vision.


## What's Genuinely Net-New vs. Repositioned

### Repositioned: Existing Catalog, New Framing

- Connectors to Databricks, Snowflake, etc.: they already had this. It is now called "bootstrapping context" instead of "metadata ingestion."
- Column-level lineage: they already had this. It is now framed as "context for agents" instead of "governance."
- Business glossary: they already had this. It is now called "ontology."
- Search and discovery: they already had this. It is now "AI-powered data discovery."
- Classification and tagging: they already had this.

The entire "Context Layer" brand is fundamentally their catalog repackaged for the AI agent buyer. The Bill Gates "Content is King" / "Context is King" framing is marketing. The underlying asset inventory, lineage engine, and glossary are the same product they have been building since 2020.

### Genuinely Net-New

- Context Agents that auto-enrich metadata: AI writes column descriptions from SQL patterns and generates READMEs. This is real new product: using LLMs to fill in the catalog automatically instead of relying on humans.
- MCP serving: exposing the catalog as an agent-consumable API through Model Context Protocol. This is a thin but important integration layer.
- Context Engineering Studio: the simulate, evaluate, and observe loop. It tests a context repository against business questions with pass/fail scores, traces agent runs, and generates improvement suggestions. This is the most genuinely new and differentiated piece.
- Knowledge Folders: ingesting unstructured PDFs. This was shallow in the demo, with six PDFs dropped in and no deep extraction shown.

My estimate: about 70% repositioned catalog and 30% net-new. The net-new 30% - agents, MCP, and studio - is real and well-executed, but the foundation is their existing catalog. They are betting that being first to frame the catalog as "agent infrastructure" wins the next budget cycle.

## Difference to Collibra

Collibra has the same core: catalog, glossary, lineage, quality, policy, and stewardship workflows. Its product surface area is actually broader, including data quality, privacy, reference data management, and a workflow engine.

So what is actually different?

### Where Atlan Is Ahead

- Developer and AI-native UX: Atlan feels like a product built for data engineers and now AI engineers. Collibra feels like a product built for governance officers and stewards. This is taste, not capability, but it drives adoption.
- MCP and agent integration: Atlan showed a working demo of Cursor building an agent that queries their catalog through MCP. Collibra has not shown an equivalent agent-serving story publicly at the same fidelity.
- Context Engineering Studio: the simulate, evaluate, and observe loop for agent context is genuinely novel. Collibra does not have an equivalent of "test your context repository against 15 business questions and get a pass/fail score."
- Speed of repositioning: Atlan moved fast to claim the "Context Layer for AI" position. Narrative matters for new budget.

### Where Collibra Is Ahead

- Enterprise depth: policy engine, stewardship workflows, reference data, and data quality rules. Collibra has years of enterprise governance functionality that Atlan's lighter-weight approach does not match.
- Installed base: Collibra is in the largest banks, pharma companies, and government agencies. Switching costs are massive.
- Data quality: Atlan mentioned it but barely showed it. Collibra has a full quality product.
- Regulatory and compliance credibility: when a CISO or Chief Data Officer needs to prove compliance, Collibra's governance workflows are battle-tested.

### Where They Are Equivalent

- Catalog, glossary, lineage, and connectors: rough feature parity.
- Both can serve as metadata stores.
- Both have API and SDK access.

## Strategic Takeaway

Atlan is betting that the buyer shifts from the CDO and governance office, Collibra's stronghold, to the AI and platform engineering team. If the next $1M+ data platform deals are driven by "we need context for our agents" rather than "we need governance for compliance," Atlan's positioning wins even if the underlying product is 70% the same catalog.

Collibra's risk is not that they lack the capabilities. They have more. The risk is that they are perceived as the governance tool while Atlan is perceived as the AI-native tool, and the budget is moving toward AI.