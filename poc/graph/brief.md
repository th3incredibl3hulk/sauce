# Context Engine PoC — Implementation Brief

## Purpose

Build a working proof-of-concept for a semantic context engine that serves enterprise knowledge to AI agents and humans. The engine maintains a knowledge graph of business concepts, their relationships, and their executable affordances. It exposes three endpoints — resolve, execute, publish — and returns responses in a SIREN-inspired hypermedia format that can be serialized into multiple media types from a single canonical information model.

The PoC proves three architectural claims:

1. **A graph's edges are its API's affordances.** Add an edge, gain an affordance. Remove one, lose one. No intermediate configuration layer.
2. **The information model is the product; serializations are projections.** The same canonical response renders as JSON+LD for programmatic clients, Markdown for LLM context injection, and (eventually) MCP tool calls for agent frameworks.
3. **Progressive disclosure via graph navigation.** An agent enters a concept, sees a small set of relevant actions and steering affordances, follows one, sees a deeper set shaped by the direction it chose. The agent controls depth by navigating, not by specifying upfront.

---

## System Architecture

A server exposing a REST API over HTTP. A CLI client that talks to it. Both humans and LLMs interact through the CLI. The server maintains the knowledge graph in-process and responds to requests by traversing the graph, computing affordances, and serializing responses.

The implementation should be a single-process system. No external databases, no message queues, no container orchestration. The graph lives in memory, seeded on startup, mutated via the publish endpoint, and (optionally) persisted to disk for restart durability. The emphasis is on the information model and affordance logic, not on infrastructure.

---

## Three Endpoints

### 1. Resolve

Accepts a concept identifier (slug or search query). Returns the concept's properties, links to related resources, a small set of relevant actions, and steering affordances ("next" directions the agent can explore).

The response shape adapts based on two inputs:

**Direction.** If the request targets a specific direction (a subresource of the concept), the response is shaped for that facet — different properties, different actions, different next links. Directions are derived from the concept's edges in the graph (see "Direction Computation" below).

**Consumer identity.** The request carries a consumer identifier (minimal: a token or header declaring "analyst" or "engineer"). The affordance set is filtered by identity — different consumers see different actions and different properties on the same concept. For the PoC, implement two consumer profiles with distinct affordance filters to demonstrate the principle.

Resolve is the primary entry point. An agent working with the engine spends most of its time in resolve, navigating from concept to concept, direction to direction, following the graph's shape.

**Search** is exposed as an action available on every resolve response (not as a separate endpoint). When invoked, it accepts structured query parameters (text query, optional filters by domain/type/status, limit) and returns a list of matching concepts, each with summary properties and a preview of available directions. Score (quality/relevance) factors into result ranking.

### 2. Execute

Accepts a concept identifier and an action name, plus the action's parameters. Returns an **execution plan** — a fully described specification of what would need to happen to fulfill this action against an external system. The engine does not invoke external systems. It assembles the plan from the graph's pointer edges and action definitions and returns it.

An execution plan contains: the target system identifier, connection/protocol details, the query or API call specification with parameters filled in, governance annotations (filters, masks, aggregation constraints that should be applied), and the expected response shape. The plan is complete enough that an external orchestrator (Edge, an agent framework, a human operator) could execute it without additional context from the engine.

Execute also returns: a link back to the originating concept, and static next links suggesting logical follow-up directions (the same steering affordances available on the concept, minus the direction the agent just came from).

### 3. Publish (name TBD — "publish," "write," "mutate," or "contribute" are all candidates)

Accepts mutations to the graph. Three operation types:

**Add node.** Create a new concept, domain, person, or policy node with properties.

**Add/remove edge.** Connect or disconnect two nodes with a typed, directed edge. Edges carry metadata including a `directionAffinity` field (the declared intent for which direction this edge should surface in) and any edge-specific properties. Adding an edge may cause a new direction to appear on the source concept; removing one may cause a direction to disappear.

**Add/remove action.** Create or delete a terminal action node attached to a concept. Actions are modeled as terminal nodes — they describe exit points from the graph (execution plans for external systems, export operations, workflow triggers). An action node carries: name, title, description, kind (query/navigate/export/mutate), target property (which concept attribute this action populates, if any), and a parameter schema.

Publish is the write surface. It is the only endpoint that mutates the graph. Resolve and execute are read-only.

---

## Information Model

### Canonical Response Shape

Every response from the resolve endpoint follows this structure:

```
{
  "@context":    string — URL or inline object providing semantic definitions
  "@id":         string — canonical URI of this concept
  "@type":       string — concept type (BusinessMetric, DataProduct, etc.)
  "direction":   string | null — which direction this response represents (null for canonical)

  "properties":  object — key-value pairs describing the concept's semantic content
  "links":       array  — navigational references to other addressable resources
  "actions":     array  — executable affordances (queries, navigations, exports)
}
```

### Properties

An open key-value object. The available keys depend on the concept type and the current direction. Core properties present on every concept in canonical (no-direction) view:

- `name` (string, required)
- `definition` (string, required)
- `qualifiedName` (string — domain-qualified path)
- `domain` (string — domain name)
- `owner` (string — owner name)
- `status` (string — Certified | Draft | Deprecated)
- `score` (number, 0–1 — composite quality/relevance score)
- `freshness` (ISO 8601 datetime — last data refresh)

Direction-specific properties are added when a direction is active. For example, a "segments" direction adds `availableDimensions` with dimension metadata. An "operational" direction adds `sourceSystem`, `pipeline`, `calculationSpec`. The set of direction-specific properties is not fixed — it's determined by what edges exist on the concept for that direction.

### Links

An array of objects, each with:

- `rel` (string, required — relationship type: "self", "domain", "related", "owner", "concept", etc.)
- `href` (string, required — URL of the target resource)
- `title` (string, optional — human/LLM-readable label)

Multiple links can share the same `rel` (e.g., multiple "related" links).

### Actions

An array of objects, each with:

- `name` (string, required — machine-readable identifier, unique within the response)
- `title` (string, required — human/LLM-readable description of what this action does)
- `kind` (string, required — "query" | "navigate" | "export" | "mutate")
- `target` (string | null — which concept property this action populates, if any)
- `fields` (array — parameter descriptions, each with name, type, options/constraints, default)

The `kind` field carries semantic meaning:
- `query`: safe, returns an execution plan for data retrieval. No side effects.
- `navigate`: safe, returns a new resolve response (a different direction or concept). No side effects.
- `export`: produces an artifact (document, file). May have audit side effects.
- `mutate`: changes state (creates a workflow, submits a change request). Confirm before invoking.

All action kinds can have fields. Navigation actions may be parameterless (a bare transition to a direction) or parameterized (pre-scoping the direction, e.g., navigating to segments with a specific dimension pre-selected). When a navigation action is called with parameters, the resulting resolve response should reflect those parameters — pre-filling downstream action defaults, scoping the direction-specific properties, and shaping the next links accordingly. The search action is always present and has fields for query, filters, and limit.

The distinction between `navigate` and `query` is purely about what comes back, not about whether the action accepts parameters:
- `navigate` returns a resolve response. The agent stays in the graph.
- `query` returns an execution plan. The agent is preparing to leave the graph.

### Execution Plan Shape (returned by the execute endpoint)

```
{
  "@context":    string
  "@type":       "ExecutionPlan"

  "properties":  object — concept reference, action name, filled parameters, timestamp
  "plan":        object — the execution specification:
    "targetSystem":    string — source system URI or identifier
    "protocol":        string — connection protocol (sql, rest-api, graphql, etc.)
    "specification":   string | object — the query/call with parameters filled in
    "governance":      array of strings — filters, masks, constraints to apply
    "expectedShape":   object — description of the expected response structure

  "links":       array — link back to concept, link to lineage
  "actions":     array — follow-up affordances (re-query with different params, export, etc.)
}
```

---

## Direction Computation

Directions are faceted views of a concept, computed from the concept's graph edges. They are not hardcoded categories.

Each edge type in the graph carries a `directionAffinity` property — a declared intent for which direction this edge should contribute to. When a concept is resolved, the engine:

1. Collects all edges from this concept.
2. Groups edges by their `directionAffinity`.
3. For each group that has at least one edge, generates a direction with:
   - A navigation action (name derived from the affinity, e.g., `explore_segments`)
   - The direction appears in the resolve response's action array with `kind: "navigate"`

When a direction is requested (e.g., `/concepts/X/segments`), the engine:

1. Collects edges with the matching `directionAffinity`.
2. Computes direction-specific properties from those edges (e.g., available dimensions from segment-dimension edges).
3. Computes direction-specific actions from terminal action nodes and pointer edges associated with those edges.
4. Computes next links from the *other* available directions (the ones the agent hasn't followed yet) plus any cross-concept links relevant to this direction.

**Runtime direction resolution** may differ from the declared `directionAffinity`. At resolve time, given the consumer's query context or the concept's current state, the engine may compute that an edge is more relevant to a different direction than its declared affinity suggests. The declared affinity is the default; runtime resolution is the override. This dual model (declared + computed) provides stability (edges usually appear where they're expected) with flexibility (the system can adapt when context warrants it).

The set of possible direction slugs is **open**. New edge types with new `directionAffinity` values create new directions automatically. No code change required to support a new direction — only a new edge type with a new affinity value.

---

## Consumer Identity and Affordance Filtering

For the PoC, implement two consumer profiles:

**"engineer"** — sees all properties including technical detail (calculationSpec, sourceSystem, pipeline). Sees all actions including operational ones (view schema, view pipeline, get raw query).

**"analyst"** — sees business-level properties (definition, status, score, freshness). Does not see technical properties. Sees analytical actions (get current value, get trend, explore segments) but not operational ones.

Identity is conveyed via a request header (e.g., `X-Consumer-Role: engineer`). The engine resolves the profile from this header and filters the response:

- Properties: some keys are suppressed for some profiles.
- Actions: some actions are omitted for some profiles. Additionally, action parameter options may differ (e.g., an analyst sees fewer granularity options than an engineer).
- Links: some links are omitted (e.g., analyst doesn't see lineage or schema links).

The filtering logic should be implemented as a separate, composable layer — not interleaved with the graph traversal or serialization logic. This keeps it replaceable when the full PROTECT model is implemented post-MVP.

---

## Serializations

Implement two serialization formats for the PoC:

### Canonical JSON+LD

The system-of-record format. Follows the response shapes described above. Content type: `application/json` or `application/ld+json`. The `@context` property maps field names to semantic definitions (can be a URL pointing to a vocabulary document or an inline context object for the PoC).

### Markdown

A token-efficient rendering for LLM context injection and human terminal display. The same information as the canonical format, rendered as structured Markdown:

- Concept name as H1, key metadata as a bold-delimited summary line
- Definition as body text
- Related concepts as a single line with dot-separated links
- Actions as H3-headed sections with parameter tables
- Navigation actions as short labeled entries marked *(navigation)*

The Markdown serialization is a **stateless transform** of the canonical response. Given the same canonical response, the Markdown serializer always produces the same output.

Format selection via `Accept` header or `?format=markdown` query parameter.

---

## Seed Data and Testing

Seed the graph on startup with data from the worked examples in the project knowledge. The core seed set includes:

- **Concepts:** Customer Churn Rate, Logo Churn Rate, Revenue Churn Rate, Net Revenue Retention, Monthly Recurring Revenue, Customer Lifetime Value
- **Domain:** Revenue Operations
- **People:** Jane Torres, Marcus Webb
- **Edges:** inter-concept relationships (related), concept-to-domain membership, concept-to-owner, segment dimension edges, time series edges, correlation edges — enough to generate multiple directions on Customer Churn Rate and fewer on the other concepts
- **Actions:** terminal action nodes for current-value queries, trend queries, segment breakdowns

Tests should verify:

1. Resolving a concept returns the expected canonical shape.
2. Resolving a concept at a direction returns direction-specific properties and actions.
3. Resolving with different consumer identities returns different affordance sets.
4. Search returns ranked results with direction previews, influenced by score.
5. Execute returns a well-formed execution plan.
6. Publish adds a node/edge/action and the change is reflected in subsequent resolve calls.
7. Markdown serialization of any canonical response is deterministic and well-formed.
8. Adding an edge with a new `directionAffinity` creates a new direction on the concept.
9. Removing all edges of a given affinity causes that direction to disappear.

Use the worked examples (Scenarios A through D from the project knowledge) as reference test cases.

---

## Out of Scope for PoC

- Actual execution against external data sources (execute returns plans, not results)
- MCP serialization (follow-on work)
- Full PROTECT policy engine (PoC has two-profile filtering only)
- Result-level contextual "next" links (static next links only)
- Workflow triggers or governance review workflows via publish
- Persistence beyond in-memory (optional: file-based persistence for restart durability)
- Authentication/authorization (consumer identity is a trusted header, not a verified token)
- The `@context` vocabulary document (the URL can be a placeholder; inline context for key fields is sufficient)

---

## Open Questions for Planning Session

1. **Publish endpoint naming.** "Publish," "write," "mutate," and "contribute" are candidates. "Publish" implies finality. "Contribute" implies review. "Write" is neutral. "Mutate" is technically precise. Preference?

2. **Runtime direction resolution logic.** The brief specifies that runtime can override declared `directionAffinity`, but doesn't define the override rules. For the PoC, should runtime resolution simply use the declared affinity (making it a future extension point), or should there be at least one example of runtime override to prove the concept?

3. **Score computation.** The brief says score factors into search relevance. Is score a static property on the concept node (set at creation, updated via publish), or computed from the concept's edges (more edges = richer concept = higher score)? Static is simpler. Computed demonstrates the "graph as quality signal" idea.

4. **Action parameter validation.** When an agent calls execute with parameters that don't match the action's field schema (wrong type, value outside enum), does the engine validate and reject, or pass through to the execution plan? Validate-and-reject is safer. Pass-through is simpler and defers validation to the executor.

5. **Direction slug derivation.** When a new `directionAffinity` value appears (e.g., "risk-analysis"), the direction slug in the URL is derived from it. Is the slug the affinity value itself (lowercased, hyphenated), or is there a mapping? Using the affinity value directly is simplest and avoids a lookup table.

