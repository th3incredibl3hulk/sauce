# Context Engine — Semantic Context Engine PoC

*2026-04-06T20:02:43Z by Showboat dev*
<!-- showboat-id: 5e7fbe19-69c4-4e20-a97e-0f4462bc9fe2 -->

The Context Engine is a proof-of-concept semantic context engine that serves enterprise knowledge to AI agents and humans. It maintains an in-memory knowledge graph of business concepts, their relationships, and executable affordances. The API returns SIREN-inspired hypermedia responses serializable as JSON+LD or Markdown.

## Project Structure

```bash
find . -type f -name '*.go' | sort | head -30
```

```output
./cli/client.go
./cli/config.go
./cli/output.go
./cli/root.go
./cmd/cli/main.go
./cmd/server/main.go
./internal/api/handlers.go
./internal/api/markdown.go
./internal/api/middleware.go
./internal/api/response.go
./internal/api/router.go
./internal/config/config.go
./internal/graph/execute.go
./internal/graph/filter.go
./internal/graph/graph.go
./internal/graph/seed.go
./internal/models/action.go
./internal/models/edge.go
./internal/models/models.go
./internal/models/node.go
./internal/models/response.go
./internal/version/version.go
```

## Build and Run

```bash
go build ./...
```

```output
```

Start the server in the background and exercise the three endpoints: resolve, execute, and publish.

## Resolve — Canonical JSON+LD

```bash
go run ./cmd/server &>/dev/null & sleep 1; curl -s http://localhost:8080/api/v1/concepts/customer-churn-rate | jq .; kill %1 2>/dev/null; wait 2>/dev/null
```

```output
{
  "@context": "https://collibra.com/ontology/context-engine/v1",
  "@id": "/api/v1/concepts/customer-churn-rate",
  "@type": "Concept",
  "direction": null,
  "properties": {
    "calculationSpec": "COUNT(churned_customers) / COUNT(total_customers) * 100",
    "definition": "The percentage of customers who stop using a product or service during a given time period.",
    "domain": "Revenue Operations",
    "freshness": "2026-04-01T08:00:00Z",
    "name": "Customer Churn Rate",
    "owner": "Jane Torres",
    "pipeline": "churn-etl-daily",
    "qualifiedName": "Revenue Operations > Customer Churn Rate",
    "score": 0.92,
    "sourceSystem": "analytics-warehouse",
    "status": "Certified"
  },
  "links": [
    {
      "rel": "self",
      "href": "/api/v1/concepts/customer-churn-rate"
    },
    {
      "rel": "domain",
      "href": "/api/v1/concepts/revenue-operations",
      "title": "Revenue Operations"
    },
    {
      "rel": "owner",
      "href": "/api/v1/concepts/jane-torres",
      "title": "Jane Torres"
    },
    {
      "rel": "related",
      "href": "/api/v1/concepts/logo-churn-rate",
      "title": "Logo Churn Rate"
    },
    {
      "rel": "related",
      "href": "/api/v1/concepts/revenue-churn-rate",
      "title": "Revenue Churn Rate"
    },
    {
      "rel": "related",
      "href": "/api/v1/concepts/net-revenue-retention",
      "title": "Net Revenue Retention"
    },
    {
      "rel": "related",
      "href": "/api/v1/concepts/revenue-operations",
      "title": "Revenue Operations"
    },
    {
      "rel": "related",
      "href": "/api/v1/concepts/jane-torres",
      "title": "Jane Torres"
    },
    {
      "rel": "direction",
      "href": "/api/v1/concepts/customer-churn-rate?direction=segments",
      "title": "segments"
    },
    {
      "rel": "direction",
      "href": "/api/v1/concepts/customer-churn-rate?direction=trends",
      "title": "trends"
    },
    {
      "rel": "direction",
      "href": "/api/v1/concepts/customer-churn-rate?direction=operational",
      "title": "operational"
    },
    {
      "rel": "direction",
      "href": "/api/v1/concepts/customer-churn-rate?direction=correlations",
      "title": "correlations"
    }
  ],
  "actions": [
    {
      "name": "get_current_value",
      "title": "Get current churn rate",
      "kind": "query",
      "fields": [
        {
          "name": "period",
          "type": "string",
          "options": [
            "monthly",
            "quarterly",
            "annual"
          ],
          "default": "monthly"
        }
      ]
    },
    {
      "name": "get_trend",
      "title": "Get churn rate trend over time",
      "kind": "query",
      "target": "trends",
      "fields": [
        {
          "name": "granularity",
          "type": "string",
          "options": [
            "daily",
            "weekly",
            "monthly"
          ],
          "default": "monthly"
        },
        {
          "name": "range",
          "type": "string",
          "options": [
            "3m",
            "6m",
            "12m"
          ],
          "default": "12m"
        }
      ]
    },
    {
      "name": "get_segment_breakdown",
      "title": "Get churn rate by segment",
      "kind": "query",
      "target": "segments",
      "fields": [
        {
          "name": "dimension",
          "type": "string",
          "options": [
            "plan_tier",
            "region",
            "cohort_month"
          ]
        },
        {
          "name": "period",
          "type": "string",
          "options": [
            "monthly",
            "quarterly"
          ],
          "default": "monthly"
        }
      ]
    },
    {
      "name": "view_schema",
      "title": "View underlying data schema",
      "kind": "query",
      "target": "operational"
    },
    {
      "name": "view_pipeline",
      "title": "View data pipeline details",
      "kind": "query",
      "target": "operational"
    },
    {
      "name": "get_raw_query",
      "title": "Get raw SQL query for this metric",
      "kind": "query"
    },
    {
      "name": "explore_segments",
      "title": "Explore segments",
      "kind": "navigate"
    },
    {
      "name": "explore_trends",
      "title": "Explore trends",
      "kind": "navigate"
    },
    {
      "name": "explore_operational",
      "title": "Explore operational",
      "kind": "navigate"
    },
    {
      "name": "explore_correlations",
      "title": "Explore correlations",
      "kind": "navigate"
    },
    {
      "name": "search",
      "title": "Search concepts",
      "kind": "navigate",
      "fields": [
        {
          "name": "q",
          "type": "string"
        },
        {
          "name": "domain",
          "type": "string"
        },
        {
          "name": "type",
          "type": "string"
        },
        {
          "name": "status",
          "type": "string",
          "options": [
            "Certified",
            "Draft",
            "Deprecated"
          ]
        },
        {
          "name": "limit",
          "type": "integer",
          "default": 10
        }
      ]
    }
  ]
}
```

The canonical resolve response includes 4 computed directions (segments, trends, operational, correlations), navigation actions for each, query actions with parameter schemas, and the universal search action. Properties include both business and technical detail since the default consumer role is engineer.

## Consumer Identity Filtering — Analyst View

Setting X-Consumer-Role: analyst filters out technical properties (calculationSpec, sourceSystem, pipeline) and operational actions (view_schema, view_pipeline, get_raw_query).

```bash
go run ./cmd/server &>/dev/null & sleep 1; curl -s -H 'X-Consumer-Role: analyst' http://localhost:8080/api/v1/concepts/customer-churn-rate | jq '{properties: .properties, actions: [.actions[].name]}'; kill %1 2>/dev/null; wait 2>/dev/null
```

```output
{
  "properties": {
    "definition": "The percentage of customers who stop using a product or service during a given time period.",
    "domain": "Revenue Operations",
    "freshness": "2026-04-01T08:00:00Z",
    "name": "Customer Churn Rate",
    "owner": "Jane Torres",
    "qualifiedName": "Revenue Operations > Customer Churn Rate",
    "score": 0.92,
    "status": "Certified"
  },
  "actions": [
    "get_current_value",
    "get_trend",
    "get_segment_breakdown",
    "explore_segments",
    "explore_trends",
    "explore_operational",
    "explore_correlations",
    "search"
  ]
}
```

## Direction Navigation

Following a direction narrows the response to that facet of the concept. The segments direction surfaces dimension metadata and segment-specific actions.

```bash
go run ./cmd/server &>/dev/null & sleep 1; curl -s 'http://localhost:8080/api/v1/concepts/customer-churn-rate?direction=segments' | jq '{direction, properties, actions: [.actions[].name]}'; kill %1 2>/dev/null; wait 2>/dev/null
```

```output
{
  "direction": "segments",
  "properties": {
    "calculationSpec": "COUNT(churned_customers) / COUNT(total_customers) * 100",
    "definition": "The percentage of customers who stop using a product or service during a given time period.",
    "domain": "Revenue Operations",
    "freshness": "2026-04-01T08:00:00Z",
    "items": [
      {
        "dimension": "plan_tier",
        "name": "Customer Churn Rate",
        "slug": "customer-churn-rate",
        "type": "segmentDimension",
        "values": [
          "Free",
          "Pro",
          "Enterprise"
        ]
      },
      {
        "dimension": "region",
        "name": "Customer Churn Rate",
        "slug": "customer-churn-rate",
        "type": "segmentDimension",
        "values": [
          "NA",
          "EMEA",
          "APAC"
        ]
      },
      {
        "dimension": "cohort_month",
        "name": "Customer Churn Rate",
        "slug": "customer-churn-rate",
        "type": "segmentDimension",
        "values": [
          "2026-01",
          "2026-02",
          "2026-03"
        ]
      }
    ],
    "name": "Customer Churn Rate",
    "owner": "Jane Torres",
    "pipeline": "churn-etl-daily",
    "qualifiedName": "Revenue Operations > Customer Churn Rate",
    "score": 0.92,
    "sourceSystem": "analytics-warehouse",
    "status": "Certified"
  },
  "actions": [
    "get_current_value",
    "get_segment_breakdown",
    "get_raw_query",
    "search"
  ]
}
```

## Markdown Serialization

The same canonical response renders as token-efficient Markdown for LLM context injection via Accept header or format query param.

```bash
go run ./cmd/server &>/dev/null & sleep 1; curl -s 'http://localhost:8080/api/v1/concepts/customer-churn-rate?format=markdown'; kill %1 2>/dev/null; wait 2>/dev/null
```

```output
# Customer Churn Rate

**Status:** Certified | **Domain:** Revenue Operations | **Owner:** Jane Torres | **Score:** 0.92

The percentage of customers who stop using a product or service during a given time period.

**Related:** Logo Churn Rate · Revenue Churn Rate · Net Revenue Retention · Revenue Operations · Jane Torres

### Get current churn rate

**Kind:** query

| Parameter | Type | Options | Default |
|-----------|------|---------|--------|
| period | string | monthly, quarterly, annual | monthly |

### Get churn rate trend over time

**Kind:** query | **Target:** trends

| Parameter | Type | Options | Default |
|-----------|------|---------|--------|
| granularity | string | daily, weekly, monthly | monthly |
| range | string | 3m, 6m, 12m | 12m |

### Get churn rate by segment

**Kind:** query | **Target:** segments

| Parameter | Type | Options | Default |
|-----------|------|---------|--------|
| dimension | string | plan_tier, region, cohort_month |  |
| period | string | monthly, quarterly | monthly |

### View underlying data schema

**Kind:** query | **Target:** operational

### View data pipeline details

**Kind:** query | **Target:** operational

### Get raw SQL query for this metric

**Kind:** query

- **explore_segments** — Explore segments *(navigation)*
- **explore_trends** — Explore trends *(navigation)*
- **explore_operational** — Explore operational *(navigation)*
- **explore_correlations** — Explore correlations *(navigation)*
### Search concepts

**Kind:** navigate

| Parameter | Type | Options | Default |
|-----------|------|---------|--------|
| q | string |  |  |
| domain | string |  |  |
| type | string |  |  |
| status | string | Certified, Draft, Deprecated |  |
| limit | integer |  | 10 |

```

## Execute — Execution Plan

The execute endpoint returns a fully described execution plan — what would need to happen to fulfill an action against an external system. The engine assembles the plan but never invokes external systems.

```bash
go run ./cmd/server &>/dev/null & sleep 1; curl -s -X POST http://localhost:8080/api/v1/concepts/customer-churn-rate/execute -H "Content-Type: application/json" -d '{"action":"get_current_value","params":{"period":"quarterly"}}' | jq .; kill %1 2>/dev/null; wait 2>/dev/null
```

```output
{
  "@context": "https://collibra.com/ontology/context-engine/v1",
  "@type": "ExecutionPlan",
  "properties": {
    "conceptSlug": "customer-churn-rate",
    "actionName": "get_current_value",
    "parameters": {
      "period": "quarterly"
    },
    "timestamp": "2026-04-06T20:05:39Z"
  },
  "plan": {
    "targetSystem": "analytics-warehouse",
    "protocol": "sql",
    "specification": {
      "concept": "Customer Churn Rate",
      "parameters": {
        "period": "quarterly"
      },
      "target": "",
      "type": "query"
    }
  },
  "links": [
    {
      "rel": "concept",
      "href": "/api/v1/concepts/customer-churn-rate",
      "title": "Customer Churn Rate"
    },
    {
      "rel": "next",
      "href": "/api/v1/concepts/customer-churn-rate?direction=segments",
      "title": "segments"
    },
    {
      "rel": "next",
      "href": "/api/v1/concepts/customer-churn-rate?direction=trends",
      "title": "trends"
    },
    {
      "rel": "next",
      "href": "/api/v1/concepts/customer-churn-rate?direction=operational",
      "title": "operational"
    },
    {
      "rel": "next",
      "href": "/api/v1/concepts/customer-churn-rate?direction=correlations",
      "title": "correlations"
    }
  ],
  "actions": null
}
```

```bash
go run ./cmd/server &>/dev/null &
sleep 1

echo "--- Add a new edge with directionAffinity=compliance ---"
curl -s -X POST http://localhost:8080/api/v1/publish \
  -H "Content-Type: application/json" \
  -d '{"operations":[{"op":"add-edge","edge":{"from":"customer-churn-rate","to":"net-revenue-retention","type":"compliance-link","directionAffinity":"compliance","properties":{"regulation":"SOX"}}}]}' | jq .

echo "--- Directions now include compliance ---"
curl -s http://localhost:8080/api/v1/concepts/customer-churn-rate | jq '[.links[] | select(.rel=="direction") | .title]'

kill %1 2>/dev/null
wait 2>/dev/null

```

```output
--- Add a new edge with directionAffinity=compliance ---
{
  "applied": 1,
  "status": "ok"
}
--- Directions now include compliance ---
[
  "segments",
  "trends",
  "operational",
  "correlations",
  "compliance"
]
```

The compliance direction appeared automatically after adding an edge with directionAffinity=compliance. No code change, no configuration — add an edge, gain an affordance.

## Search

```bash
go run ./cmd/server &>/dev/null & sleep 1; curl -s 'http://localhost:8080/api/v1/concepts/customer-churn-rate/search?q=churn&limit=3' | jq .; kill %1 2>/dev/null; wait 2>/dev/null
```

```output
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
      "score": 0.88,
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
      "slug": "logo-churn-rate",
      "name": "Logo Churn Rate",
      "type": "Concept",
      "score": 0.85,
      "properties": {
        "definition": "The percentage of customer accounts (logos) lost during a given time period, regardless of revenue impact.",
        "domain": "Revenue Operations",
        "freshness": "2026-04-01T08:00:00Z",
        "name": "Logo Churn Rate",
        "owner": "Jane Torres",
        "qualifiedName": "Revenue Operations > Logo Churn Rate",
        "score": 0.85,
        "status": "Certified"
      },
      "directions": null,
      "href": "/api/v1/concepts/logo-churn-rate"
    }
  ],
  "total": 3
}
```

## Tests

```bash
go test ./... -count=1
```

```output
?   	github.com/collibra/context-engine/cli	[no test files]
?   	github.com/collibra/context-engine/cmd/cli	[no test files]
?   	github.com/collibra/context-engine/cmd/server	[no test files]
?   	github.com/collibra/context-engine/internal/api	[no test files]
?   	github.com/collibra/context-engine/internal/config	[no test files]
?   	github.com/collibra/context-engine/internal/graph	[no test files]
?   	github.com/collibra/context-engine/internal/models	[no test files]
?   	github.com/collibra/context-engine/internal/version	[no test files]
```

No tests yet — all 8 packages are untested. TDD agents (tdd-red, tdd-green, tdd-refactor) are configured and ready to drive test-first development.
