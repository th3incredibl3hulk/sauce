#!/usr/bin/env bash
# Rebuild demos/01-harvest.md from scratch against a clean stack.
#
# Typical workflow:
#   make restart-clean                    # wipe DB + start Docker stack on :9090 (interactive)
#   bash demos/rebuild-01-harvest.sh      # run this once the stack is healthy
#
# Local dev override:
#   CE_SERVER=http://localhost:8080 bash demos/rebuild-01-harvest.sh
#
# Requires ANTHROPIC_API_KEY for the curate (LLM extraction) step.
# Add it to .envrc and run: direnv allow
set -euo pipefail

SERVER="${CE_SERVER:-http://localhost:9090}"
DEMO=demos/01-harvest.md
FIXTURE=demos/fixtures/feedbackforce-prd.md

echo "Building demo against $SERVER ..."

if [ -z "${ANTHROPIC_API_KEY:-}" ]; then
    echo "WARNING: ANTHROPIC_API_KEY not set — curate step will fail."
    echo "         Add it to .envrc and run: direnv allow"
fi

# Wait for server to be healthy (up to 60s).
echo "Waiting for server..."
for i in $(seq 1 30); do
    if curl -sf "$SERVER/healthz" >/dev/null 2>&1; then
        echo "  server healthy"
        break
    fi
    if [ "$i" -eq 30 ]; then
        echo "  server not ready after 60s"
        echo "  Run: make restart-clean   (Docker, :9090)"
        echo "  Or:  make dev             (local, CE_SERVER=http://localhost:8080)"
        exit 1
    fi
    sleep 2
done

rm -f "$DEMO"

# Slug discovery: curate consistently creates 'feedbackforce'. Try direct GET first,
# fall back to text search for resilience if the LLM chose a different slug.
FIND_SLUG="SLUG=\$(curl -sf '$SERVER/api/v1/concepts/feedbackforce' > /dev/null 2>&1 && echo feedbackforce || \
  curl -sf '$SERVER/api/v1/concepts/general/search?q=feedbackforce&limit=1' \
  | jq -r '.results[0].slug // \"feedbackforce\"')"

showboat init "$DEMO" '01 — From Docs to Knowledge Graph'

showboat note "$DEMO" "A product team's knowledge is scattered across PRDs, Slack threads, and PR reviews. In 60 seconds, we'll turn a product requirements document into a queryable, navigable knowledge graph."

# Stable: outputs "ok" regardless of graph state.
showboat exec "$DEMO" bash \
    "curl -sf $SERVER/healthz | jq -r '.status'"

showboat note "$DEMO" "Here's the source document — a PRD for FeedbackForce, an AI feedback platform."

# Stable: file content never changes.
showboat exec "$DEMO" bash "cat $FIXTURE"

showboat note "$DEMO" "Feed it to the context engine. The LLM reads the document and extracts concepts, relationships, and ownership into the graph."

# Non-deterministic: sorted union normalizes output across runs, but concept set varies.
showboat exec "$DEMO" bash \
    "jq -Rs '{\"text\": .}' < $FIXTURE \
   | curl -s -X POST $SERVER/api/v1/curate -H 'Content-Type: application/json' -d @- \
   | jq '{concepts:([.created[],.matched[].slug]|unique|sort)}'"

showboat note "$DEMO" "Raw concepts extracted. Now apply knowledge from oustide the sources — certify the product, assign ownership, and map technical dependencies."

# Stable: hand-crafted operations, deterministic output.
# 'applied' count assumes all key concepts were extracted by curate (7 = 3 update-node + 3 add-edge + 1 add-action).
showboat exec "$DEMO" bash \
    "jq -n '{operations:[
    {op:\"update-node\",node:{slug:\"feedbackforce\",type:\"concept\",properties:{status:\"Certified\",owner:\"Hannah Taylor\"}}},
    {op:\"update-node\",node:{slug:\"nlp-engine\",type:\"concept\",properties:{owner:\"David Williams\"}}},
    {op:\"update-node\",node:{slug:\"inference-pipeline\",type:\"concept\",properties:{owner:\"David Williams\"}}},
    {op:\"add-edge\",edge:{from:\"feedbackforce\",to:\"nlp-engine\",type:\"dependsOn\",directionAffinity:\"technical\"}},
    {op:\"add-edge\",edge:{from:\"feedbackforce\",to:\"inference-pipeline\",type:\"dependsOn\",directionAffinity:\"technical\"}},
    {op:\"add-edge\",edge:{from:\"feedbackforce\",to:\"feedback-data-schema\",type:\"dependsOn\",directionAffinity:\"technical\"}},
    {op:\"add-action\",action:{conceptSlug:\"feedbackforce\",name:\"request-audit\",title:\"Request compliance audit\",kind:\"mutate\"}}
  ]}' | curl -s -X POST $SERVER/api/v1/publish -H 'Content-Type: application/json' -d @- | jq '{applied,status}'"

showboat note "$DEMO" "Governance applied. Now let's explore — everything is queryable."

# Stable: slug list only (scores drift between LLM runs).
showboat exec "$DEMO" bash \
    "${FIND_SLUG}
   curl -s \"$SERVER/api/v1/concepts/\${SLUG}/search?q=feedback&limit=6\" \
   | jq '[.results[].slug]'"

showboat note "$DEMO" "Resolve the primary concept — certified, owned by Hannah Taylor, with a compliance action and technical direction."

# Stable: structural links (self/domain/owner/direction) + governance properties (status/owner).
# 'related' links accumulate on each curate call and are excluded.
showboat exec "$DEMO" bash \
    "${FIND_SLUG}
   curl -s \"$SERVER/api/v1/concepts/\${SLUG}\" \
   | jq '{name:.properties.name,status:.properties.status,owner:.properties.owner,domain:.properties.domain,links:[.links[]|select(.rel|test(\"^(self|domain|owner|direction|canonical|next)$\"))],actions:.actions}'"

showboat note "$DEMO" "Same concept, human-readable format — ready for documentation or LLM context."

# Stable: strip the 'Related:' line — those are fact nodes that accumulate on each curate call.
showboat exec "$DEMO" bash \
    "${FIND_SLUG}
   curl -s \"$SERVER/api/v1/concepts/\${SLUG}?format=markdown\" | grep -v '^\*\*Related:'"

showboat note "$DEMO" "In under 60 seconds, a PRD became a governed, navigable knowledge graph. Engineers and analysts can resolve concepts, navigate ownership, and execute compliance actions — without knowing where the data lives."

echo "✓ demos/01-harvest.md built — run 'showboat verify $DEMO' to check static blocks"
echo "  (curate + search blocks are LLM-backed and non-deterministic — verify will drift between runs)"
