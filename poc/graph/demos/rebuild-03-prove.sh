#!/usr/bin/env bash
# Rebuild demos/03-prove.md from scratch against a live stack.
#
# Typical workflow:
#   make up                               # Docker stack on :9090 (already running)
#   bash demos/rebuild-03-prove.sh        # run once stack is healthy
#
# Local dev override:
#   CE_SERVER=http://localhost:8080 bash demos/rebuild-03-prove.sh
#
# NOTE: Block 7 hits localhost:7878 (knowledge-graph Oxigraph) directly.
#       /api/v1/query goes to the prove-sidecar's separate embedded Oxigraph and
#       will NOT contain concept triples.
set -euo pipefail

SERVER="${CE_SERVER:-http://localhost:9090}"
SPARQL_URL="${CE_SPARQL_URL:-http://localhost:7878}"
DEMO=demos/03-prove.md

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

showboat init "$DEMO" '03 — Prove It'

showboat note "$DEMO" "Demos 1 and 2 built a knowledge graph and queried it five different ways. Demo 3 shows how the same graph becomes the substrate for *formal proof* — a Datalog reasoner that returns verifiable derivations or an honest 'cannot prove.' The scenarios today target the questions technical leaders ask when buying AI software: where does my stack break, and what's reaching where it shouldn't?"

# Block 1 — health check
showboat exec "$DEMO" bash \
    "curl -sf $SERVER/healthz | jq '{status,concepts,facts}'"

showboat note "$DEMO" "Start with the canonical example. Three parent facts, two recursive rules. The system doesn't just answer yes — it returns the proof tree, every step citing the fact or rule that justified it. An LLM can verify this derivation without re-running the reasoner."

# Block 2 — primer: inline family/ancestor proof
showboat exec "$DEMO" bash \
    "printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts 'parent(alice, bob). parent(bob, carol). parent(carol, dave).' \
  --rules 'ancestor(?X, ?Y) :- parent(?X, ?Y). ancestor(?X, ?Z) :- parent(?X, ?Y), ancestor(?Y, ?Z).' \
  'ancestor(alice, dave)'"

showboat note "$DEMO" "Rules and facts move out of prompt strings into versioned, reviewable artifacts. reliability-rules.dl encodes the operational policy: a *weak link* is a critical system that reaches an external dependency with a bronze SLA. The proof tree exposes the exact hop chain — a RAG chatbot pulling a bronze-SLA embedding provider through two layers of indirection."

# Block 3 — file-based reliability rule set
showboat exec "$DEMO" bash \
    "printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts @demos/fixtures/reliability.dl \
  --rules @demos/fixtures/reliability-rules.dl \
  'weak_link(rag_chatbot)'"

showboat note "$DEMO" "Same rule set, different question. The \`reaches\` predicate is recursive — it chains through depends_on edges. This is blast-radius analysis: if pgvector goes down, what production systems get paged? The derivation shows the exact dependency chain, two hops deep."

# Block 4 — transitive reach
showboat exec "$DEMO" bash \
    "printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts @demos/fixtures/reliability.dl \
  --rules @demos/fixtures/reliability-rules.dl \
  'reaches(rag_chatbot, pgvector)'"

showboat note "$DEMO" "Reverse the direction. Does OpenAI's API *reach* our RAG chatbot? Of course not — dependency edges are directional. The reasoner returns \`not provable\` with no derivation. This is the contract agents need: proof-or-silence, never a confident-sounding hallucination."

# Block 5 — honest failure (|| true prevents non-zero exit from killing the script)
showboat exec "$DEMO" bash \
    "printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts @demos/fixtures/reliability.dl \
  --rules @demos/fixtures/reliability-rules.dl \
  'reaches(openai_api, rag_chatbot)' || true"

showboat note "$DEMO" "Pivot to data flow. PII enters an enrichment service, gets concatenated into a prompt, and hits an external LLM. The \`leak\` rule uses negation-as-failure: a flow is a leak if sensitive data reaches an external sink *and* no redactor sits on the path. With no \`redacts\` fact present, sanitized fails — and the leak is formally proved. Insert a \`redacts(prompt_builder)\` fact and the same goal becomes unprovable: the fix is verified by the absence of a proof."

# Block 6 — leak path with negation-as-failure
showboat exec "$DEMO" bash \
    "printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts 'flows(pii_store, enrichment_svc). flows(enrichment_svc, prompt_builder). flows(prompt_builder, external_llm). sensitive(pii_store). external(external_llm).' \
  --rules 'reaches_flow(?X, ?Y) :- flows(?X, ?Y). reaches_flow(?X, ?Z) :- flows(?X, ?Y), reaches_flow(?Y, ?Z). sanitized(?X, ?Y) :- sensitive(?X), external(?Y), reaches_flow(?X, ?M), redacts(?M), reaches_flow(?M, ?Y). leak(?X, ?Y) :- sensitive(?X), external(?Y), reaches_flow(?X, ?Y), ~sanitized(?X, ?Y).' \
  'leak(pii_store, external_llm)'"

showboat note "$DEMO" "Now the payoff. The FeedbackForce dependencies we extracted from a PRD in Demo 1 live in the SPARQL store. One query pulls the dependency graph; we layer a three-fact operational policy on top (which system is critical, which dep is external, which SLA applies); the reasoner proves the weak link. Graph state + policy overlay → formal fragility analysis. No ETL, no second system."

# Block 7 — graph-derived facts: weak_link(feedbackforce)
# Hits localhost:7878 (knowledge-graph Oxigraph) — NOT /api/v1/query (prove-sidecar store).
showboat exec "$DEMO" bash \
    "DEPS=\$(curl -sf -X POST $SPARQL_URL/query \
  -H 'Content-Type: application/sparql-query' \
  -H 'Accept: application/sparql-results+json' \
  --data 'SELECT ?from ?to WHERE {
    ?e a <https://collibra.com/context-engine/Edge> .
    ?e <https://collibra.com/context-engine/edgeType> \"dependsOn\" .
    ?e <https://collibra.com/context-engine/from> ?fromURI .
    ?e <https://collibra.com/context-engine/to> ?toURI .
    BIND(REPLACE(STR(?fromURI), \"^.*/\", \"\") AS ?from)
    BIND(REPLACE(STR(?toURI), \"^.*/\", \"\") AS ?to)
  }' | jq -r '.results.bindings[] | \"depends_on(\" + (.from.value | gsub(\"-\"; \"_\")) + \", \" + (.to.value | gsub(\"-\"; \"_\")) + \").\"' | tr '\n' ' ')
POLICY='critical(feedbackforce). external(nlp_engine). sla(nlp_engine, bronze).'
printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts \"\$DEPS \$POLICY\" \
  --rules @demos/fixtures/reliability-rules.dl \
  'weak_link(feedbackforce)'"

showboat note "$DEMO" "Counterfactual reasoning. Propose an architectural fix — add a gold-SLA fallback for the bronze NLP provider — and define what resilience means. The graph never mutated; the fix exists only inside the proof request. The derivation shows every fact participating in the conclusion. Agents can stress-test 'what if we added this fallback?' before a single line of infra changes."

# Block 8 — counterfactual: fix verified
showboat exec "$DEMO" bash \
    "DEPS=\$(curl -sf -X POST $SPARQL_URL/query \
  -H 'Content-Type: application/sparql-query' \
  -H 'Accept: application/sparql-results+json' \
  --data 'SELECT ?from ?to WHERE {
    ?e a <https://collibra.com/context-engine/Edge> .
    ?e <https://collibra.com/context-engine/edgeType> \"dependsOn\" .
    ?e <https://collibra.com/context-engine/from> ?fromURI .
    ?e <https://collibra.com/context-engine/to> ?toURI .
    BIND(REPLACE(STR(?fromURI), \"^.*/\", \"\") AS ?from)
    BIND(REPLACE(STR(?toURI), \"^.*/\", \"\") AS ?to)
  }' | jq -r '.results.bindings[] | \"depends_on(\" + (.from.value | gsub(\"-\"; \"_\")) + \", \" + (.to.value | gsub(\"-\"; \"_\")) + \").\"' | tr '\n' ' ')
POLICY='critical(feedbackforce). external(nlp_engine). sla(nlp_engine, bronze). fallback(nlp_engine, anthropic_nlp). sla(anthropic_nlp, gold).'
printf 'server_url: $SERVER\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove \
  --output markdown \
  --facts \"\$DEPS \$POLICY\" \
  --rules 'reaches(?X, ?Y) :- depends_on(?X, ?Y). reaches(?X, ?Z) :- depends_on(?X, ?Y), reaches(?Y, ?Z). resilient(?X) :- critical(?X), depends_on(?X, ?Y), sla(?Y, bronze), fallback(?Y, ?Z), sla(?Z, gold).' \
  'resilient(feedbackforce)'"

showboat note "$DEMO" "Graph supplies facts. Rules encode operational policy. Proofs deliver certainty — and honest 'cannot prove' when certainty isn't available. Demo 1 turned docs into a graph. Demo 2 queried it five ways. Demo 3 reasons over it formally: blast-radius analysis, leak-path verification, counterfactual resilience checks. A context engine that AI platforms can trust, because trust is derivable."

echo "✓ demos/03-prove.md built — run 'showboat verify $DEMO' to check all blocks"
