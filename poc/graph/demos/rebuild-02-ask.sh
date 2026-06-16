#!/usr/bin/env bash
# Rebuild demos/02-ask.md from scratch against a live stack.
#
# Typical workflow:
#   make up                               # Docker stack on :9090 (already running)
#   bash demos/rebuild-02-ask.sh          # run once stack is healthy
#
# Local dev override:
#   CE_SERVER=http://localhost:8080 bash demos/rebuild-02-ask.sh
#
# NOTE: Block 7 hits localhost:7878 (knowledge-graph Oxigraph) directly.
#       /api/v1/query goes to the prove-sidecar's separate embedded Oxigraph and
#       will NOT contain concept triples.
set -euo pipefail

SERVER="${CE_SERVER:-http://localhost:9090}"
SPARQL_URL="${CE_SPARQL_URL:-http://localhost:7878}"
DEMO=demos/02-ask.md

echo "Building demo against $SERVER ..."

# Wait for server to be healthy (up to 60s).
echo "Waiting for server..."
for i in $(seq 1 30); do
    if curl -sf "$SERVER/healthz" >/dev/null 2>&1; then
        echo "  server healthy"
        break
    fi
    if [ "$i" -eq 30 ]; then
        echo "  server not ready after 60s"
        echo "  Run: make up   (Docker, :9090)"
        echo "  Or:  make dev  (local, CE_SERVER=http://localhost:8080)"
        exit 1
    fi
    sleep 2
done

rm -f "$DEMO"

showboat init "$DEMO" '02 — Ask the Graph'

showboat note "$DEMO" "The graph is built. Now let's ask it everything. The same knowledge graph answers REST resolves, hybrid search, Datalog proofs, and SPARQL queries — no ETL, no index rebuild, no second system."

# Block 1 — healthz (stable)
showboat exec "$DEMO" bash \
    "curl -sf $SERVER/healthz | jq '{status,concepts}'"

showboat note "$DEMO" "Graph is healthy. Before querying, we confirm the FeedbackForce concepts are present — or seed them if running standalone without Demo 1."

# Block 2 — seed check (stable, idempotent)
# Checks if feedbackforce is Certified; seeds out of band state via publish if not.
showboat exec "$DEMO" bash \
    "STATUS=\$(curl -sf $SERVER/api/v1/concepts/feedbackforce 2>/dev/null | jq -r '.properties.status // \"\"' 2>/dev/null)
   if [ \"\$STATUS\" != \"Certified\" ]; then
     jq -n '{operations:[
       {op:\"update-node\",node:{slug:\"feedbackforce\",type:\"concept\",properties:{name:\"FeedbackForce\",status:\"Certified\",owner:\"Hannah Taylor\"}}},
       {op:\"update-node\",node:{slug:\"nlp-engine\",type:\"concept\",properties:{name:\"NLP Engine\",owner:\"David Williams\"}}},
       {op:\"update-node\",node:{slug:\"inference-pipeline\",type:\"concept\",properties:{name:\"Inference Pipeline\",owner:\"David Williams\"}}},
       {op:\"update-node\",node:{slug:\"feedback-data-schema\",type:\"concept\",properties:{name:\"Feedback Data Schema\"}}},
       {op:\"add-edge\",edge:{from:\"feedbackforce\",to:\"nlp-engine\",type:\"dependsOn\",directionAffinity:\"technical\"}},
       {op:\"add-edge\",edge:{from:\"feedbackforce\",to:\"inference-pipeline\",type:\"dependsOn\",directionAffinity:\"technical\"}},
       {op:\"add-edge\",edge:{from:\"feedbackforce\",to:\"feedback-data-schema\",type:\"dependsOn\",directionAffinity:\"technical\"}}
     ]}' | curl -s -X POST $SERVER/api/v1/publish -H 'Content-Type: application/json' -d @- > /dev/null
   fi
   curl -sf $SERVER/api/v1/concepts/feedbackforce \
     | jq '{name:.properties.name,status:.properties.status,owner:.properties.owner}'"

showboat note "$DEMO" "The graph supports hybrid search — BM25 text match combined with vector similarity. A single query crosses all domains simultaneously — here we search for 'feedback' and get back concepts from product, engineering, and compliance domains."

# Block 3 — cross-graph search (stable: slug/name/domain; scores dropped)
showboat exec "$DEMO" bash \
    "curl -sf '$SERVER/api/v1/concepts/general/search?q=feedback&limit=5' \
   | jq '[.results[]|{slug,name,domain:.properties.domain}]'"

showboat note "$DEMO" "Resolve returns a SIREN-inspired hypermedia document: properties, typed links, and executable actions. Machine-readable JSON+LD, directly consumable by LLMs and downstream tools."

# Block 4 — resolve JSON+LD (stable: structural links only; 'related' excluded)
showboat exec "$DEMO" bash \
    "curl -sf '$SERVER/api/v1/concepts/feedbackforce' \
   | jq '{name:.properties.name,status:.properties.status,owner:.properties.owner,domain:.properties.domain,links:[.links[]|select(.rel|test(\"^(self|domain|owner|direction|canonical)$\"))]}'"

showboat note "$DEMO" "Concepts expose faceted views called directions. The technical direction surfaces only the dependency graph — what this product depends on at the engineering level."

# Block 5 — direction navigation (stable: hand-published edges, items and links sorted)
showboat exec "$DEMO" bash \
    "curl -sf '$SERVER/api/v1/concepts/feedbackforce?direction=technical' \
   | jq '{direction,status:.properties.status,owner:.properties.owner,dependencies:[.properties.items|sort_by(.slug)[].slug],links:([.links[]|select(.rel==\"self\" or .rel==\"canonical\" or .rel==\"dependsOn\")]|sort_by([.rel,.href]))}'"

showboat note "$DEMO" "The CLI exposes the full API from the terminal. The prove command runs Datalog reasoning through the sidecar and returns a verifiable proof tree — not just an answer, but a derivation."

# Block 6 — CLI prove (stable: Datalog is deterministic; config created inline per-block)
showboat exec "$DEMO" bash \
    "printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts 'owns(hannah_taylor, feedbackforce). certified(feedbackforce).' \
  --rules 'trusted(?X) :- certified(?X), owns(?Owner, ?X).' \
  'trusted(feedbackforce)'"

showboat note "$DEMO" "The graph is also a SPARQL store. Every concept published via the REST API is simultaneously queryable as RDF — governance dashboards, compliance reports, and standards-compliant tooling all speak the same graph."

# Block 7 — SPARQL ownership query (stable: only hand-published owners; rows sorted)
# Hits localhost:7878 (knowledge-graph Oxigraph) — NOT /api/v1/query (prove-sidecar store).
showboat exec "$DEMO" bash \
    "curl -sf -X POST $SPARQL_URL/query \
  -H 'Content-Type: application/sparql-query' \
  -H 'Accept: application/sparql-results+json' \
  --data 'SELECT ?name ?owner ?status WHERE {
    { ?s a <https://collibra.com/context-engine/concept> } UNION { ?s a <https://collibra.com/context-engine/Concept> }
    OPTIONAL { ?s <https://collibra.com/context-engine/name> ?name }
    OPTIONAL { ?s <https://collibra.com/context-engine/owner> ?owner }
    OPTIONAL { ?s <https://collibra.com/context-engine/status> ?status }
    FILTER(BOUND(?owner))
  }' | jq '[.results.bindings[]|[.name.value//\"?\",.owner.value//\"-\",.status.value//\"-\"]]|sort'"

showboat note "$DEMO" "One graph, five interfaces: REST JSON+LD, hybrid search, direction navigation, Datalog proof, SPARQL. Hypermedia lets you navigate like you would on the internet. Your agents are fluent in markdown and MCP tools. SPARQL lets you express any question that can have an answer. Datalog lets you prove the answer you got is the right one. All consistent. All queryable against the same store."

echo "✓ demos/02-ask.md built — run 'showboat verify $DEMO' to check all blocks"
