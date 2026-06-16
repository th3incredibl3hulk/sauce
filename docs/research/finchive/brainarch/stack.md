

# Stack

| | |
|---|---|
| **Project** | Collibra Enterprise AI Harness — control plane |
| **Document** | `docs/stack.md` |
| **Version** | 0.1.0 |
| **Status** | Draft — not yet authoritative. Pending review and ratification. |
| **Last updated** | 2026-04-24 |
| **Scope** | Rails control plane only. Brain stack tracked separately. |
| **Supersedes** | — |

> **Notice:** This document is a working draft. It has not been reviewed or ratified and is not binding on implementation. Once reviewed, the status line will be updated to **Authoritative**. Library choices here are proposed defaults; substitutions require an ADR.

## Changelog

| Version | Date | Author | Change |
|---|---|---|---|
| 0.1.0 | 2026-04-24 | CK | Initial draft. Captures the specific library, version, and service choices implied by `architecture.md` v0.1.0. |

## Purpose

Specific library choices for the Rails control plane. One line of rationale per item. When a choice changes, update this file, increment the version, log the change above, and write an ADR.

Versioning follows the same semver convention as `architecture.md`:
- **Major**: a stack-wide change (e.g., switching framework, dropping a principal library).
- **Minor**: adding, removing, or swapping a specific library or service.
- **Patch**: version bumps, clarifications, typo fixes.

## Runtime

| Component | Choice | Version | Rationale |
|---|---|---|---|
| Language | Ruby | 3.4.x | YJIT on by default; stable; Ruby 4.0.0 (Dec 2025) is too new for enterprise. |
| Framework | Rails | 8.1.x | Current major. Solid trio, Hotwire, Propshaft, built-in auth generator (not used). |
| App server | Puma | latest stable | Default. No reason to deviate. |

## Core gems (production)

| Gem | Rationale |
|---|---|
| `rodauth` + `rodauth-rails` | User authentication. Enterprise-grade defaults: lockout, session expiration, passkeys/WebAuthn, TOTP, magic link, HIBP breach check (`rodauth-pwned`). Not Devise. |
| `rodauth-oauth` | OAuth 2.1 / OIDC provider for MCP clients. Ships DCR (RFC 7591), AS metadata (RFC 8414), PAR (RFC 9126), Resource Indicators (RFC 8707), DPoP (RFC 9449) natively. Not Doorkeeper. |
| `rodauth-omniauth` | For fallback SSO path when WorkOS is unavailable. Stubbed in Phase 1b. |
| `action_policy` | Authorization. Mandatory `authorize :principal, :tenant` context. Not Pundit. |
| `acts_as_tenant` | Application-level tenant scoping. Paired with Postgres RLS for defense-in-depth. Not apartment. |
| `phlex` | Pure-Ruby view components. Compiled, XSS-safe by construction, faster than ViewComponent. |
| `phlex-rails` | Rails integration for Phlex. |
| `lookbook` | Component gallery, v2. |
| `tailwindcss-rails` | Tailwind v4 integration via the Ruby gem. No Node in production. |
| `importmap-rails` | JS without bundling for most dependencies. Node in production avoided. |
| `propshaft` | Asset pipeline (Rails 8 default). Not Sprockets. |
| `turbo-rails` | Turbo 8+ with morphing. Idiomorph preserves D3 state. |
| `stimulus-rails` | Stimulus 3.2. |
| `strong_migrations` | CI-enforced safe migrations. Ankane's standard. |
| `pay` | Billing wrapper over Stripe. Attaches `Billable` to `Tenant`, not `User`. |
| `stripe` | Direct Stripe client for Meter Events API. Pay gem doesn't cover the new metered-billing shape. |
| `noticed` (v2) | Unified notifications: database, email, ActionCable, Slack, webhooks. |
| `postmark-rails` | Transactional email. Not SendGrid. |
| `mjml-rails` | Git-reviewable responsive email templates. |
| `paper_trail` | Primary audit trail. Auditor-legible; pairs with trigger-based backstop. |
| `logidze` | Postgres-trigger audit backstop for regulated tenants. Catches non-ActiveRecord writes. |
| `lockbox` + `blind_index` | PII encryption with searchable blind indexes. Envelope encryption with KMS. Preferred over AR deterministic encryption for anything rotatable. |
| `kms_encrypted` | AWS KMS integration for envelope encryption. |
| `searchkick` | OpenSearch-backed search. Active maintenance, OpenSearch 2/3 support. |
| `pg_search` | Postgres full-text search for admin-internal surfaces. |
| `ransack` | Filtering for admin screens only. Never exposed to untrusted input. Mandatory allowlist of `ransackable_*`. |
| `rails_event_store` | Event sourcing for bounded contexts (lineage, policy). Not for the whole app. |
| `grpc` + `google-protobuf` | Dispatcher gRPC client/server in Ruby for Phase 0–2. Go extraction tracked as deferred decision. |
| `workos` | WorkOS Ruby SDK for SSO and SCIM. Active (v5+), supported. |
| `authzed-rb` | SpiceDB client. Phase 3+; listed here so the migration path is visible. |
| `oj` | Fast JSON. Default in production. |
| `bootsnap` | Boot-time optimization. |

## Background jobs

Decision deferred to Phase 1a start. Both options documented here; choose one before Phase 1a closes.

| Option | When it wins |
|---|---|
| **Sidekiq Enterprise** (`sidekiq` + Sidekiq Enterprise license) | If Redis is already required for other reasons (rate limiters, Solid Cable not chosen). Batches out of the box. `Sidekiq::CurrentAttributes.persist("Current")` for tenant propagation in one line. |
| **GoodJob** (`good_job`) | If Redis is avoidable. Postgres LISTEN/NOTIFY, advisory locks, richer feature set than Solid Queue. Custom `around_enqueue`/`around_perform` for tenant propagation (~20 LOC). |

**Solid Queue is explicitly not the Phase 1 choice** — no Batches, no CurrentAttributes middleware, polling-based dispatch. Revisit once Basecamp's sharding work lands in production (tracked in deferred decisions).

## Caching

| Layer | Choice | Rationale |
|---|---|---|
| Fragment cache | Solid Cache | Postgres-backed, no Redis required for cache. Encrypt at rest (`encrypt: true`). |
| Rate limiters, distributed locks | Redis / Valkey | Only if already required by job queue; otherwise use Postgres advisory locks. |
| Memcached | **Not used.** | No new system should deploy Memcached. |

## WebSockets

| Layer | Phase 0–2 | Phase 3+ |
|---|---|---|
| ActionCable backing store | Solid Cable | AnyCable Pro (Go server) when concurrent subscribers exceed ~500/channel or LLM token streaming lands. |

## Data layer

| Component | Choice | Version | Rationale |
|---|---|---|---|
| Primary DB | Postgres | 17+ | `pg_stat_io`, `pg_createsubscriber`, MERGE with RETURNING, `JSON_TABLE`. PG18 when available. |
| Multi-DB / sharding | Rails native (`connects_to shards:`) | — | For regulated-tenant escape hatch. |
| Search | OpenSearch (via `searchkick`) | 2.x/3.x | Not Elasticsearch (licensing), not Meilisearch/Typesense (single-node ceiling). |

## Frontend

| Component | Choice | Version | Rationale |
|---|---|---|---|
| Reactive layer | Turbo | 8.x | Morphing page refreshes preserve D3 state. |
| Controllers | Stimulus | 3.2 | Standard. |
| View components | Phlex | 2.4+ | Pure Ruby, XSS-safe, faster than ViewComponent. |
| Component gallery | Lookbook | 2.x | Non-dev-accessible design system viewer. |
| CSS | Tailwind CSS | 4.2+ | Oxide engine. |
| JS module loading | importmap | — | No bundler in production for first-party code. |
| JS bundling (when needed) | esbuild via `jsbundling-rails` | — | Escape hatch only. |
| Data visualization | D3.js | 7.x | Bespoke charts and custom layouts. |
| Graph visualization | Cytoscape.js | 3.x | Interactive graphs up to ~10k nodes. Default for lineage and agent graphs. |
| Large graph visualization | Sigma.js + graphology | latest | When >10k nodes. Phase 3+. |
| Animation | anime.js | v4 | Stimulus-integrated, disconnect-safe. |
| Animation fallback | GSAP | latest | Now fully free post-Webflow acquisition. Use if anime.js proves thin. |

## Testing

| Layer | Choice | Rationale |
|---|---|---|
| Test framework | RSpec | Existing Bird scaffolding standardized on RSpec; team familiarity outweighed Rails-omakase argument. |
| Factories | Factory Bot | Standard. |
| System tests | Capybara + Cuprite | CDP-direct, no Selenium tax. `js_errors: true` in CI. |
| Request specs for Turbo Streams | `Turbo::Broadcastable::TestHelper` | Standard. |
| Fixtures | Factory Bot only | No Rails fixtures. |

## Code quality

| Tool | Rationale |
|---|---|
| `rubocop-rails-omakase` | Rails 8 default. Adopted. |
| `standard` | **Not used.** Omakase is the new baseline. |
| `brakeman` | Security static analysis. In CI. (Note: Brakeman Public Use License — legal review before commercial use in multi-tenant SaaS.) |
| `bundle-audit` (via `bundler-audit`) | CVE scanning against `rubysec/ruby-advisory-db`. In CI. |
| `ruby_audit` | Ruby runtime CVE scanning. In CI. |
| `sorbet` | Deferred. Layer `typed: true` on core domain models after ~20k LOC. Not on day one. |

## Deployment

| Layer | Choice | Rationale |
|---|---|---|
| Orchestration | Kubernetes (EKS) | Not Kamal. Enterprise-SaaS requirements (autoscaling, PDBs, multi-region, BYOC deployability) rule Kamal out. |
| Node autoscaler | Karpenter | AWS-native, faster than Cluster Autoscaler. |
| Packaging | Helm chart (one per service, per-env values) | No community Rails Helm chart has authority. Roll our own. |
| GitOps | ArgoCD 3.x | Multi-cluster, good RBAC. |
| Progressive delivery | Argo Rollouts | Canary for customer-facing components. |
| Pod autoscaling | HPA (CPU/memory) for web; KEDA for workers | KEDA scales Sidekiq on Redis queue depth or GoodJob on Postgres counts. |
| Secrets | External Secrets Operator + Vault (or OpenBao) | 3 ESO replicas, pod anti-affinity. Rails credentials only for deploy-time config. |
| Image signing | cosign / sigstore | Supply-chain integrity. |
| SBOM | CycloneDX | Regulated-procurement requirement. |

## Observability

| Layer | Choice | Rationale |
|---|---|---|
| Tracing | OpenTelemetry Ruby | Auto-instrumentation for Rails, AR, ActiveJob, Sidekiq, gRPC. Traces are stable. |
| Metrics | `yabeda-rails` + `yabeda-sidekiq` + `yabeda-prometheus-mmap` | Prometheus-first. OTel metrics SDK still beta in Ruby; migrate when GA. |
| Logs | `lograge` JSON → Fluent Bit / Vector → Loki or Datadog | OTel logs SDK still experimental. |
| Errors | Sentry **or** Honeybadger | Either is production-safe. Pick on UX preference. |
| APM | Datadog (if already in place) or Grafana Cloud / Honeycomb | OTel-native options save significant cost vs Datadog. |

## External services

| Service | Role | Rationale |
|---|---|---|
| WorkOS | Enterprise SSO + Directory Sync (SCIM) | $125/connection/month × 2; offloads SAML maintenance risk. ruby-saml CVE history is disqualifying for build-your-own. |
| Stripe | Billing, Tax, Meter Events | Primary billing stack. Tax via Stripe Tax to $10M ARR, then Anrok or Avalara. |
| Postmark | Transactional email | 99%+ inbox rate, 45-day message retention for support. |
| AWS SES | Email failover | Cheap capacity when Postmark is unavailable. |

## Deliberately not in the stack

| Item | Reason |
|---|---|
| Devise | Maintenance velocity; enterprise security defaults missing. |
| Doorkeeper | Cannot meet MCP 2025 spec (DCR, PAR, Resource Indicators, DPoP) without substantial custom code. |
| ruby-saml / omniauth-saml (as default) | Five critical CVEs in 14 months. |
| Pundit | `action_policy` is better for multi-tenant authz. |
| apartment / ros-apartment | Concurrency issues; wrong model for our scale. |
| CanCanCan | Not the 2026 recommendation. |
| ViewComponent | Phlex is faster and XSS-safe by construction. |
| Webpacker / Sprockets | Retired / replaced. |
| Kamal (for production control plane) | Missing K8s features; not a fit for multi-tenant regulated SaaS. |
| Solid Queue (Phase 1–2) | No Batches, no CurrentAttributes middleware; revisit post-1.0 production sharding. |
| Memcached | No new system should deploy it. |
| TaxJar | Stripe-owned, development stalled. |
| SendGrid | Deliverability and pricing posture. |
| Clerk | SCIM not shipped. |
| Auth0 (default) | Pricing, posture; see Cursor's migration to WorkOS. |
| NATS JetStream / Temporal (for dispatcher) | gRPC is boring enough; operational literacy argument. |

## Version pinning policy

- **Production gems:** pessimistic version constraint (`~>`) to the minor. Patch upgrades auto-merged in Renovate if CI passes.
- **Security-sensitive gems** (rodauth, rodauth-oauth, action_policy, paper_trail, rails itself): tighter pinning, manual review on minor upgrades.
- **Ruby:** pinned to exact patch in `.ruby-version`. Upgraded quarterly after one release cycle of stability.
- **Rails:** stay on the current major's latest. Upgrade major within one minor of release (`.1`).
