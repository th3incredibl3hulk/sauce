# `ship/docs/` — Finch documentation

Docs specific to the shippable Finch product (Brain + Bird). Start here.

| Doc | What it's for |
|---|---|
| [`ONBOARDING.md`](ONBOARDING.md) | **Start here.** High-level model, reading order, how to see the backlog. New-engineer front door. |
| [`finch-architecture.md`](finch-architecture.md) | Full system design (Brain + Bird). **Draft — not authoritative**; code has drifted in places (see ONBOARDING §10). |
| [`ontology-adherence.md`](ontology-adherence.md) | Live map of how each ontology concept is mastered in the implementation (🟢/🟡/🔴/⚪). Update it in any PR that touches the ontology, Brain migrations, or the notes/edges/sources surfaces. |
| [`adr/`](adr/) | Architecture Decision Records — index below. |
| [`plans/`](plans/) | Ship-specific planning + review artifacts (e.g. the `sauce-3ldq` tenant-authz plan / architect / eng-review / security-review cluster). |
| [`qa/`](qa/) | Manual QA session logs run against Bird (the harness itself lives in [`../bird/qa/harness/`](../bird/qa/harness/)). |

## Decisions (ADRs)

In [`adr/`](adr/):

| ADR | Title |
|---|---|
| [`000-template.md`](adr/000-template.md) | ADR template. |
| [`001-embedding-service-plan.md`](adr/001-embedding-service-plan.md) | Embedding service plan. |
| [`002-finch-conventions.md`](adr/002-finch-conventions.md) | Naming (Brain/Bird/Finch), `ship/` layout, module path, secret bootstrap. |
| [`003-bird-brain-databases.md`](adr/003-bird-brain-databases.md) | Separate logical Postgres databases per service. |
| [`004-source-document-retention.md`](adr/004-source-document-retention.md) | Source-document retention (Bird ActiveStorage / Postgres). Accepted 2026-04-27. |
| [`005-tenant-management.md`](adr/005-tenant-management.md) | Tenant management (Account ↔ Tenant, scoping, onboarding, routing). Accepted 2026-05-07. |

## Where the rest lives

- **Dev quickstart & ops:** [`../README.md`](../README.md)
- **Research / discovery workspace** (briefs, competitive analysis, interviews, POC plans): [`../../docs/`](../../docs/) — map at [`../../docs/README.md`](../../docs/README.md)
