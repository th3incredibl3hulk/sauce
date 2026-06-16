

# Architecture

| | |
|---|---|
| **Project** | Collibra Enterprise AI Harness — control plane and per-tenant Brain |
| **Document** | `docs/architecture.md` |
| **Version** | 0.1.0 |
| **Status** | Draft — not yet authoritative. Pending review and ratification. |
| **Last updated** | 2026-04-24 |
| **Supersedes** | — |

> **Notice:** This document is a working draft. It has not been reviewed or ratified and is not binding on implementation. Once reviewed, the status line will be updated to **Authoritative**. Until then, treat its contents as proposals, not decisions.

## Changelog

| Version | Date | Author | Change |
|---|---|---|---|
| 0.1.0 | 2026-04-24 | CK | Initial draft consolidating the four prior research and architecture passes into a single forward-reading document. |

## Purpose

This document is intended to become the single source of truth for system structure. It reads forward: later sections assume earlier ones. When decisions change, update this file, increment the version, log the change in the changelog above, and add an ADR describing the change.

Versioning follows a pragmatic semver:
- **Major** (1.0.0, 2.0.0): a system redesign that invalidates prior implementation work.
- **Minor** (0.1.0, 0.2.0): a new commitment or a significant refinement to an existing one.
- **Patch** (0.1.1, 0.1.2): clarifications, typo fixes, formatting, non-substantive restructuring.

## 1. What this system is

The Enterprise AI Harness is a control plane for enterprise AI agents. It consists of two deployed systems:

- **The control plane** — a multi-tenant Rails application operated by Collibra. Holds metadata: tenants, users, roles, entitlements, Brain deployment registry, billing state, aggregated usage, audit index, operator console, and the UI shell that customer users interact with. Never stores customer source data or derived data about customer source data.
- **The Brain** — a per-tenant system that runs inside the customer's cloud account, inside the customer's VPC, backed by the customer's Postgres, object store, and KMS. Hosts the Semantic Pointer Graph, executes context resolution and proof derivation, exposes an MCP-compliant surface to customer agents, and serves data-bearing UI fragments directly to customer browsers. Customer data never leaves the customer's network boundary.

The customer runs one Brain per environment they want governed. Collibra runs one control plane. Brains are connected to the control plane by a gRPC-based dispatcher. Users interact with a UI that is served by the control plane but fetches data-bearing content directly from their Brain.

### 1.1 Primary design principles

1. **Data sovereignty is a topology property, not a feature.** Customer data — source or derived — lives in the customer's network and never transits Collibra infrastructure. Violations of this principle are contract breaches, not bugs.
2. **The Brain is a full peer, not a worker.** It is an authorization server, relying party, resource server, and audit sink that happens to be remotely administered. The control plane governs; the Brain enforces.
3. **The control plane is a governance system, not a runtime authority.** Its role is entitlement, policy distribution, billing, and operator tooling. It is not on the critical path for customer users accessing their own data.
4. **Brains are offline-tolerant.** If the control plane is unreachable, the Brain continues serving its customer. Degradation is graceful and specified (see §7).
5. **Files and signed artifacts are truth; indexes are derived.** This applies to the Context Engine (Git-backed markdown as source of truth, graph as index) and to policy distribution (signed bundles as source of truth, in-memory policy as index).
6. **Schemas are contracts.** Protobuf for dispatcher, OpenAPI-style specs for HTTP, OWL/SHACL for ontology. Contracts are checked in, versioned, and changes are reviewed.

### 1.2 Product shape (for orientation)

The Context Engine — the Brain's core — is a pointer graph. Its hypermedia API surface is SIREN-inspired with JSON-LD `@context`. The four strategic pillars map to implementation concerns as follows: **KNOW** is the graph (properties, discoverable via the catalog endpoint). **ACCESS** is actions (consumer-filtered affordances). **PROTECT** is affordance shaping — governance is expressed by presence or absence of affordances, not by a separate call. **IGNITE** is the harness itself: the control plane, the admin surfaces, and the operator tooling that turn the engine into something enterprises can run.

## 2. Deployment topology

### 2.1 Control plane

Runs in Collibra-managed infrastructure. Phase 0–2: single region (us-east-1), Kubernetes (EKS), Rails 8.1 application, Postgres 17, Redis, object storage. Multi-region deferred (see `deferred-decisions.md`).

Components:
- **Rails application** — admin UI, REST/JSON API, OAuth 2.1 provider for MCP clients that live in customer networks, token-mint endpoint for browser-direct Brain access, webhook endpoints for WorkOS and Stripe.
- **Dispatcher service** — gRPC server that Brains connect to. In Phase 0–2 this is colocated with the Brain (one Brain, one control plane, on the same machine, UDS transport). In production it will be a separate service — likely a Go or Rust process sharing the protobuf contract — with mTLS TCP transport. Phase-appropriate language and topology decisions are tracked in the deferred-decisions register.
- **Background job workers** — Sidekiq (if Redis is in the stack for other reasons) or GoodJob (if not). Decision deferred to Phase 1a.
- **Postgres** — control-plane metadata only. Row-level security enabled. Shared schema, `acts_as_tenant` for application scoping, RLS as defense-in-depth.

### 2.2 Brain

Runs inside the customer's cloud account. Phase 0: colocated with the control plane for development, as a separate process on the same machine, communicating over Unix domain sockets. Phase 2+: deployed via a Kubernetes Operator shipped as a Helm chart, reconciling a `CollibraBrain` CRD, with the customer's own KMS, Postgres, and object store.

Components (Phase 0 shape, will evolve):
- **Context Engine core** — Go CLI for PoC, Rust sidecar for Nemo-backed proof derivation, Oxigraph as the RDF store. The engine is the system of record for the pointer graph.
- **Brain API server** — HTTP server exposing the hypermedia catalog, MCP-compliant tool surface, and UI fragments served via Turbo Streams. Origin distinct from the control plane.
- **Brain local authorization server** — issues JWTs for MCP clients and service principals inside the customer network. Federates upstream to the customer's IdP for human consent.
- **Dispatcher client** — gRPC client that maintains a connection to the control plane's dispatcher. Sends telemetry and usage events; receives commands, policy bundle updates, and revocations.
- **Local Postgres** — Brain's operational store. Audit logs, usage WAL, pointer graph materializations.

### 2.3 The four-way call graph

The system has exactly four communication patterns. Getting these right matters more than almost anything else in the architecture.

1. **Browser → Control plane (HTTP/JSON).** UI shell, chrome, navigation, user/tenant admin, billing, entitlement management. Category-3 data only.
2. **Browser → Brain (HTTP/JSON + Turbo Streams).** All data-bearing UI content. Catalog browsing, lineage graphs, proof traces, query results, MCP tool traces. Authenticated with a short-lived token minted by the control plane and scoped to Brain resources. Category-1 and category-2 data flow here and nowhere else.
3. **Control plane → Brain (gRPC, via dispatcher).** Policy bundle pushes, entitlement updates, revocation lists, operator commands. Authenticated with scoped command tokens; logged to customer-owned audit storage.
4. **Brain → Control plane (gRPC, via dispatcher).** Telemetry, usage events, health signals, aggregated metrics. Brain initiates; control plane never makes direct inbound calls to the Brain outside the dispatcher channel.

**The control plane never proxies data-bearing content from the Brain.** This is enforced by CI lint (see §8.2).

## 3. Data classification

The sovereignty story depends on this taxonomy being explicit and enforced.

| Category | Definition | Examples | Where it lives | Who may see it |
|---|---|---|---|---|
| **1. Source data** | Raw customer data | Table rows, query results, file contents, documents | Customer network only | Customer-authenticated users, via browser-direct fetches from Brain |
| **2. Derived data** | Metadata and inferences about source data | Schemas, table/column names, lineage graphs, proof derivations, policy rule bodies, business glossary terms, asset descriptions | Customer network only | Customer-authenticated users, via browser-direct fetches from Brain |
| **3. Control-plane data** | Collibra-owned governance and operational state | Tenants, users, roles, entitlements, billing records, aggregated usage counters, Brain deployment registry, audit index | Collibra control plane | Collibra operators and authorized customer admins |

Aggregate metrics (asset counts, query volume, error rates) are category 3 **only when they cannot be inverted to reveal category-1 or category-2 content**. A count of tables in a tenant is fine. A list of table names is category 2 and stays in the Brain.

Category-2 data that must appear in control-plane UIs (for example, displaying dataset names in an entitlement picker) is handled by one of two patterns: (a) the Brain renders the UI fragment and the control plane embeds it, or (b) the customer explicitly opts in to syncing a minimal, declared subset to the control plane for that purpose. The default is (a).

## 4. Identity and trust

### 4.1 Principals

Every request is made on behalf of a principal. Principal types:

- **User** — a human, authenticated via password + MFA (Rodauth) or SSO (WorkOS, federating to the customer's IdP).
- **ApiKey** — a long-lived credential belonging to a user or service, issued by the control plane or Brain.
- **OAuthClient** — an MCP client or other programmatic consumer, issued credentials via OAuth 2.1 Dynamic Client Registration.
- **McpToolSession** — a short-lived session for an agent invoking MCP tools. Scoped tokens; never long-lived.
- **ServiceAccount** — internal Collibra services or customer-side workloads, authenticated via SPIFFE SVIDs or workload identity federation.

The application code uses `current_principal`, never `current_user`. Every principal carries a `tenant_id` (or a `staff` flag for Collibra-internal operators), roles, scopes, and an expiry.

### 4.2 Authentication

**Human users, control plane:**
- **Primary:** Rodauth + rodauth-rails for password, passkeys, TOTP, magic link, WebAuthn with Conditional UI.
- **Enterprise SSO:** WorkOS, one connection per tenant, SAML or OIDC federating to the customer's IdP. SCIM for provisioning. WorkOS Admin Portal for customer IT self-service.
- **Fallback SSO (regulated tenants that cannot use WorkOS):** `rodauth-omniauth` with `omniauth-saml` or `omniauth_openid_connect`. Stubbed in Phase 1b, wired if and when needed. Note that `ruby-saml`'s CVE history is the reason WorkOS is the default; any fallback use requires elevated security review.

**Human users, Brain:**
- SSO only, relying-party against the customer's IdP. No Brain-local password accounts. Session cookies are Brain-scoped and never shared with the control plane.

**Programmatic clients (MCP, API):**
- OAuth 2.1 via `rodauth-oauth`. Supports Dynamic Client Registration (RFC 7591), Authorization Server Metadata (RFC 8414), Pushed Authorization Requests (RFC 9126), Resource Indicators (RFC 8707), DPoP (RFC 9449), and mTLS sender-constrained tokens.
- The **control plane** runs an OAuth AS for clients that need control-plane-scoped tokens.
- Each **Brain** runs its own OAuth AS for clients that live inside the customer network and consume Brain resources. This avoids dragging every MCP tool invocation through Collibra.
- **Doorkeeper is explicitly not used.** It cannot meet the MCP 2025 spec without substantial custom code.

**Service-to-service (Brain ↔ control plane):**
- mTLS with SPIFFE SVIDs. In Phase 0 colocated development, a static mutual-auth setup is acceptable; SPIRE federation is Phase 2+ work.
- Scoped, short-lived command tokens issued by the control plane for every command sent to the Brain. Narrow audience, narrow scope, `reason` claim logged. Validated offline by the Brain against cached control-plane JWKS.

### 4.3 Authorization

**Phase 1–2: RBAC with `action_policy`.**
- `action_policy` replaces Pundit. Mandatory `authorize :principal, :tenant` context in every policy. Pre-checks, failure reasons, policy caching.
- Two-gate enforcement on every request:
  - Gate 1: OAuth scope check (microseconds, offline).
  - Gate 2: action_policy per-instance decision (milliseconds, against cached roles and resources).
- Both gates must pass. Neither overrides the other.

**Phase 3+: ReBAC with SpiceDB.**
- SpiceDB runs inside the Brain for data-plane authorization; decisions happen next to the data. The control plane is the source of truth for schema and replicates relationship tuples to each Brain.
- ZedTokens propagate through the command bus for write-then-read consistency.
- The migration path is isolated behind an `AuthzAdapter` interface from day one. Phase 1–2 uses `AuthzAdapter::Local` (action_policy); Phase 3+ swaps to `AuthzAdapter::SpiceDB`. Same method signatures on both sides.

**Policy distribution (all phases):**
- The control plane publishes signed policy bundles to each Brain on a pull schedule plus push-on-change via the dispatcher.
- Bundles contain role definitions, scope definitions, tenant config, and (Phase 3+) SpiceDB schema and relationship deltas.
- Phase 1–2 bundle format: signed JSON with roles→scopes→resources maps. Phase 3+: SpiceDB-native. Format migration is specified but not scheduled.
- Hard-fail TTL: if the Brain hasn't received a bundle refresh in 24 hours, it starts refusing privileged operations. Exact degradation curve defined in §7.

### 4.4 Trust bootstrap

Freshly-installed Brains must prove to the control plane that they are the legitimate Brain for their tenant.

1. Customer admin, authenticated in the control-plane UI, generates a one-time enrollment token (TTL 1 hour, single-use).
2. Customer pastes the enrollment token into the Brain operator's Helm values (or equivalent config).
3. Brain's first outbound call exchanges the enrollment token for a durable identity — a SPIFFE SVID in the future; in Phase 0 colocated development, a locally-issued X.509 cert.
4. Durable identity is persisted in the Brain's local secret store.
5. Enrollment token is invalidated server-side. Subsequent dispatcher connections authenticate with the durable identity.

**Recovery:** if the durable identity is compromised or lost, the customer admin revokes it in the control-plane UI and issues a new enrollment token. The Brain re-enrolls.

### 4.5 Threat model (one-page summary)

| Adversary | Can do | Cannot do | Controls |
|---|---|---|---|
| Collibra insider | Read control-plane DB | Read category-1 or category-2 data | Data topology; category-3 boundary enforced in code |
| Compromised control plane | Issue commands to Brain | Read customer data; bypass customer audit | Command tokens scoped and logged to customer audit; refusal list for privileged ops; customer kill switch |
| Customer insider (admin) | Reconfigure Brain; read audit | Cross-tenant access | Tenant-scoped admin; SCIM-driven role lifecycle; audit in customer's own store |
| Compromised Brain | Serve bad data to customer users | Affect other tenants | Tenant isolation is topological (separate deployments); detection via control-plane telemetry anomalies |
| Network adversary (MITM) | — | Intercept Brain ↔ control plane or browser ↔ Brain | mTLS everywhere; DPoP or mTLS-bound tokens; CORS locked to known origins |
| Supply chain (Collibra build) | Ship compromised Brain image | — | Signed artifacts (cosign), SBOM (CycloneDX), SLSA L3+ target, reproducible builds, transparency log |

The load-bearing property is: **a compromised control plane cannot read customer data**. Every design decision is checked against this invariant.

## 5. UI architecture (Option D)

The UI is hosted by the control plane. Data-bearing content is fetched browser-direct from the Brain. The control plane never proxies category-1 or category-2 data.

### 5.1 Division of responsibilities

**Control plane serves:**
- HTML shell, CSS, JS bundles (Stimulus controllers, Turbo, D3, Cytoscape.js, anime.js).
- Navigation, chrome, user session, tenant switcher.
- Admin UIs: user/role/entitlement management, billing, operator console, notifications inbox, SSO connection setup.
- Token-mint endpoint (`/api/brains/:id/mint_token`).
- OAuth provider endpoints for MCP clients that need control-plane tokens.

**Brain serves (browser-direct):**
- Catalog browsing, search, filtering.
- Lineage graph rendering (Cytoscape.js data + Turbo Stream wrappers).
- Proof derivation viewers.
- Query result tables.
- MCP tool trace viewers.
- Any Turbo Stream fragment that contains customer data.

### 5.2 Cross-origin mechanics

- Control plane origin: `app.collibra.com` (or customer's custom domain, future).
- Brain origin: customer-published, e.g. `brain.acme.internal` or a PrivateLink endpoint.
- Browser-to-Brain calls carry the control-plane-minted token in `Authorization: Bearer ...`, never in cookies.
- Brain CORS is configured per tenant to accept exactly the control-plane origin.
- CSP on the control plane locks `connect-src` to the authenticated customer's Brain endpoint for the current session.
- Turbo Frames with cross-origin `src` work natively; the Brain returns `Content-Type: text/vnd.turbo-stream.html` and Turbo processes it.

### 5.3 Frontend stack

- **Hotwire:** Turbo 8+ with morphing page refreshes (`turbo_refreshes_with method: :morph, scroll: :preserve`). Stimulus 3.2. Idiomorph preserves D3 state across navigation.
- **Components:** Phlex 2.4 for views (pure Ruby, compiled, XSS-safe). Lookbook v2 for a component gallery.
- **Styling:** Tailwind v4.2 (Oxide).
- **Visualization:** D3.js for bespoke charts (time series, custom layouts) and for anything chart-like. **Cytoscape.js for interactive lineage and agent graphs** up to ~10k nodes. Sigma.js + graphology when we exceed that ceiling.
- **Animations:** anime.js v4. GSAP as the fallback if anime.js proves thin.
- **D3 lifecycle discipline:** every Stimulus controller that wires D3 uses a single `AbortController` signal for all listeners and tears down simulations, zoom behaviors, and RAF loops in `disconnect()`. D3-controlled elements are wrapped in `data-turbo-permanent` with stable IDs.
- **When to break out of Hotwire:** only for real-time collaborative cursors, offline-first interactions, or Notion/Figma-class client state. Integration via Turbo Mount when needed.

### 5.4 Testing

- **RSpec** for unit and integration. Existing Bird scaffolding standardized on RSpec; team familiarity outweighed Rails-omakase argument.
- **Cuprite** for system tests (CDP-direct, no Selenium). `js_errors: true` so JS errors fail tests.
- **Factory Bot** for test data.
- **Request specs** for Turbo Streams using `Turbo::Broadcastable::TestHelper` and the `text/vnd.turbo-stream.html` Accept header.

## 6. Multi-tenancy

### 6.1 Control plane (multi-tenant)

- **Shared schema**, `acts_as_tenant` for application-level scoping.
- **Postgres row-level security** enabled on all tenant-scoped tables as defense-in-depth.
- App DB role is non-superuser, non-`BYPASSRLS`. A separate `BYPASSRLS` role exists for migrations, operator console, and data-warehouse extracts only.
- `SET LOCAL app.tenant_id` in a per-request middleware immediately after tenant resolution.
- RLS policies: `USING (tenant_id = current_setting('app.tenant_id')::bigint)`.
- Views created with `security_invoker=true` (PG15+).
- `ActsAsTenant.configure { require_tenant = true }` in production and test.
- **Current** (`ActiveSupport::CurrentAttributes`) holds request-scoped tenant and principal. Reset in `ApplicationController#before_action` with `resets { ActsAsTenant.current_tenant = nil }`.
- **Job workers** propagate tenant and principal via `Sidekiq::CurrentAttributes.persist("Current")` (Sidekiq) or a custom `around_enqueue`/`around_perform` middleware (GoodJob / Solid Queue).
- **CI static analysis** flags `.unscoped`, raw `connection.execute`, and `find_by_sql` outside an allow-listed admin/report namespace.
- **Cross-tenant canary tests** run the suite with `ActsAsTenant.current_tenant = other_tenant` and assert zero leaks.

### 6.2 Escape hatch: dedicated cluster per regulated tenant

- Top-tier regulated tenants optionally get a dedicated Postgres cluster via Rails' `connects_to shards:` and a `shard_resolver` keyed on `Tenant#shard`.
- Same app code, same `Current.tenant`, different connection. This is the AWS SaaS "bridge model."
- Triggered by contractual data-residency requirements or regulated-industry procurement. Tracked in `deferred-decisions.md`.

### 6.3 Brain (single-tenant by topology)

Each Brain is a single-tenant deployment. Multi-tenancy concerns do not apply inside a Brain; the tenant is the deployment. This simplifies the Brain's data model significantly and is a direct benefit of the BYOC topology.

## 7. Offline mode and graceful degradation

When the control plane is unreachable, the Brain continues serving its customer. The degradation curve is specified:

| Time since last control-plane contact | Brain behavior |
|---|---|
| 0–60 seconds | Fully operational. Revocation list may be up to 60s stale; this is the documented and contracted window. |
| 60s–24 hours | Fully operational for all customer-facing reads and writes. Telemetry and usage events queue locally in Brain-side Postgres WAL. Command queue from control plane pauses. |
| 24 hours | **Hard-fail TTL on policy bundles.** New privileged operations (admin config changes, policy edits, role grants) are refused with "control plane unreachable" errors. Existing sessions continue. Reads, queries, catalog browsing, and already-authorized operations continue. |
| 72 hours | New MCP client sessions refused. Existing sessions continue until their token expiry (typically 15 minutes). Customer admin is alerted via Brain-local UI. |
| 7 days | Brain enters read-only mode. All writes refused. Audit logs continue. |

The Brain never calls the control plane synchronously to answer a request. All control-plane state the Brain needs is cached locally: JWKS for token verification, policy bundles for authorization, revocation lists for enforcement. The only exception is the token-mint endpoint, which the **browser** calls — and when the control plane is down, the browser's token refresh fails, which is the intended behavior (new browser sessions can't start; existing ones continue with their current token).

The specific degradation thresholds are deliberate and should be contractually committed. Customers need to know "what happens if Collibra has a bad afternoon."

## 8. Non-goals (explicit)

Decisions already rejected. Do not introduce these in implementation without ADR justification.

- **Doorkeeper** for OAuth. Cannot meet MCP 2025 spec.
- **Devise** for new user auth. Maintenance velocity insufficient.
- **ruby-saml** / `omniauth-saml` as the default SSO path. Five critical CVEs in 14 months.
- **Pundit** for new authorization policies. `action_policy` is the choice.
- **apartment / ros-apartment** gem. Acknowledged concurrency issues; wrong model for this scale.
- **Schema-per-tenant** multi-tenancy. Operational cost outweighs isolation benefit.
- **Kamal** for production deployment of the control plane. Missing K8s features required for enterprise SaaS.
- **Control-plane proxying of data-bearing content.** The sovereignty story depends on this. Enforced in CI.
- **Sidekiq** vs GoodJob deferred; explicit non-goal to re-litigate that decision before Phase 1a.
- **ReBAC in Phase 1–2.** RBAC via action_policy is sufficient. SpiceDB is the target, not the start.
- **Event sourcing the whole app.** Scoped to the Context Engine's pointer graph and (Phase 3+) policy/lineage domains.
- **Ractors** as a production architecture element. Still experimental in Ruby 4.0.
- **gRPC-Web** for browser traffic. Browsers talk REST/JSON to the Brain.
- **NATS JetStream** or **Temporal** for the dispatcher. gRPC is the choice. See §1.1 re hiring and operational literacy.
- **Trusting anything from the control plane by default** in the Brain. Every command authenticates, every command is scoped, every command is logged to customer-owned audit storage.
- **Storing customer category-1 or category-2 data in the control plane.** Ever.

## 9. Dispatcher (brief)

The dispatcher is the gRPC channel between the control plane and each Brain. Detailed protobuf specification is deferred to `docs/interfaces/dispatcher.proto`; this section sets the shape.

- **Transport:** gRPC.
  - Phase 0 (colocated): Unix domain sockets.
  - Phase 2+ (distributed): mTLS over TCP. SPIFFE SVIDs for identity.
- **Services (initial):**
  - `Dispatcher` — control plane → Brain: policy bundle push, config update, revocation, operator command.
  - `Reporter` — Brain → control plane: telemetry, usage events, health signals.
  - `Health` — standard gRPC health protocol.
- **Framing:** protobuf. Schema is checked into `docs/interfaces/dispatcher.proto` and versioned.
- **Semantics:**
  - Commands: at-least-once delivery, idempotency keys, explicit ACK.
  - Usage events: at-least-once, idempotency keys, WAL-backed on the Brain side for durability across outages.
  - Telemetry: best-effort, sampled.
- **Ruby integration:** `grpc` and `google-protobuf` gems on the Rails side. If Ruby server throughput becomes a bottleneck, the dispatcher is extracted to a Go service sharing the same protobuf contract. This is a tracked deferred decision.

## 10. Component inventory

| Component | Stack | Where it runs | Phase introduced |
|---|---|---|---|
| Rails control plane | Ruby 3.4 / Rails 8.1 / Phlex / Hotwire / Tailwind | Collibra K8s | 0 |
| Control plane Postgres | Postgres 17 | Collibra K8s | 0 |
| Control plane Redis | Redis / Valkey | Collibra K8s | 0 (only if Sidekiq chosen) |
| Dispatcher (gRPC) | In-Rails initially; Go extraction on the roadmap | Colocated with Rails (Phase 0–2), separate service (Phase 3+) | 2a |
| Brain Context Engine | Go CLI + Rust sidecar (Nemo/Oxigraph) | Customer cloud | 0 (colocated), 2+ (distributed) |
| Brain API server | TBD — Ruby or Go, sharing protobuf contract | Customer cloud | 0 |
| Brain Postgres | Postgres 17 | Customer cloud | 0 |
| Brain OAuth AS | `rodauth-oauth` equivalent | Customer cloud | 2+ |
| WorkOS | SaaS | — | 1b |
| Stripe | SaaS | — | 3 |
| Postmark | SaaS | — | 3 |
| SpiceDB | Go service | Customer cloud (Brain-side) | 3+ |
| SPIRE | CNCF | Collibra + customer clouds | 2+ |

## 11. What we have not decided

All open decisions and phase-triggered work items live in `deferred-decisions.md`. The architecture above is stable and implementation-ready for Phase 0–2. Phase 3+ decisions are tracked but not committed. When a deferred decision becomes active, promote it into this document with an ADR describing the choice.

## 12. References

- `stack.md` — the specific libraries, versions, and one-line rationales.
- `deferred-decisions.md` — the open-decisions register with triggers and defaults.
- `interfaces/dispatcher.proto` — the Brain ↔ control plane contract (to be written).
- `interfaces/rest.md` — the control plane's HTTP surface (to be written).
- `phases/phase-*.md` — per-slice implementation specs (to be written).
- `adr/` — architecture decision records for deviations and refinements (empty at start).
