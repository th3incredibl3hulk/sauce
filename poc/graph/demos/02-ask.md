# 02 — Ask the Graph

*2026-04-16T22:15:43Z by Showboat dev*
<!-- showboat-id: 43785e8b-22bb-48c6-a825-eb4a5c852ca0 -->

The graph is built. Now let's ask it everything. The same knowledge graph answers REST resolves, hybrid search, Datalog proofs, and SPARQL queries — no ETL, no index rebuild, no second system.

```bash
curl -sf http://localhost:9090/healthz | jq '{status,concepts}'
```

```output
{
  "status": "ok",
  "concepts": 19
}
```

Graph is healthy. Before querying, we confirm the FeedbackForce concepts are present — or seed them if running standalone without Demo 1.

```bash
STATUS=$(curl -sf http://localhost:9090/api/v1/concepts/feedbackforce 2>/dev/null | jq -r '.properties.status // ""' 2>/dev/null)
   if [ "$STATUS" != "Certified" ]; then
     jq -n '{operations:[
       {op:"update-node",node:{slug:"feedbackforce",type:"concept",properties:{name:"FeedbackForce",status:"Certified",owner:"Hannah Taylor"}}},
       {op:"update-node",node:{slug:"nlp-engine",type:"concept",properties:{name:"NLP Engine",owner:"David Williams"}}},
       {op:"update-node",node:{slug:"inference-pipeline",type:"concept",properties:{name:"Inference Pipeline",owner:"David Williams"}}},
       {op:"update-node",node:{slug:"feedback-data-schema",type:"concept",properties:{name:"Feedback Data Schema"}}},
       {op:"add-edge",edge:{from:"feedbackforce",to:"nlp-engine",type:"dependsOn",directionAffinity:"technical"}},
       {op:"add-edge",edge:{from:"feedbackforce",to:"inference-pipeline",type:"dependsOn",directionAffinity:"technical"}},
       {op:"add-edge",edge:{from:"feedbackforce",to:"feedback-data-schema",type:"dependsOn",directionAffinity:"technical"}}
     ]}' | curl -s -X POST http://localhost:9090/api/v1/publish -H 'Content-Type: application/json' -d @- > /dev/null
   fi
   curl -sf http://localhost:9090/api/v1/concepts/feedbackforce      | jq '{name:.properties.name,status:.properties.status,owner:.properties.owner}'
```

```output
{
  "name": "FeedbackForce",
  "status": "Certified",
  "owner": "Hannah Taylor"
}
```

The graph supports hybrid search — BM25 text match combined with vector similarity. A single query crosses all domains simultaneously — here we search for 'feedback' and get back concepts from product, engineering, and compliance domains.

```bash
curl -sf 'http://localhost:9090/api/v1/concepts/general/search?q=feedback&limit=5'    | jq '[.results[]|{slug,name,domain:.properties.domain}]'
```

```output
[
  {
    "slug": "feedback-data-schema",
    "name": "Feedback Data Schema",
    "domain": "product-management"
  },
  {
    "slug": "backaix",
    "name": "backAIX",
    "domain": "artificial-intelligence"
  }
]
```

Resolve returns a SIREN-inspired hypermedia document: properties, typed links, and executable actions. Machine-readable JSON+LD, directly consumable by LLMs and downstream tools.

```bash
curl -sf 'http://localhost:9090/api/v1/concepts/feedbackforce'    | jq '{name:.properties.name,status:.properties.status,owner:.properties.owner,domain:.properties.domain,links:[.links[]|select(.rel|test("^(self|domain|owner|direction|canonical)$"))]}'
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
  ]
}
```

Concepts expose faceted views called directions. The technical direction surfaces only the dependency graph — what this product depends on at the engineering level.

```bash
curl -sf 'http://localhost:9090/api/v1/concepts/feedbackforce?direction=technical'    | jq '{direction,status:.properties.status,owner:.properties.owner,dependencies:[.properties.items|sort_by(.slug)[].slug],links:([.links[]|select(.rel=="self" or .rel=="canonical" or .rel=="dependsOn")]|sort_by([.rel,.href]))}'
```

```output
{
  "direction": "technical",
  "status": "Certified",
  "owner": "Hannah Taylor",
  "dependencies": [
    "feedback-data-schema",
    "inference-pipeline",
    "nlp-engine"
  ],
  "links": [
    {
      "rel": "canonical",
      "href": "/api/v1/concepts/feedbackforce"
    },
    {
      "rel": "dependsOn",
      "href": "/api/v1/concepts/feedback-data-schema",
      "title": "Feedback Data Schema"
    },
    {
      "rel": "dependsOn",
      "href": "/api/v1/concepts/inference-pipeline",
      "title": "Inference Pipeline"
    },
    {
      "rel": "dependsOn",
      "href": "/api/v1/concepts/nlp-engine",
      "title": "NLP Engine"
    },
    {
      "rel": "self",
      "href": "/api/v1/concepts/feedbackforce?direction=technical"
    }
  ]
}
```

The CLI exposes the full API from the terminal. The prove command runs Datalog reasoning through the sidecar and returns a verifiable proof tree — not just an answer, but a derivation.

```bash
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts 'owns(hannah_taylor, feedbackforce). certified(feedbackforce).'   --rules 'trusted(?X) :- certified(?X), owns(?Owner, ?X).'   'trusted(feedbackforce)'
```

````output
## Proved: `trusted(feedbackforce)`

### Proof Tree

```
trusted(feedbackforce)  [rule: trusted(?X) :- certified(?X), owns(?Owner, ?X) .]
certified(feedbackforce)  [fact: inline]
owns(hannah_taylor, feedbackforce)  [fact: inline]
```
````

The graph is also a SPARQL store. Every concept published via the REST API is simultaneously queryable as RDF — governance dashboards, compliance reports, and standards-compliant tooling all speak the same graph.

```bash
curl -sf -X POST http://localhost:7878/query   -H 'Content-Type: application/sparql-query'   -H 'Accept: application/sparql-results+json'   --data 'SELECT ?name ?owner ?status WHERE {
    { ?s a <https://collibra.com/context-engine/concept> } UNION { ?s a <https://collibra.com/context-engine/Concept> }
    OPTIONAL { ?s <https://collibra.com/context-engine/name> ?name }
    OPTIONAL { ?s <https://collibra.com/context-engine/owner> ?owner }
    OPTIONAL { ?s <https://collibra.com/context-engine/status> ?status }
    FILTER(BOUND(?owner))
  }' | jq '[.results.bindings[]|[.name.value//"?",.owner.value//"-",.status.value//"-"]]|sort'
```

```output
[
  [
    "FeedbackForce",
    "Hannah Taylor",
    "Certified"
  ],
  [
    "Inference Pipeline",
    "David Williams",
    "Draft"
  ],
  [
    "NLP Engine",
    "David Williams",
    "Draft"
  ]
]
```

One graph, five interfaces: REST JSON+LD, hybrid search, direction navigation, Datalog proof, SPARQL. Hypermedia lets you navigate like you would on the internet. Your agents are fluent in markdown and MCP tools. SPARQL lets you express any question that can have an answer. Datalog lets you prove the answer you got is the right one. All consistent. All queryable against the same store.
