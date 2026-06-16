# Context Engine: Canonical Model + Serializations

## Architecture

```
                          ┌─────────────────────┐
                          │   Pointer Graph +    │
                          │   Policy Engine +    │
                          │   Edge Connectors    │
                          └─────────┬───────────┘
                                    │
                          ┌─────────▼───────────┐
                          │   Canonical SIREN-   │
                          │   inspired response  │
                          │   (information model)│
                          └─────────┬───────────┘
                                    │
                    ┌───────────────┼───────────────┐
                    │               │               │
          ┌─────────▼──┐   ┌───────▼────┐   ┌──────▼──────┐
          │  Markdown   │   │  MCP Tool  │   │  Canonical  │
          │  (LLM chat) │   │  Calls     │   │  JSON+LD    │
          └────────────┘   └────────────┘   └─────────────┘
```

The canonical model is the single source of truth. Serializers are
stateless transforms. Adding a new serialization format requires zero
changes to the graph, policy engine, or affordance logic.

---

## 1. Canonical Information Model (SIREN-inspired JSON+LD)

This is what the backing REST service returns. Proper URLs, proper
HTTP semantics, cacheable, bookmarkable. No LLM ever sees this
directly — it's the system of record, not the wire format.

```json
{
  "@context": "https://engine.collibra.com/vocab/v1",
  "@id": "/concepts/customer-churn-rate",
  "@type": "BusinessMetric",

  "properties": {
    "name": "Customer Churn Rate",
    "definition": "The percentage of customers who discontinue their subscription within a given period, calculated as (churned customers / total customers at period start) × 100. Excludes trial accounts and internal test tenants.",
    "qualifiedName": "Revenue > Retention > Customer Churn Rate",
    "domain": "Revenue Operations",
    "owner": "Jane Torres",
    "status": "Certified",
    "freshness": "2026-04-01T06:00:00Z",
    "score": 0.94
  },

  "links": [
    { "rel": "self", "href": "/concepts/customer-churn-rate" },
    { "rel": "domain", "href": "/domains/revenue-operations", "title": "Revenue Operations" },
    { "rel": "related", "href": "/concepts/net-revenue-retention", "title": "Net Revenue Retention" },
    { "rel": "related", "href": "/concepts/monthly-recurring-revenue", "title": "Monthly Recurring Revenue" },
    { "rel": "related", "href": "/concepts/customer-lifetime-value", "title": "Customer Lifetime Value" }
  ],

  "actions": [
    {
      "name": "search",
      "title": "Search for concepts",
      "kind": "query",
      "method": "POST",
      "href": "/search",
      "target": null,
      "fields": [
        { "name": "q", "type": "text" },
        { "name": "domain", "type": "text" },
        { "name": "type", "type": "enum", "options": ["BusinessMetric", "DataProduct", "DataSet", "Policy", "GlossaryTerm"] },
        { "name": "status", "type": "enum", "options": ["Certified", "Draft", "Deprecated"] },
        { "name": "limit", "type": "integer", "default": 5 }
      ]
    },
    {
      "name": "get-current-value",
      "title": "Get current churn rate",
      "kind": "query",
      "method": "POST",
      "href": "/execute/customer-churn-rate/current",
      "target": "currentValue",
      "fields": [
        { "name": "period", "type": "enum", "options": ["monthly", "quarterly", "annual"], "default": "monthly" },
        { "name": "asOf", "type": "date", "default": "2026-04-01" }
      ]
    },
    {
      "name": "get-trend",
      "title": "Get churn rate over time",
      "kind": "query",
      "method": "POST",
      "href": "/execute/customer-churn-rate/trend",
      "target": "historicalTrend",
      "fields": [
        { "name": "start", "type": "date" },
        { "name": "end", "type": "date" },
        { "name": "granularity", "type": "enum", "options": ["weekly", "monthly"], "default": "monthly" }
      ]
    },
    {
      "name": "explore-segments",
      "title": "Break down by customer segment",
      "kind": "navigate",
      "method": "GET",
      "href": "/concepts/customer-churn-rate/segments",
      "target": null,
      "fields": []
    },
    {
      "name": "explore-drivers",
      "title": "Explore engagement and behavioral drivers of churn",
      "kind": "navigate",
      "method": "GET",
      "href": "/concepts/customer-churn-rate/drivers",
      "target": null,
      "fields": []
    },
    {
      "name": "view-operational",
      "title": "View data pipeline, schema, quality rules, and lineage",
      "kind": "navigate",
      "method": "GET",
      "href": "/concepts/customer-churn-rate/operational",
      "target": null,
      "fields": []
    },
    {
      "name": "view-governance",
      "title": "View certification, policies, access log, retention controls",
      "kind": "navigate",
      "method": "GET",
      "href": "/concepts/customer-churn-rate/governance",
      "target": null,
      "fields": []
    }
  ]
}
```

---

## 2. Markdown Serialization (for LLM chat / context injection)

Same information, ~40% fewer tokens. No structural JSON overhead.
Descriptions are first-class text, not escaped strings. Tool
parameters are readable tables. The LLM parses this natively.

```markdown
# Customer Churn Rate
**Type:** BusinessMetric | **Status:** Certified | **Score:** 0.94
**Domain:** Revenue Operations | **Owner:** Jane Torres
**Freshness:** 2026-04-01T06:00:00Z

The percentage of customers who discontinue their subscription within
a given period, calculated as (churned customers / total customers at
period start) × 100. Excludes trial accounts and internal test tenants.

**Related concepts:** Net Revenue Retention · Monthly Recurring Revenue · Customer Lifetime Value

---

## Available tools

### search
Search for concepts in the knowledge graph.
| Parameter | Type | Options | Default |
|-----------|------|---------|---------|
| q | text | | |
| domain | text | | |
| type | enum | BusinessMetric, DataProduct, DataSet, Policy, GlossaryTerm | |
| status | enum | Certified, Draft, Deprecated | |
| limit | integer | | 5 |

### get_current_value
Get the current churn rate for a given period. → *currentValue*
| Parameter | Type | Options | Default |
|-----------|------|---------|---------|
| period | enum | monthly, quarterly, annual | monthly |
| asOf | date | | 2026-04-01 |

### get_trend
Get churn rate over time. → *historicalTrend*
| Parameter | Type | Options | Default |
|-----------|------|---------|---------|
| start | date | | *(required)* |
| end | date | | *(required)* |
| granularity | enum | weekly, monthly | monthly |

### explore_segments *(navigation)*
Break down by customer segment (plan tier, region, company size, industry).

### explore_drivers *(navigation)*
Explore engagement and behavioral drivers of churn.

### view_operational *(navigation)*
View data pipeline, schema, quality rules, and lineage.

### view_governance *(navigation)*
View certification, policies, access log, retention controls.
```

---

## 3. MCP Tool Call Serialization

Same information, rendered as MCP tool definitions. The concept's
properties are injected as a system context preamble. Tools are
standard MCP tool objects with JSON Schema parameters. The MCP
client's tool-calling machinery works unchanged.

```json
{
  "context": "You are working with the concept 'Customer Churn Rate' (BusinessMetric, Certified, score: 0.94) in the Revenue Operations domain, owned by Jane Torres. Definition: The percentage of customers who discontinue their subscription within a given period, calculated as (churned customers / total customers at period start) × 100. Excludes trial accounts and internal test tenants. Last refreshed 2026-04-01. Related concepts: Net Revenue Retention, Monthly Recurring Revenue, Customer Lifetime Value.",

  "tools": [
    {
      "name": "search",
      "description": "Search for concepts in the knowledge graph",
      "inputSchema": {
        "type": "object",
        "properties": {
          "q": { "type": "string", "description": "Search query" },
          "domain": { "type": "string", "description": "Filter by domain" },
          "type": { "type": "string", "enum": ["BusinessMetric", "DataProduct", "DataSet", "Policy", "GlossaryTerm"] },
          "status": { "type": "string", "enum": ["Certified", "Draft", "Deprecated"] },
          "limit": { "type": "integer", "default": 5 }
        }
      }
    },
    {
      "name": "get_current_value",
      "description": "Get the current churn rate for a given period (populates: currentValue)",
      "inputSchema": {
        "type": "object",
        "properties": {
          "period": { "type": "string", "enum": ["monthly", "quarterly", "annual"], "default": "monthly" },
          "asOf": { "type": "string", "format": "date", "default": "2026-04-01" }
        }
      }
    },
    {
      "name": "get_trend",
      "description": "Get churn rate over time (populates: historicalTrend)",
      "inputSchema": {
        "type": "object",
        "properties": {
          "start": { "type": "string", "format": "date" },
          "end": { "type": "string", "format": "date" },
          "granularity": { "type": "string", "enum": ["weekly", "monthly"], "default": "monthly" }
        },
        "required": ["start", "end"]
      }
    },
    {
      "name": "explore_segments",
      "description": "Break down churn by customer segment (plan tier, region, company size, industry). Returns a new concept view with segment-specific tools.",
      "inputSchema": { "type": "object", "properties": {} }
    },
    {
      "name": "explore_drivers",
      "description": "Explore engagement and behavioral drivers of churn. Returns a new concept view with correlation and signal analysis tools.",
      "inputSchema": { "type": "object", "properties": {} }
    },
    {
      "name": "view_operational",
      "description": "View data pipeline, schema, quality rules, and lineage for this metric.",
      "inputSchema": { "type": "object", "properties": {} }
    },
    {
      "name": "view_governance",
      "description": "View certification, policies, access log, and retention controls.",
      "inputSchema": { "type": "object", "properties": {} }
    }
  ]
}
```

---

## What the serialization layer does and doesn't do

### Does:
- Transform the canonical response structure into the target format
- Respect token budget constraints (Markdown is ~40% smaller than JSON)
- Adapt tool names to target conventions (hyphens → underscores for MCP)
- Flatten or omit structural metadata the consumer doesn't need
  (MCP tools don't need `kind` or `target` as separate fields —
  they're folded into the description string)

### Does not:
- Change which tools appear (that's the affordance logic, upstream)
- Change which properties appear (that's the policy engine, upstream)
- Change parameter schemas (1:1 mapping from canonical fields)
- Invent information not in the canonical response

### The serialization is a stateless projection. Given the same
### canonical response, the same serializer always produces the
### same output. This means:
- You can test the information model independently of serialization
- You can add a new serialization format without touching the graph
- You can A/B test serialization formats (Markdown vs JSON vs
  condensed Markdown) to measure agent task completion rates
- The canonical model is the contract; serializations are renderings

---

## Token comparison (approximate, for this example)

| Format | Tokens (est.) | Notes |
|--------|---------------|-------|
| Canonical JSON+LD | ~650 | Full structural overhead |
| Markdown | ~380 | 42% reduction, fully parseable by LLMs |
| MCP tool calls | ~520 | JSON Schema overhead, but standard format |
| Condensed Markdown | ~280 | Drop tables, inline params as lists |

The Markdown serialization is the most interesting for LLM-facing
delivery. It's cheaper, more natural for the LLM to reason about,
and the "navigation" tools read as natural language suggestions
rather than API calls — which is exactly how the LLM should
think about them.
