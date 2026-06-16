# 01 — From Docs to Knowledge Graph

*2026-04-16T22:15:12Z by Showboat dev*
<!-- showboat-id: 022f5a8e-35cc-4b34-9948-13263fe422ed -->

A product team's knowledge is scattered across PRDs, Slack threads, and PR reviews. In 60 seconds, we'll turn a product requirements document into a queryable, navigable knowledge graph.

```bash
curl -sf http://localhost:9090/healthz | jq -r '.status'
```

```output
ok
```

Here's the source document — a PRD for FeedbackForce, an AI feedback platform.

```bash
cat demos/fixtures/feedbackforce-prd.md
```

```output
# FeedbackForce Product Requirements Document

## Overview

FeedbackForce (formerly backAIX) is an Einstein Continuous Learning platform that integrates
real-time user feedback into AI models for medium-to-large enterprises in finance, healthcare,
retail, and technology sectors.

## Objectives

- Increase customer satisfaction by 20% through AI personalization
- Reduce operational costs by 15% through adaptive automation
- Deliver measurable improvements in fraud detection and customer engagement

## Core Feature: backAIX

The backAIX module is the heart of FeedbackForce. It processes user feedback through natural
language processing (NLP) to continuously integrate insights into AI models, ensuring ongoing
improvement and adaptability.

backAIX relies on:
- An NLP Engine that parses and interprets feedback in real time
- An Inference Pipeline that runs quantized models in production with minimal latency
- A Feedback Data Schema that governs the JSON/XML payload structure for all enterprise integrations

## Team

Hannah Taylor (VP of Engineering, San Francisco) owns the FeedbackForce product.
David Williams (Engineering Lead, Remote) owns the engineering components including the NLP Engine
and Inference Pipeline.

## Compliance

The system must comply with GDPR and CCPA. This includes encryption at rest and in transit,
role-based access controls, and quarterly security audit schedules. Compliance is owned by
Hannah Taylor and is a hard requirement before GA release.

## Success Metric

The primary success metric is Customer Satisfaction Score — a 20% increase measured via NPS and
CSAT surveys across all enterprise customers.
```

Feed it to the context engine. The LLM reads the document and extracts concepts, relationships, and ownership into the graph.

```bash
jq -Rs '{"text": .}' < demos/fixtures/feedbackforce-prd.md    | curl -s -X POST http://localhost:9090/api/v1/curate -H 'Content-Type: application/json' -d @-    | jq '{concepts:([.created[],.matched[].slug]|unique|sort)}'
```

```output
{
  "concepts": [
    "backaix",
    "ccpa",
    "customer-satisfaction-score",
    "david-williams",
    "feedback-data-schema",
    "feedbackforce",
    "gdpr",
    "hannah-taylor",
    "inference-pipeline",
    "nlp-engine",
    "san-francisco"
  ]
}
```

Raw concepts extracted. Now apply knowledge from outside the sources — certify the product, assign ownership, and map technical dependencies.

```bash
jq -n '{operations:[
    {op:"update-node",node:{slug:"feedbackforce",type:"concept",properties:{status:"Certified",owner:"Hannah Taylor"}}},
    {op:"update-node",node:{slug:"nlp-engine",type:"concept",properties:{owner:"David Williams"}}},
    {op:"update-node",node:{slug:"inference-pipeline",type:"concept",properties:{owner:"David Williams"}}},
    {op:"add-edge",edge:{from:"feedbackforce",to:"nlp-engine",type:"dependsOn",directionAffinity:"technical"}},
    {op:"add-edge",edge:{from:"feedbackforce",to:"inference-pipeline",type:"dependsOn",directionAffinity:"technical"}},
    {op:"add-edge",edge:{from:"feedbackforce",to:"feedback-data-schema",type:"dependsOn",directionAffinity:"technical"}},
    {op:"add-action",action:{conceptSlug:"feedbackforce",name:"request-audit",title:"Request compliance audit",kind:"mutate"}}
  ]}' | curl -s -X POST http://localhost:9090/api/v1/publish -H 'Content-Type: application/json' -d @- | jq '{applied,status}'
```

```output
{
  "applied": 7,
  "status": "ok"
}
```

Extra context applied. Now let's explore — everything is queryable.

```bash
SLUG=$(curl -sf 'http://localhost:9090/api/v1/concepts/feedbackforce' > /dev/null 2>&1 && echo feedbackforce ||   curl -sf 'http://localhost:9090/api/v1/concepts/general/search?q=feedbackforce&limit=1'   | jq -r '.results[0].slug // "feedbackforce"')
   curl -s "http://localhost:9090/api/v1/concepts/${SLUG}/search?q=feedback&limit=6"    | jq '[.results[].slug]'
```

```output
[
  "feedback-data-schema",
  "backaix"
]
```

Resolve the primary concept — certified, owned by Hannah Taylor, with a compliance action and technical direction.

```bash
SLUG=$(curl -sf 'http://localhost:9090/api/v1/concepts/feedbackforce' > /dev/null 2>&1 && echo feedbackforce ||   curl -sf 'http://localhost:9090/api/v1/concepts/general/search?q=feedbackforce&limit=1'   | jq -r '.results[0].slug // "feedbackforce"')
   curl -s "http://localhost:9090/api/v1/concepts/${SLUG}"    | jq '{name:.properties.name,status:.properties.status,owner:.properties.owner,domain:.properties.domain,links:[.links[]|select(.rel|test("^(self|domain|owner|direction|canonical|next)$"))],actions:.actions}'
```

```output
{
  "name": "FeedbackForce",
  "status": "Certified",
  "owner": "Hannah Taylor",
  "domain": "product-management",
  "links": [
    {
      "rel": "self",
      "href": "/api/v1/concepts/feedbackforce"
    },
    {
      "rel": "domain",
      "href": "/api/v1/concepts/product-management",
      "title": "product-management"
    },
    {
      "rel": "owner",
      "href": "/api/v1/concepts/hannah-taylor",
      "title": "Hannah Taylor"
    },
    {
      "rel": "direction",
      "href": "/api/v1/concepts/feedbackforce?direction=technical",
      "title": "technical"
    }
  ],
  "actions": [
    {
      "name": "request-audit",
      "title": "Request compliance audit",
      "kind": "mutate"
    },
    {
      "name": "explore_technical",
      "title": "Explore technical",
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

Same concept, human-readable format — ready for documentation or LLM context.

```bash
SLUG=$(curl -sf 'http://localhost:9090/api/v1/concepts/feedbackforce' > /dev/null 2>&1 && echo feedbackforce ||   curl -sf 'http://localhost:9090/api/v1/concepts/general/search?q=feedbackforce&limit=1'   | jq -r '.results[0].slug // "feedbackforce"')
   curl -s "http://localhost:9090/api/v1/concepts/${SLUG}?format=markdown" | grep -v '^\*\*Related:'
```

```output
# FeedbackForce

**Status:** Certified | **Domain:** product-management | **Owner:** Hannah Taylor

An Einstein Continuous Learning platform that integrates real-time user feedback into AI models for medium-to-large enterprises.


### Request compliance audit

**Kind:** mutate

- **explore_technical** — Explore technical *(navigation)*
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

In under 60 seconds, a PRD became a governed, navigable knowledge graph. Engineers and analysts can resolve concepts, navigate ownership, and execute compliance actions — without knowing where the data lives.
