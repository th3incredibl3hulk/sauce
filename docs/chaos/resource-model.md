# ============================================================================
# CONTEXT ENGINE — RESOURCE MODEL
#
# What's addressable, what's embedded, what's linked, and why.
# Derived from the v3 worked examples and canonical information model.
# ============================================================================


# ============================================================================
# RESOURCE TYPES
# ============================================================================
#
# Three categories:
#
#   GRAPH NODES — first-class entities in the pointer graph. They exist
#   independently, have stable identities, and are the primary units of
#   navigation, governance, and affordance attachment.
#
#   PROJECTIONS — views of a graph node through a specific facet. They
#   don't exist independently; they're computed from the node's edges.
#   They're addressable (stable URLs) but not storable — you can't
#   create a projection, only follow one that the graph offers you.
#
#   EXECUTION ARTIFACTS — ephemeral results produced by running an
#   action. They may be addressable (for export, sharing, audit) but
#   they're derived, not authored.
#
# ============================================================================


# ──────────────────────────────────────────────────────
# GRAPH NODES
# ──────────────────────────────────────────────────────

Concept:
  description: >
    A business term, metric, data product, dataset, policy, or any
    semantic entity in the knowledge graph. The fundamental unit of
    the pointer graph. Carries properties (semantic content), pointers
    (executable retrieval instructions on specific attributes), and
    edges to other concepts, domains, people, and policies.
  path: /concepts/{slug}
  examples:
    - /concepts/customer-churn-rate
    - /concepts/net-revenue-retention
    - /concepts/customer-master-data-product
  identity: Slug derived from qualified name. Immutable once assigned.
  contains:
    - properties (embedded, always present)
    - actions (embedded, graph-derived, consumer-filtered)
    - links to related resources (embedded as hrefs)
  notes: >
    The canonical URL (/concepts/{slug}) returns the "discovery"
    view: definition, key metadata, the most universally useful
    action (typically get-current-value), and the full set of
    available directions as navigation actions. This is the
    default entry point for any concept.

Domain:
  description: >
    A grouping of related concepts. Organizational, not structural —
    a concept belongs to one domain, but domains don't constrain
    the graph's edge topology. A concept in Revenue Operations can
    have edges to concepts in Customer Success.
  path: /domains/{slug}
  examples:
    - /domains/revenue-operations
    - /domains/customer-success
    - /domains/data-platform
  identity: Slug derived from domain name.
  contains:
    - properties (name, description, owner)
    - links to member concepts
    - summary statistics (concept count, certified count, quality distribution)
    - actions (search within this domain)

Person:
  description: >
    An owner, steward, or responsible party. Referenced from concepts,
    domains, and policies. Thin resource — enough to identify and
    contact, not a full HR profile.
  path: /people/{slug}
  examples:
    - /people/jane-torres
    - /people/marcus-webb
  identity: Slug derived from name or employee ID.
  contains:
    - properties (name, title, team, contact)
    - links to owned/stewarded concepts
  notes: >
    People are linkable but may not be navigable in all deployments.
    In some configurations, /people/{slug} returns a stub with name
    and role only. The resource exists for linking, not for browsing.

Policy:
  description: >
    A governance rule, data classification, retention requirement,
    or compliance control. Referenced from concepts and domains.
    Policies constrain the affordance filtering logic but are also
    browsable resources in their own right.
  path: /policies/{slug}
  examples:
    - /policies/pii-masking-rule
    - /policies/sox-revenue-recognition
    - /policies/data-retention-7yr
  identity: Slug derived from policy name.
  contains:
    - properties (name, description, type, enforcement level)
    - links to affected concepts
    - links to owning governance body


# ──────────────────────────────────────────────────────
# PROJECTIONS (computed views of a concept)
# ──────────────────────────────────────────────────────

Direction:
  description: >
    A faceted view of a concept, computed from the concept's graph
    edges. Not independently storable — it exists because the concept
    has specific types of edges (segment dimensions, correlation data,
    pipeline metadata, governance relationships, etc.).

    A direction returns the same concept identity (@id points to the
    parent concept) but with different properties, actions, and
    navigation shaped for that facet.

    Available directions are DISCOVERED, not configured. If a concept
    gains a new type of edge (e.g., someone connects engagement data),
    a new direction becomes available automatically. If an edge is
    removed, the direction disappears.

  path: /concepts/{slug}/{direction}
  examples:
    - /concepts/customer-churn-rate/segments
    - /concepts/customer-churn-rate/trend
    - /concepts/customer-churn-rate/drivers
    - /concepts/customer-churn-rate/operational
    - /concepts/customer-churn-rate/governance
  identity: >
    Direction slug is derived from the edge type(s) it projects.
    The mapping from edge types to direction slugs is a convention
    layer, not a taxonomy:
      - has_segment_dimension edges → /segments
      - has_time_series edges → /trend
      - has_correlation edges → /drivers
      - has_pipeline, has_schema, has_quality_rule edges → /operational
      - has_policy, has_certification, has_classification edges → /governance
  contains:
    - properties (subset of concept properties + direction-specific context)
    - actions (only those relevant to this direction)
    - links back to concept canonical URL + to other available directions
  notes: >
    Directions are cacheable at their URL, but cache lifetime is
    short — graph mutations can add or remove edges that change what
    a direction contains. Cache-Control: max-age=60 or similar.

    A GET to a direction URL that no longer exists (because the
    underlying edges were removed) returns 404 with a link back
    to the concept canonical URL.

    Directions can accept query parameters for filtering within the
    direction: /concepts/customer-churn-rate/trend?filter=plan_tier:free
    The filter doesn't change the direction; it scopes the actions
    and context within it.


# ──────────────────────────────────────────────────────
# EXECUTION ARTIFACTS
# ──────────────────────────────────────────────────────

GovernedResult:
  description: >
    The result of executing a query action against a source system
    via Edge. Contains the data, provenance (what was queried, where,
    how long it took, what governance was applied), and contextual
    actions for follow-up.

    Results are ephemeral by default — they exist for the duration
    of the agent session. Optionally addressable if the agent
    requests persistence (for sharing, export, or audit).

  path: /results/{result-id}  # only if persisted
  ephemerality: >
    By default, a result is returned inline in the action response
    and not stored. If the agent calls the "export-result" action
    or if audit policy requires it, the result is persisted at a
    stable URL. The result-id is a content-addressed hash of the
    query parameters + execution timestamp.
  contains:
    - properties (concept reference, action executed, parameters, timestamp)
    - provenance (source, connector, execution time, governance applied)
    - data (the actual result set)
    - actions (re-query with different params, export, drill-down)
    - links (back to concept, to lineage, to related concepts)
  notes: >
    The result's actions and links are CONTEXTUAL — computed from
    the result data and the graph, not static. If the result shows
    an outlier in one segment, the "next" actions may suggest
    drilling into that segment specifically.


# ============================================================================
# URL STRUCTURE
# ============================================================================
#
# The URL tree reflects the resource hierarchy:
#
# /
# ├── /domains
# │   └── /domains/{slug}
# │
# ├── /concepts
# │   └── /concepts/{slug}                  ← canonical (discovery view)
# │       ├── /concepts/{slug}/segments     ← direction (graph-derived)
# │       ├── /concepts/{slug}/trend        ← direction
# │       ├── /concepts/{slug}/drivers      ← direction
# │       ├── /concepts/{slug}/operational  ← direction
# │       ├── /concepts/{slug}/governance   ← direction
# │       └── /concepts/{slug}/lineage      ← direction
# │
# ├── /execute
# │   └── /execute/{concept-slug}/{action}  ← action execution endpoint
# │       Examples:
# │       ├── /execute/customer-churn-rate/current
# │       ├── /execute/customer-churn-rate/trend
# │       ├── /execute/customer-churn-rate/segment
# │       └── /execute/customer-churn-rate/segment-compare
# │
# ├── /results
# │   └── /results/{result-id}              ← persisted execution artifact
# │
# ├── /people
# │   └── /people/{slug}
# │
# ├── /policies
# │   └── /policies/{slug}
# │
# └── /search                               ← exposed as an action, not a page
#
#
# DESIGN DECISIONS:
#
# 1. /execute is a separate subtree from /concepts.
#    Actions are described on concept responses, but execution happens
#    in a separate namespace. This separates the "describe" concern
#    (what can you do?) from the "execute" concern (do it). The
#    /execute namespace can have different caching, rate limiting,
#    authentication, and audit rules than /concepts.
#
# 2. Directions are subresources of concepts, not query parameters.
#    /concepts/X/segments is more cacheable and more bookmarkable than
#    /concepts/X?direction=segments. It's also more natural as an href
#    in a navigation action. The direction slug is part of the URL
#    space, not a filter on a single resource.
#
# 3. /search has no child resources.
#    Search is stateless — it doesn't create or address anything. It
#    returns a result set with concept summaries and direction previews.
#    The agent uses those to navigate into the concept graph. Search
#    is a tool (exposed as an action on every response), not a resource.
#
# 4. Filters within directions use query parameters.
#    /concepts/X/trend?filter=plan_tier:free is a filtered view of the
#    trend direction. The direction (trend) is structural — derived from
#    graph edges. The filter (plan_tier:free) is a runtime constraint on
#    the actions within that direction. Structural = URL path.
#    Runtime = query parameter.
#
# ============================================================================


# ============================================================================
# RELATIONSHIP MAP
# ============================================================================
#
# Concept ──belongs_to──→ Domain
# Concept ──owned_by────→ Person
# Concept ──stewarded_by→ Person
# Concept ──related_to──→ Concept        (symmetric, navigational)
# Concept ──governed_by─→ Policy
# Concept ──has_pointer──→ Pointer*       (internal, not addressable)
# Concept ──has_segment_dimension──→ SegmentDimension*
# Concept ──has_time_series──→ TimeSeriesConfig*
# Concept ──has_correlation──→ CorrelationSource*
# Concept ──has_pipeline──→ PipelineRef*
# Concept ──has_schema──→ SchemaRef*
# Concept ──has_quality_rule──→ QualityRule*
# Concept ──has_certification──→ CertificationRecord*
#
# Domain  ──contains────→ Concept
# Domain  ──owned_by────→ Person
#
# Policy  ──applies_to──→ Concept
#
# * = internal graph edges that generate directions and actions.
#     Not independently addressable. They exist in the graph but
#     surface only through the direction/action mechanism.
#
# The edges marked * are the pointer graph's executable retrieval
# instructions. has_pointer("currentValue", snowflake://...) is
# the graph edge that becomes the "get-current-value" action on the
# concept response. has_segment_dimension("plan_tier", ...) is
# the edge that makes /concepts/X/segments exist as a direction
# and populates the segmentBy enum on the segment action.
#
# This is the core architectural claim: the graph's edges ARE the
# API's affordances. Add an edge, gain an affordance. Remove an
# edge, lose one. No intermediate configuration layer.
#
# ============================================================================


# ============================================================================
# WHAT'S EMBEDDED vs LINKED vs ADDRESSABLE
# ============================================================================
#
# EMBEDDED (always present in the parent response):
#   - Concept properties (definition, status, freshness, score)
#   - Action descriptions (name, kind, target, fields)
#   - Direction-specific context (available dimensions, segment coverage)
#   - Result data and provenance
#
# LINKED (present as hrefs, resolved on follow):
#   - Related concepts
#   - Domain membership
#   - Owner/steward references
#   - Policy references
#   - Lineage
#   - Available directions (as navigation actions)
#
# ADDRESSABLE BUT NOT EMBEDDED OR LINKED BY DEFAULT:
#   - Persisted results (/results/{id}) — only created on demand
#   - Quality rules, schema details — reachable via /operational direction
#   - Certification records — reachable via /governance direction
#   - Access logs — reachable via /governance direction
#
# The principle: embed what the consumer needs to DECIDE.
# Link what the consumer needs to EXPLORE.
# Address what the consumer needs to REFERENCE.
#
# ============================================================================