# Deferred Decisions Register

| | |
|---|---|
| **Project** | Collibra Enterprise AI Harness |
| **Document** | `docs/deferred-decisions.md` |
| **Version** | 0.1.0 |
| **Status** | Draft — not yet authoritative. Pending review and ratification. |
| **Last updated** | 2026-04-24 |
| **Supersedes** | — |

> **Notice:** This document is a working draft. The list of deferred items, their triggers, and their defaults have not been reviewed or ratified. Treat entries as proposals. Once reviewed, the status line will be updated to **Authoritative**.

## Changelog

| Version | Date | Author | Change |
|---|---|---|---|
| 0.1.0 | 2026-04-24 | CK | Initial register assembled from architecture and stack drafts. Organized by phase trigger. |

## Purpose

A living register of decisions consciously deferred, along with the *trigger* that will force the decision and the *default behavior* until the trigger fires. Review at the start of every phase. When a decision is made, delete the entry from this register, increment this document's version, add a line to the changelog noting the removal, and write an ADR describing the choice.

Versioning convention:
- **Major**: restructuring of the register itself (e.g., changing the entry schema).
- **Minor**: adding or removing entries as decisions are deferred or resolved.
- **Patch**: clarifying a trigger, default, or note without changing its substance.

## Structure

Each entry: **Decision** / **Trigger** / **Default until decided** / **Owner** / **Notes**.

Categories below are for reading convenience; decisions migrate between them as they sharpen.

---

## Phase 1 triggers (likely decided within 0–3 months)

### Background job runtime: Sidekiq Enterprise vs GoodJob

**Trigger:** Start of Phase 1a.
**Default until decided:** Neither. Phase 0 does not require a job queue.
**Owner:** Platform eng.
**Notes:** Sidekiq Enterprise if Redis is otherwise required (e.g., rate limiters, Solid Cable rejected). GoodJob if we can run Redis-free. Solid Queue explicitly not the Phase 1 choice. Decision is reversible — both expose a similar `ApplicationJob` surface — but switching costs operations time and adds risk, so commit before significant job code lands.

### Phlex rollout scope

**Trigger:** First view-heavy screen in Phase 1a.
**Default until decided:** Use Phlex for all new views.
**Owner:** Frontend lead.
**Notes:** Phlex is the direction; the only question is whether we allow ERB anywhere (e.g., for emails via `mjml-rails`). Default: Phlex for all rendered HTML, ERB allowed for MJML emails only.

### Sentry vs Honeybadger for error tracking

**Trigger:** First production deployment (end of Phase 0 or start of Phase 1).
**Default until decided:** Neither configured. Errors log to stderr.
**Owner:** SRE / platform eng.
**Notes:** Both are production-safe. Decision is UX and cost preference. Not load-bearing for architecture.

### Datadog vs OTel-native APM

**Trigger:** First production deployment traffic justifying an APM.
**Default until decided:** OpenTelemetry tracing enabled; traces exported to local Jaeger in dev, nothing in prod until decision.
**Owner:** SRE.
**Notes:** Datadog is comprehensive and expensive; Grafana Cloud or Honeycomb on OTel are much cheaper. Budget-driven decision.

---

## Phase 2 triggers (likely decided within 3–6 months)

### Dispatcher language: Ruby in Rails vs Go extraction

**Trigger:** (a) Ruby gRPC server throughput observed insufficient, OR (b) Phase 2b end-to-end distributed deployment, whichever is first.
**Default until decided:** Ruby `grpc` gem inside the Rails process. Protobuf contract checked in and language-agnostic.
**Owner:** Platform eng + architecture.
**Notes:** The protobuf contract is the reason this decision is reversible cheaply. When triggered, the Go extraction is mechanical, not architectural.

### gRPC transport for distributed phase: Unix domain socket vs mTLS TCP

**Trigger:** First non-colocated Brain deployment.
**Default until decided:** UDS. Phase 0–2 is colocated.
**Owner:** Platform eng.
**Notes:** The application code is transport-agnostic; flip the address string. SPIFFE SVID provisioning is the real work, tracked separately.

### SPIRE topology: single trust domain vs federated

**Trigger:** First Brain running in a customer's own SPIRE trust domain.
**Default until decided:** Single Collibra-operated SPIRE trust domain covering control plane and colocated Brain.
**Owner:** Security.
**Notes:** Federation is the right model long-term but adds operational cost. Most early customers won't run SPIRE, so we issue SVIDs from our own server to their Brain's SPIRE agent.

### TLS provisioning for Brain's public endpoint

**Trigger:** First Brain deployment where browsers or MCP clients in the customer network reach the Brain's HTTPS surface.
**Default until decided:** Self-signed cert in Phase 0 colocated dev. Not production-safe.
**Owner:** Platform eng.
**Notes:** Options: (a) cert-manager with Let's Encrypt (requires DNS-01 and customer-controlled DNS), (b) customer-provided cert (operator reads from a K8s secret), (c) Collibra-operated internal CA (customer trusts Collibra's CA). Likely (b) as the default with (a) as an opt-in. Affects Helm chart and operator spec.

### Custom domain support in the control-plane UI (vanity domains per tenant)

**Trigger:** First customer contractual request.
**Default until decided:** Collibra-owned subdomains only (`tenant.app.collibra.com`).
**Owner:** Platform eng.
**Notes:** Not urgent. Caddy with on-demand TLS or ACM+CloudFront when triggered. Budget for Let's Encrypt rate limits (50 certs per domain per week).

### Brain-local API server language: Ruby vs Go

**Trigger:** Phase 2a / start of Brain implementation.
**Default until decided:** Ruby for colocated Phase 0 dev parity with the control plane.
**Owner:** Brain team.
**Notes:** The colocated Phase 0 Brain can be Ruby for speed of iteration. Production Brain is likely Go for deployment size and startup time, sharing the protobuf contract with Rails. Defer the rewrite trigger to the point where deployment size or startup latency matters.

### OAuth AS topology: Brain-local AS vs control-plane-only AS

**Trigger:** First MCP client living inside a customer network (Phase 2+).
**Default until decided:** Control plane runs the only OAuth AS. All MCP clients hit Collibra.
**Owner:** Authn lead.
**Notes:** The architecture commits to Brain-local AS for data-plane MCP traffic. But it's only needed when MCP clients live in customer networks, which is Phase 2+. Phase 1c can ship with control-plane-only AS. When triggered, reuse the `rodauth-oauth` configuration pattern.

---

## Phase 3 triggers (likely decided within 6–12 months)

### ReBAC migration: when to cut over from action_policy to SpiceDB

**Trigger:** (a) First customer M-of-N governance requirement, OR (b) lineage-based entitlement rules that RBAC cannot express, OR (c) resource hierarchies deep enough that role explosion becomes painful (>10 levels or >100 distinct roles per tenant).
**Default until decided:** `AuthzAdapter::Local` (action_policy) for all decisions.
**Owner:** Authz lead.
**Notes:** The adapter interface is in place from Phase 1. Migration is resource-family by resource-family with dual-write and shadow-read. SpiceDB deploys inside the Brain for locality; control plane holds schema.

### Event sourcing scope

**Trigger:** First domain where narrative/intent in events materially improves the product (likely: policy application history, lineage edge provenance).
**Default until decided:** None. CRUD with paper_trail for the whole app.
**Owner:** Domain leads per bounded context.
**Notes:** Scoped ES only. `rails_event_store` is the tool. Project mandate is NOT to event-source the whole app.

### Multi-region control plane

**Trigger:** (a) First APAC enterprise deal with latency complaints, OR (b) first data-residency requirement (EU customer requiring control plane in EU), whichever is first.
**Default until decided:** Single region, us-east-1.
**Owner:** SRE + architecture.
**Notes:** Meaningful design work: tenant/user/billing state replication, DNS routing, session affinity, WorkOS connection region-pinning. Budget a full engineering quarter when triggered.

### WorkOS buy-vs-build break-even

**Trigger:** WorkOS annual spend > ~$500k OR 160+ SSO connections.
**Default until decided:** WorkOS.
**Owner:** Engineering leadership.
**Notes:** Mechanical math: one FTE SAML/SCIM engineer ≈ $500k fully-loaded, and the risk surface (CVE maintenance) is real. Revisit at the threshold; don't build early.

### Brain fleet-management tooling: build vs Replicated vs Nuon

**Trigger:** Second customer BYOC deployment. (First deployment is hand-held.)
**Default until decided:** Hand-held deployments via Helm chart + customer's K8s cluster.
**Owner:** Platform eng + product.
**Notes:** Replicated is the incumbent (10+ years, Chef/Puppet lineage, air-gap support). Nuon is the 2023+ challenger with better DX. Plural does GitOps-first. Serious evaluation should happen before the second deployment is scheduled, not during it.

### AR Encryption vs Lockbox+blind_index for control-plane PII

**Trigger:** First PII field being added to the control-plane schema.
**Default until decided:** Lockbox + blind_index for any PII beyond already-indexed email-for-login.
**Owner:** Security.
**Notes:** AR Encryption's deterministic key is effectively unrotatable; Lockbox separates the "can decrypt" key from the "can lookup" key, which matches enterprise key-segregation. Use envelope encryption with KMS.

### Solid Queue adoption

**Trigger:** Basecamp 4's sharding work lands in Solid Queue 1.0+ and survives 6 months of production scrutiny, OR Sidekiq/GoodJob operational cost becomes a concern.
**Default until decided:** Whatever Phase 1a chose.
**Owner:** Platform eng.
**Notes:** Solid Queue is the Rails 8 default but was not production-ready for our use case at Phase 1a. Revisit annually.

### AnyCable adoption

**Trigger:** Concurrent WebSocket subscribers exceed ~500 per channel, OR LLM token streaming to browsers lands as a product feature.
**Default until decided:** Solid Cable.
**Owner:** Platform eng.
**Notes:** Client JS does not change. Drop-in Go server. Production-proven.

### Offline-mode hardening: policy for Brain operating without control plane

**Trigger:** Before first production customer go-live. Non-negotiable.
**Default until decided:** Degradation curve is specified in `architecture.md` §7 but not implemented.
**Owner:** Architecture + product.
**Notes:** Implementation and testing of the degradation curve is a phase item, not an open decision. The decision to *have* a degradation curve is made. The work to implement it is scheduled in a later phase.

### Ractors

**Trigger:** Ruby 4.1+ marks Ractors production-ready AND we have a specific use case.
**Default until decided:** Not used. Design around threads and processes.
**Owner:** Platform eng.
**Notes:** Currently experimental in Ruby 4.0. Architectural decision is unchanged across versions: we do not design around experimental runtime features.

---

## Product and policy decisions (not pure engineering)

### Data transparency dashboard for customers

**Trigger:** First enterprise procurement asks for "show me exactly what Collibra sees."
**Default until decided:** Commitment exists in architecture; dashboard does not.
**Owner:** Product + platform eng.
**Notes:** A control-plane UI that shows the customer, per their Brain, exactly what telemetry, usage events, and commands have flowed between Brain and control plane in the last N days. This is a trust artifact and should be built before the first regulated customer procurement.

### Support-bundle pattern for Brain incidents

**Trigger:** First P1 incident in a customer's Brain where Collibra support needs diagnostics.
**Default until decided:** Ad-hoc. Depend on customer's ability to share logs.
**Owner:** Support + platform eng.
**Notes:** Replicated's pattern: a `collibra-brain support-bundle` CLI that gathers logs/configs/metrics into an encrypted tarball the customer reviews and uploads. Build before first customer go-live.

### Contractual SLA for control-plane uptime vs Brain availability

**Trigger:** First enterprise contract negotiation.
**Default until decided:** No contractual SLA.
**Owner:** Legal + product + architecture.
**Notes:** The BYOC topology means control-plane uptime and Brain availability are decoupled — the customer's Brain can serve reads even when Collibra is down. This is a sales advantage and should be reflected in SLA language: "Brain availability 99.95% excluding customer-caused outages; control plane availability 99.9%." Do not promise tighter than you can verify given customer-owned infrastructure.

### Pricing model for BYOC vs shared SaaS

**Trigger:** First pricing discussion.
**Default until decided:** List prices are placeholders.
**Owner:** Product + finance.
**Notes:** Databricks and Snowflake both price BYOC at a meaningful premium over shared SaaS. The support and engineering cost is real. Document this cost-to-serve delta so pricing reflects it.

---

## Notes on using this register

- **Review at phase kickoff.** The first task of any phase is to skim this register and check if any deferred decisions have triggered in the meantime.
- **Adding to the register.** Any time we say "we'll figure that out later" during architecture or implementation work, it goes in here. No exceptions. Undocumented deferrals rot.
- **Closing items.** When a decision lands, delete the entry from this file, write an ADR, and update `architecture.md` or `stack.md` if the decision affects them.
- **Owners are indicative, not load-bearing.** They exist so that when the trigger fires, someone knows to act. The real ownership lives in whoever leads that phase.

