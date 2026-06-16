# Context Engine — Use Cases

> How the Enterprise Context Engine delivers value across different agent types and evaluation strategies.

---

## 1. Analytics Agent (Interactive)

**Persona:** Data analyst or business user asking natural-language questions over enterprise data.

**Problem:** Organizations have hundreds of tables with thousands of columns. Without business context, an LLM picks wrong columns, misinterprets metric definitions, and produces confidently incorrect answers — often trying multiple approaches before giving up or hallucinating.

**Solution:**

- **Definition ingestion** — Definitions are sourced from an existing catalog (e.g., Collibra, Unity Catalog) and/or harvested from unstructured data (code, documentation) -> could be called Tribal Harvest. The engine can automatically create, edit, and delete definitions as source material changes.
- **Column disambiguation** — The agent uses Context Engine definitions to select the correct columns for a given question, and re-parses task details according to governed definitions.
- **Data source connectivity** — The agent needs connectors to underlying tables (mostly structured) to execute the final query.
- **Output coordinates** — The agent needs to know where and how to deliver results (dashboard, report, Slack, etc.).

**Open design question:** Does the agent search for the right column by browsing definitions itself, or does the Context Engine serve the most appropriate column directly?

### Evaluation Strategy


| Approach                  | Description                                                                                                                                  |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| **Column selection A/B**  | For a given task, present the agent with *x* candidate columns. Measure whether context-grounded selection outperforms ungrounded selection. |
| **Task-based evaluation** | Write example questions/tasks (owner: @thibaut) and measure answer correctness with and without Context Engine definitions.                  |


---

## 2. PM Agent (Interactive)

**Persona:** Product manager, engineering lead, or other cross-functional role in a tech company who needs to plan, organize, and execute work across teams.

**Problem:** A PM touches many systems with different semantics — Jira tickets use one vocabulary, Confluence docs use another, Slack threads add informal context, and GitHub PRs speak in code. Without a unified context layer, an AI assistant either misses relevant information or conflates terms across domains.

**Solution:**

- **Multi-source knowledge fusion** — Ingests and reconciles knowledge from Jira, Linear, Confluence, GitHub, Gmail, Slack, Google Drive, OneDrive, SharePoint — or use the local agent's own memory file as a starting point.
- **Semantic diversity** — Handles different groups/clusters of knowledge with varying semantics and definitions internally, so that "sprint" in engineering and "sprint" in marketing are correctly disambiguated.
- **Output-aware context** — Context shapes not just the input to the LLM but also the output format: the marketing team needs a different deliverable format than the engineering team.
- **Context freshness** — Definitions and knowledge must be refreshed continuously to maintain task-completion quality.
- **Permission-aware retrieval** — Context retrieval must respect changing access permissions on the underlying data sources.

---

## 3. Demo Scenario: Analytics Agent with Collibra

A concrete demonstration showing the before/after impact of the Context Engine on a data analytics workflow.

### Setup

1. Showcase ability to publish/alert potential changes on the existing concepts/facts
2. Showcase decreased token consumption and increased task completion (across 1-3 tasks)
3. We should prepare x tables across y domains with z number of definitions mapping to the technical columns

Artifacts we need
a) Database with domains pointing to definitions
b) Database needs to be editable by a human and agent (agent is a recommender, human is the approver)
c) Tables to run the tasks on
d) Definitions of the individual tasks we wanna test and expected outputs
e) Active Persistence Layer for Context Engine (PostGres)

Possible Flow
1. We have no setup, 100 tables with about 50 columns each (˜500 definitions stored in a postgres schema). Then we would need to pull definitions from schema, inject them into our graph structure. Do we automatically create relations within/across a domain? Do we want to harvest definitions from unstructured data which we resolve in the existing graph containing the postgres schema? Run a set of tasks against the existing tables with the source of truth context engine and evaluate i) how many times has the agent actually asked the context engine to supply more information ii) diff task completion iii) diff token consumption 

2. We have 100 tables with about 50 columns each (˜500 definitions stored in a Collibra Glossary). Then we would need to pull definitions from Collibra, inject them into our graph structure. Do we automatically create relations within/across a domain? Do we want to harvest definitions from unstructured data which we resolve in the existing graph containing the postgres schema? Run a set of tasks against the existing tables with the source of truth context engine and evaluate i) how many times has the agent actually asked the context engine to supply more information ii) diff task completion iii) diff token consumption 

Comparisons:

ctx vs blank vs Collibra MCP

### What the demo proves

1. **Accuracy** improves dramatically when the agent has governed definitions rather than raw schema names.
2. **Token efficiency** improves because the agent doesn't waste cycles on trial-and-error exploration.
3. **The Context Engine is not the agent** — it's the infrastructure that makes any agent smarter. The same Claude Code agent performs at three different quality levels depending on the context it receives.
4. **Generalized Applicability of context engine** - same flow/same curation/similar improvements across differrent use cases 

---

## Other Use Cases

---

## 1. Data Engineering Agent

**Persona:** Data engineer building, modifying, or debugging data pipelines.

**Problem:** Modifying a pipeline requires understanding upstream dependencies, downstream consumers, naming conventions, data quality caveats, and transformation logic scattered across catalogs, wikis, and tribal knowledge. Without this context, an AI agent writes syntactically correct but semantically wrong transformations — or makes changes that silently break downstream reports.

**Solution:**

- **Lineage and dependency graphs** — The Context Engine serves the full upstream/downstream subgraph so the agent understands blast radius before making changes.
- **Governed table/column definitions** — Canonical definitions, schema, ownership, and relationships — not just the raw DDL.
- **Data quality caveats** — Facts like "Table `usage_daily` updates at 3am UTC" or "values before 2023 use ISO-2 country codes" prevent the agent from writing transformations that silently produce wrong results.
- **PII and classification metadata** — The agent can flag governance issues in pipeline code by querying data classification tags.

---

## 2. Self-Serve BI / Executive Agent

**Persona:** C-suite executive, VP, or business leader asking strategic questions in natural language.

**Problem:** When the CFO asks "what's our net revenue retention?" the answer must match the board-approved definition — not a generic textbook formula. Different agents, tools, or analysts giving different numbers for the same metric destroys executive trust in AI.

**Solution:**

- **Governed metric definitions** — The Context Engine ensures any agent (Claude, ChatGPT, Copilot) uses the same canonical definitions, so the CFO gets the same number regardless of which tool answers.
- **Strategic context** — Company-specific KPI definitions, OKR relationships, and planning context from board decks and strategy docs.
- **Organizational mapping** — Who owns what metric, what team uses which methodology.

---

## 3. Compliance / Audit Agent

**Persona:** Data Protection Officer, CISO, or compliance analyst assessing data governance posture.

**Problem:** Compliance teams need to know which columns contain PII, what retention policies apply, what classification rules are in effect, and whether current pipelines respect them. This information is spread across catalogs, policy docs, and tribal knowledge. An ungrounded agent either misses violations or generates false positives.

**Solution:**

- **Classification and policy context** — Data classification tags, retention policies, and regulatory requirements mapped to specific data assets.
- **Audit trail** — Versioned context changes (who approved what definition, when) feed directly into compliance reporting.
- **AI Gov convergence** — Traces from compliance agents feed back into the governance layer, connecting the Context Engine to the broader AI Governance story.

---

## 4. Onboarding Agent

**Persona:** New hire in any role trying to understand how the company works.

**Problem:** A new data analyst asks "how does our revenue model work?" and gets a hallucinated answer because the LLM has no access to internal definitions. The real answer is stitched across the glossary, three Confluence pages, a Slack thread from 2024, and an analyst's mental model.

**Solution:**

- **Cross-source knowledge retrieval** — The Context Engine stitches governed definitions from the glossary, documentation, and tribal knowledge (harvested as facts) into a coherent answer.
- **Disambiguation** — The new hire doesn't need to know that "revenue" means five different things in five different teams — the Context Engine resolves this based on the domain they're asking about.

