# Appendix A — File Specimens

*Appendix A of the Enterprise Context Engine design discussion pack. Three concrete markdown files demonstrating the format in use: a ConceptNote, an OntologyClass, and an AccessNode, each with its derived triples. For the overall architecture, see the main pack (`Design_Discussion_Pack__Enterprise_Context_Engine__v3.md`). For the formal namespace these specimens project into, see `ce_ontology__v0.1.ttl`.*

---

Three markdown files demonstrating the format. Each shows the frontmatter (structured fields, the truth), the body (human prose with wikilinks), and the derived triples (what the index produces). The frontmatter is the source of truth; the triples are projections. Editing the file edits the graph.

Frontmatter keys map to full `ce:` IRIs through `.ce/context.jsonld`, which is itself a projection of the canonical `.ce/ontology.ttl`. Consumers see a single coherent namespace; federation with SKOS/DC/FOAF-using consumers happens through the alignment axioms declared in the ontology file.

## Specimen 1 — KNOW pillar: a concept note

**File:** `knowledge/concepts/customer.md`

```markdown
---
id: 7f4e9c2a-1b3d-4e5f-a6b7-8c9d0e1f2a3b
type: ConceptNote
title: Customer
aliases:
  - Account Holder
  - Client
  - Counterparty
subject:
  - core-entity
  - pii-bearing
broader:
  - 2a1c4f6e-3b5d-7e9f-1a2b-3c4d5e6f7a8b  # Party
narrower:
  - c8d9e0f1-2a3b-4c5d-6e7f-8a9b0c1d2e3f  # Retail Customer
  - d1e2f3a4-5b6c-7d8e-9f0a-1b2c3d4e5f6a  # Enterprise Customer
  - e5f6a7b8-9c0d-1e2f-3a4b-5c6d7e8f9a0b  # Prospect
refs:
  - "@kimball2013:dimensional-modeling-ch7"
  - https://www.omg.org/spec/FIGI/
ce_governed_by:
  - policy/pii-v2
ce_canonical_system: mdm-platform
ce_stewards:
  - team/enterprise-data-governance
---

# Customer

A party that has purchased, contracted for, or is in a qualified pipeline for
the enterprise's products or services. A [[Party]] becomes a Customer upon
first signed contract or first recorded transaction, whichever comes first.

A Customer is distinct from a [[Prospect]] (pipeline-qualified but not yet
contracted) and from a [[Counterparty]] (entity on the other side of a
trade, who may or may not be a Customer depending on product line).

## Boundaries

- A [[Retail Customer]] is an individual. An [[Enterprise Customer]] is an
  organization. The distinction affects PII handling, KYC obligations, and
  retention policy — see [[pii-v2]].
- A former customer (churned, offboarded, contract lapsed) remains a
  Customer for record-keeping and regulatory purposes. Status is a property,
  not a class change.

## Canonical system

The MDM platform is the system of record. All other references resolve
through [[Customer MDM View]].
```

**Derived triples (projection, not edited):**

```turtle
<urn:ce:7f4e9c2a-1b3d-4e5f-a6b7-8c9d0e1f2a3b> a ce:ConceptNote ;
    ce:prefLabel "Customer" ;
    ce:altLabel "Account Holder", "Client", "Counterparty" ;
    ce:broader <urn:ce:2a1c4f6e-3b5d-7e9f-1a2b-3c4d5e6f7a8b> ;
    ce:narrower <urn:ce:c8d9e0f1-...>, <urn:ce:d1e2f3a4-...>, <urn:ce:e5f6a7b8-...> ;
    ce:subject "core-entity", "pii-bearing" ;
    ce:references <https://www.omg.org/spec/FIGI/> ;
    ce:governedBy <urn:ce:policy:pii-v2> ;
    ce:canonicalSystem "mdm-platform" ;
    ce:stewards <urn:ce:team:enterprise-data-governance> ;
    ce:sourceFile "knowledge/concepts/customer.md" ;
    ce:commitSha "a3f5c21e..." ;
    ce:modified "2026-04-21T14:32:00Z" ;
    ce:assertedBy <urn:spiffe:collibra.io/ns/design-partner/sa/steward-lisa> .
```

One IRI per file, typed `ce:ConceptNote`, which subclasses both `skos:Concept` and `foaf:Document` per the namespace declaration. A reasoner sees it as a concept in SKOS terms and a document in FOAF terms without the format forcing the caller to pick. Wikilinks in the body (`[[Party]]`, `[[Prospect]]`) are resolved at index time by matching against `ce:prefLabel` and `ce:altLabel` across the vault. For rename stability, a pre-commit hook can rewrite a wikilink to its UUID form (`[[id:2a1c4f6e...|Party]]`) on request.

## Specimen 2 — KNOW pillar: an ontology class

**File:** `ontology/classes/customer.md`

```markdown
---
id: 4b5a6c7d-8e9f-0a1b-2c3d-4e5f6a7b8c9d
type: OntologyClass
title: Customer
describes_concept: 7f4e9c2a-1b3d-4e5f-a6b7-8c9d0e1f2a3b  # Customer ConceptNote
ce_class_of:
  - id: 9a8b7c6d-5e4f-3a2b-1c0d-9e8f7a6b5c4d  # Party
ce_properties:
  - name: customer_id
    datatype: string
    pattern: "^CUST-[0-9]{8}$"
    cardinality: "1..1"
    description: Canonical identifier. Assigned by MDM on first contract.
  - name: legal_name
    datatype: string
    cardinality: "1..1"
    pii: true
  - name: jurisdiction
    datatype: string
    pattern: "^[A-Z]{2}$"
    cardinality: "1..1"
    description: ISO 3166-1 alpha-2 country code of primary legal residence.
  - name: kyc_status
    datatype: enum
    values: [pending, cleared, flagged, rejected]
    cardinality: "1..1"
ce_invariants:
  - "customer_id MUST be unique across the instance graph"
  - "kyc_status=cleared REQUIRED before any contract is signed"
ce_governed_by:
  - policy/pii-v2
  - policy/kyc-v4
---

# Customer (class definition)

Canonical class for the [[Customer]] concept. Every instance of Customer in
the knowledge graph MUST satisfy the properties and invariants below.

Ontology changes to this class are high-impact and require review by
[[team/enterprise-data-governance]] plus [[team/compliance]]. See CODEOWNERS
in `ontology/classes/CODEOWNERS`.
```

The ontology-class file carries the SHACL-shaped constraints. A pre-commit hook generates SHACL shapes from this YAML on every commit; CI validates all instance data against those shapes before merge. The `describes_concept` link is the bridge between the KNOW surface's narrative ConceptNote and the KNOW surface's schema. They are two files because the review workflows differ — concept edits are everyday work, class edits are governance events.

## Specimen 3 — ACCESS+PROTECT: a retrieval pointer

**File:** `access/nodes/customer-mdm-view.md`

```markdown
---
id: 3c8a5f1e-9d2b-4a6c-b8e7-4f5a6d7e8b9c
type: AccessNode
title: Customer MDM View
describes:
  - 7f4e9c2a-1b3d-4e5f-a6b7-8c9d0e1f2a3b  # Customer ConceptNote
instance_of_class:
  - 4b5a6c7d-8e9f-0a1b-2c3d-4e5f6a7b8c9d  # Customer class
ce_retrieval_pointer:
  system: mdm-platform
  connector: edge-snowflake-prod
  object: ANALYTICS.CUSTOMER_MDM_VIEW_V3
  query_interface: sql
  schema_ref: access/schemas/customer-mdm-v3.json
ce_actions:
  - name: query
    description: Read customer records with governed field masking.
    input_schema: access/schemas/customer-query.json
    output_schema: access/schemas/customer-row.json
    requires_role: [data-consumer, data-analyst]
    rate_limit: 1000/minute/consumer
  - name: describe
    description: Return schema and freshness metadata only.
    requires_role: [*]
ce_governed_by:
  - policy/pii-v2
  - policy/mdm-access-v3
ce_freshness:
  slo: 15min
  refresh_cadence: cdc-streaming
---

# Customer MDM View

Primary governed retrieval surface for [[Customer]] records. Queries execute
against the MDM platform via [[edge-snowflake-prod]] with PII masking applied
per [[pii-v2]] — callers with `pii-clear` entitlement see unmasked fields;
others see tokenized surrogates.

## Affordances

Available actions depend on the caller's SpiceDB relationships. A caller
with `data-analyst` on this access node sees both `query` and `describe`.
A caller without that relationship sees only `describe` — the `query`
affordance is not served in the HATEOAS response. This is PROTECT at the
retrieval surface: governance shapes what's offered, not what's filtered
after the fact.

## Freshness

CDC-streamed from the MDM platform with a 15-minute SLO. Stale reads carry
a `ce:freshness` annotation in the response payload.
```

This specimen carries the most typed extensions because it does the most work. `ce_retrieval_pointer` is the executable pointer to the source system (the ACCESS pillar). `ce_actions` enumerate HATEOAS affordances with their input/output schemas and authorization requirements. `ce_governed_by` wires the node into PROTECT — at query time, SpiceDB evaluates whether the caller has the declared relationship, and the engine serves or withholds each affordance accordingly. Governance is upstream of retrieval, not a post-filter.

---

*See also: Appendix B (worked PR walkthrough showing how these files change under edit); `ce_ontology__v0.1.ttl` (the formal namespace specification that defines every `ce_*` key above).*
