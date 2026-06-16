# `docs/` — documentation map

The doc tree for the Context Engine / Finch work. Two front doors:

- **New engineer?** → [`../ship/docs/ONBOARDING.md`](../ship/docs/ONBOARDING.md)
- **System design?** → [`../ship/docs/finch-architecture.md`](../ship/docs/finch-architecture.md) (draft)

`docs/` is the Context-Engine **discovery / research** workspace. Product
documentation for the shippable Finch (Brain + Bird) lives under
[`../ship/docs/`](../ship/docs/) — start at its
[`README.md`](../ship/docs/README.md).

## Architecture, briefs & scope

> **Product architecture lives under `ship/docs/` now.** The Finch system design
> ([`../ship/docs/finch-architecture.md`](../ship/docs/finch-architecture.md)) and the
> ADRs ([`../ship/docs/adr/`](../ship/docs/adr/)) moved there — see the index in
> [`../ship/docs/README.md`](../ship/docs/README.md). This page covers the
> Context-Engine *research / discovery* docs.

| Doc | What it is |
|---|---|
| [`20260422-finch-brief.md`](20260422-finch-brief.md) | Product brief, data model, Scope 0 definition. |
| [`20260409-context-data-product-pillar.md`](20260409-context-data-product-pillar.md) | Strategy — context as a data-product pillar. |
| [`20260413-Ontology-vs-facts.md`](20260413-Ontology-vs-facts.md) | Concept: ontology vs. facts. |
| [`briefs/`](briefs/) | Scope definitions + working notes: [`20260422-scope0.md`](briefs/20260422-scope0.md), [`20260420-scope0-notes.md`](briefs/20260420-scope0-notes.md), [`20260505-scope1.md`](briefs/20260505-scope1.md). |

## Decisions (ADRs)

ADRs are product decisions and live under [`../ship/docs/adr/`](../ship/docs/adr/);
the index is in [`../ship/docs/README.md`](../ship/docs/README.md).

## Research

[`research/`](research/) — competitive analysis, use cases, and the `finchive`
design pack (incl. [`research/finchive/ce-ontology-minimal-v0.1.ttl`](research/finchive/ce-ontology-minimal-v0.1.ttl),
the Scope 0 ontology). See also [`../ship/docs/ontology-adherence.md`](../ship/docs/ontology-adherence.md).

## Plans

[`plans/`](plans/) — multi-phase **Context-Engine / POC** implementation plans
(octopodus ontology builder & semantic search, ingestion pipeline, fact
extraction, proof). *Ship-specific* plans and QA logs live under
[`../ship/docs/plans/`](../ship/docs/plans/) and [`../ship/docs/qa/`](../ship/docs/qa/).

## Reviews & design notes

[`reviews/`](reviews/) — grouped design + review notes:
[`header-redesign.md`](reviews/header-redesign.md), [`header-redesign-review.md`](reviews/header-redesign-review.md).

Still in `docs/` root (referenced from other docs/code by path, so left in place):
[`signup-link-onboarding.md`](signup-link-onboarding.md) · [`signup-link-onboarding-review.md`](signup-link-onboarding-review.md) ·
[`sauce-lsly-design.md`](sauce-lsly-design.md) · [`sauce-lsly-investigation.md`](sauce-lsly-investigation.md) ·
[`spike-report-nemo.md`](spike-report-nemo.md) · [`proof-schema.md`](proof-schema.md) ·
[`e2e-demo-prove.md`](e2e-demo-prove.md).

## Other

- [`spike-reports/`](spike-reports/) — focused spike write-ups.
- [`arena/`](arena/) — "fight-me" decision arenas + judgments.
- [`meetings/`](meetings/) — meeting notes.
- [`interviews/`](interviews/) — user interview notes (currently empty).
- [`chaos/`](chaos/) — exploratory API-surface / resource-model sketches.
- [`assets/`](assets/) — images referenced by other docs.
