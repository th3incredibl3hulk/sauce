# 03 — Prove It

*2026-04-16T23:39:30Z by Showboat dev*
<!-- showboat-id: 0e533610-a11b-4421-8853-c491688e1014 -->

Demos 1 and 2 built a knowledge graph and queried it five different ways. Demo 3 shows how the same graph becomes the substrate for *formal proof* — a Datalog reasoner that returns verifiable derivations or an honest 'cannot prove.' The scenarios today target the questions technical leaders ask when buying AI software: where does my stack break, and what's reaching where it shouldn't?

```bash
curl -sf http://localhost:9090/healthz | jq '{status,concepts,facts}'
```

```output
{
  "status": "ok",
  "concepts": 19,
  "facts": 93
}
```

Start with the canonical example. Three parent facts, two recursive rules. The system doesn't just answer yes — it returns the proof tree, every step citing the fact or rule that justified it. An LLM can verify this derivation without re-running the reasoner.

```bash
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts 'parent(alice, bob). parent(bob, carol). parent(carol, dave).'   --rules 'ancestor(?X, ?Y) :- parent(?X, ?Y). ancestor(?X, ?Z) :- parent(?X, ?Y), ancestor(?Y, ?Z).'   'ancestor(alice, dave)'
```

````output
## Proved: `ancestor(alice, dave)`

### Proof Tree

```
ancestor(alice, dave)  [rule: ancestor(?X, ?Z) :- parent(?X, ?Y), ancestor(?Y, ?Z) .]
parent(alice, bob)  [fact: inline]
ancestor(bob, dave)  [rule: ancestor(?X, ?Z) :- parent(?X, ?Y), ancestor(?Y, ?Z) .]
parent(bob, carol)  [fact: inline]
ancestor(carol, dave)  [rule: ancestor(?X, ?Y) :- parent(?X, ?Y) .]
parent(carol, dave)  [fact: inline]
```
````

Rules and facts move out of prompt strings into versioned, reviewable artifacts. reliability-rules.dl encodes the operational policy: a *weak link* is a critical system that reaches an external dependency with a bronze SLA. The proof tree exposes the exact hop chain — a RAG chatbot pulling a bronze-SLA embedding provider through two layers of indirection.

```bash
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts @demos/fixtures/reliability.dl   --rules @demos/fixtures/reliability-rules.dl   'weak_link(rag_chatbot)'
```

````output
## Proved: `weak_link(rag_chatbot)`

### Proof Tree

```
weak_link(rag_chatbot)  [rule: weak_link(?X) :- critical(?X), reaches(?X, ?Y), sla(?Y, bronze) .]
critical(rag_chatbot)  [fact: inline]
reaches(rag_chatbot, openai_api)  [rule: reaches(?X, ?Z) :- depends_on(?X, ?Y), reaches(?Y, ?Z) .]
depends_on(rag_chatbot, embedding_service)  [fact: inline]
reaches(embedding_service, openai_api)  [rule: reaches(?X, ?Y) :- depends_on(?X, ?Y) .]
depends_on(embedding_service, openai_api)  [fact: inline]
sla(openai_api, bronze)  [fact: inline]
```
````

Same rule set, different question. The `reaches` predicate is recursive — it chains through depends_on edges. This is blast-radius analysis: if pgvector goes down, what production systems get paged? The derivation shows the exact dependency chain, two hops deep.

```bash
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts @demos/fixtures/reliability.dl   --rules @demos/fixtures/reliability-rules.dl   'reaches(rag_chatbot, pgvector)'
```

````output
## Proved: `reaches(rag_chatbot, pgvector)`

### Proof Tree

```
reaches(rag_chatbot, pgvector)  [rule: reaches(?X, ?Z) :- depends_on(?X, ?Y), reaches(?Y, ?Z) .]
depends_on(rag_chatbot, vector_db)  [fact: inline]
reaches(vector_db, pgvector)  [rule: reaches(?X, ?Y) :- depends_on(?X, ?Y) .]
depends_on(vector_db, pgvector)  [fact: inline]
```
````

Reverse the direction. Does OpenAI's API *reach* our RAG chatbot? Of course not — dependency edges are directional. The reasoner returns `not provable` with no derivation. This is the contract agents need: proof-or-silence, never a confident-sounding hallucination.

```bash
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts @demos/fixtures/reliability.dl   --rules @demos/fixtures/reliability-rules.dl   'reaches(openai_api, rag_chatbot)' || true
```

```output
goal "reaches(openai_api, rag_chatbot)" is not provable
```

Pivot to data flow. PII enters an enrichment service, gets concatenated into a prompt, and hits an external LLM. The `leak` rule uses negation-as-failure: a flow is a leak if sensitive data reaches an external sink *and* no redactor sits on the path. With no `redacts` fact present, sanitized fails — and the leak is formally proved. Insert a `redacts(prompt_builder)` fact and the same goal becomes unprovable: the fix is verified by the absence of a proof.

```bash
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts 'flows(pii_store, enrichment_svc). flows(enrichment_svc, prompt_builder). flows(prompt_builder, external_llm). sensitive(pii_store). external(external_llm).'   --rules 'reaches_flow(?X, ?Y) :- flows(?X, ?Y). reaches_flow(?X, ?Z) :- flows(?X, ?Y), reaches_flow(?Y, ?Z). sanitized(?X, ?Y) :- sensitive(?X), external(?Y), reaches_flow(?X, ?M), redacts(?M), reaches_flow(?M, ?Y). leak(?X, ?Y) :- sensitive(?X), external(?Y), reaches_flow(?X, ?Y), ~sanitized(?X, ?Y).'   'leak(pii_store, external_llm)'
```

````output
## Proved: `leak(pii_store, external_llm)`

### Proof Tree

```
leak(pii_store, external_llm)  [rule: leak(?X, ?Y) :- sensitive(?X), external(?Y), reaches_flow(?X, ?Y), ~sanitized(?X, ?Y) .]
sensitive(pii_store)  [fact: inline]
external(external_llm)  [fact: inline]
reaches_flow(pii_store, external_llm)  [rule: reaches_flow(?X, ?Z) :- flows(?X, ?Y), reaches_flow(?Y, ?Z) .]
flows(pii_store, enrichment_svc)  [fact: inline]
reaches_flow(enrichment_svc, external_llm)  [rule: reaches_flow(?X, ?Z) :- flows(?X, ?Y), reaches_flow(?Y, ?Z) .]
flows(enrichment_svc, prompt_builder)  [fact: inline]
reaches_flow(prompt_builder, external_llm)  [rule: reaches_flow(?X, ?Y) :- flows(?X, ?Y) .]
flows(prompt_builder, external_llm)  [fact: inline]
```
````

Now the payoff. The FeedbackForce dependencies we extracted from a PRD in Demo 1 live in the SPARQL store. One query pulls the dependency graph; we layer a three-fact operational policy on top (which system is critical, which dep is external, which SLA applies); the reasoner proves the weak link. Graph state + policy overlay → formal fragility analysis. No ETL, no second system.

```bash
DEPS=$(curl -sf -X POST http://localhost:7878/query   -H 'Content-Type: application/sparql-query'   -H 'Accept: application/sparql-results+json'   --data 'SELECT ?from ?to WHERE {
    ?e a <https://collibra.com/context-engine/Edge> .
    ?e <https://collibra.com/context-engine/edgeType> "dependsOn" .
    ?e <https://collibra.com/context-engine/from> ?fromURI .
    ?e <https://collibra.com/context-engine/to> ?toURI .
    BIND(REPLACE(STR(?fromURI), "^.*/", "") AS ?from)
    BIND(REPLACE(STR(?toURI), "^.*/", "") AS ?to)
  }' | jq -r '.results.bindings[] | "depends_on(" + (.from.value | gsub("-"; "_")) + ", " + (.to.value | gsub("-"; "_")) + ")."' | tr '\n' ' ')
POLICY='critical(feedbackforce). external(nlp_engine). sla(nlp_engine, bronze).'
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts "$DEPS $POLICY"   --rules @demos/fixtures/reliability-rules.dl   'weak_link(feedbackforce)'
```

````output
## Proved: `weak_link(feedbackforce)`

### Proof Tree

```
weak_link(feedbackforce)  [rule: weak_link(?X) :- critical(?X), reaches(?X, ?Y), sla(?Y, bronze) .]
critical(feedbackforce)  [fact: inline]
reaches(feedbackforce, nlp_engine)  [rule: reaches(?X, ?Y) :- depends_on(?X, ?Y) .]
depends_on(feedbackforce, nlp_engine)  [fact: inline]
sla(nlp_engine, bronze)  [fact: inline]
```
````

Counterfactual reasoning. Propose an architectural fix — add a gold-SLA fallback for the bronze NLP provider — and define what resilience means. The graph never mutated; the fix exists only inside the proof request. The derivation shows every fact participating in the conclusion. Agents can stress-test 'what if we added this fallback?' before a single line of infra changes.

```bash
DEPS=$(curl -sf -X POST http://localhost:7878/query   -H 'Content-Type: application/sparql-query'   -H 'Accept: application/sparql-results+json'   --data 'SELECT ?from ?to WHERE {
    ?e a <https://collibra.com/context-engine/Edge> .
    ?e <https://collibra.com/context-engine/edgeType> "dependsOn" .
    ?e <https://collibra.com/context-engine/from> ?fromURI .
    ?e <https://collibra.com/context-engine/to> ?toURI .
    BIND(REPLACE(STR(?fromURI), "^.*/", "") AS ?from)
    BIND(REPLACE(STR(?toURI), "^.*/", "") AS ?to)
  }' | jq -r '.results.bindings[] | "depends_on(" + (.from.value | gsub("-"; "_")) + ", " + (.to.value | gsub("-"; "_")) + ")."' | tr '\n' ' ')
POLICY='critical(feedbackforce). external(nlp_engine). sla(nlp_engine, bronze). fallback(nlp_engine, anthropic_nlp). sla(anthropic_nlp, gold).'
printf 'server_url: http://localhost:9090\n' > /tmp/ce.yaml && CE_CONFIG=/tmp/ce.yaml bin/ce prove   --output markdown   --facts "$DEPS $POLICY"   --rules 'reaches(?X, ?Y) :- depends_on(?X, ?Y). reaches(?X, ?Z) :- depends_on(?X, ?Y), reaches(?Y, ?Z). resilient(?X) :- critical(?X), depends_on(?X, ?Y), sla(?Y, bronze), fallback(?Y, ?Z), sla(?Z, gold).'   'resilient(feedbackforce)'
```

````output
## Proved: `resilient(feedbackforce)`

### Proof Tree

```
resilient(feedbackforce)  [rule: resilient(?X) :- critical(?X), depends_on(?X, ?Y), sla(?Y, bronze), fallback(?Y, ?Z), sla(?Z, gold) .]
critical(feedbackforce)  [fact: inline]
depends_on(feedbackforce, nlp_engine)  [fact: inline]
sla(nlp_engine, bronze)  [fact: inline]
fallback(nlp_engine, anthropic_nlp)  [fact: inline]
sla(anthropic_nlp, gold)  [fact: inline]
```
````

Graph supplies facts. Rules encode operational policy. Proofs deliver certainty — and honest 'cannot prove' when certainty isn't available. Demo 1 turned docs into a graph. Demo 2 queried it five ways. Demo 3 reasons over it formally: blast-radius analysis, leak-path verification, counterfactual resilience checks. A context engine that AI platforms can trust, because trust is derivable.
