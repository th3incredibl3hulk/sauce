# Appendix B — Worked PR Walkthrough: Adding the Prospect Subtype

*Appendix B of the Enterprise Context Engine design discussion pack. A realistic ontology change walked end-to-end: files changed, pre-commit hooks, CI, semantic diff, merge, post-merge index rebuild. For the overall architecture, see the main pack (`Design_Discussion_Pack__Enterprise_Context_Engine__v3.md`). For the file format referenced here, see Appendix A.*

---

A business steward adds "Prospect" as a subtype of Customer with three properties and links it into the sales pipeline process. The meeting should read this as the reference for what *any* ontology change looks like in this system.

## The change

Business context: the sales org wants Prospects — pipeline-qualified leads not yet under contract — represented in the ontology so agents can query and reason about them. Prospects have three distinguishing properties: first contact date, lead source, qualification score.

## Branch and files

Developer (or steward via hosted UI) creates branch `feature/add-prospect-subtype`. Five files touched:

```
NEW  ontology/classes/prospect.md              class definition + SHACL
NEW  knowledge/concepts/prospect.md            concept note
MOD  knowledge/concepts/customer.md            add Prospect to narrower
MOD  knowledge/processes/sales-pipeline.md     link Prospect as pipeline stage
NEW  .ce/changelog/2026-04-21-prospect.md      changelog entry
```

## The diff on `customer.md`

```diff
 narrower:
   - c8d9e0f1-2a3b-4c5d-6e7f-8a9b0c1d2e3f  # Retail Customer
   - d1e2f3a4-5b6c-7d8e-9f0a-1b2c3d4e5f6a  # Enterprise Customer
+  - e5f6a7b8-9c0d-1e2f-3a4b-5c6d7e8f9a0b  # Prospect
```

Three lines. That's the full modification to the parent ConceptNote. The new Prospect ConceptNote and class files carry their own UUIDs, their own frontmatter, their own bodies.

## Pre-commit hooks (local, ~2s)

Run automatically on `git commit`:

1. **YAML validation** — every touched file parses cleanly, required fields present.
2. **UUID uniqueness** — no new ID collides with an existing node.
3. **Link resolution** — every wikilink and UUID reference resolves to an existing node (the new `[[Prospect]]` link in `sales-pipeline.md` now resolves because `prospect.md` exists in the same commit).
4. **SHACL shape compilation** — the new class's `ce_properties` compile into a valid SHACL shape.
5. **SKOS consistency** — no `broader` cycle introduced (Prospect → Customer → Party is a valid DAG).
6. **Type-check** — `instance_of_class` references a `type: OntologyClass` node, not an arbitrary node.

If any hook fails, the commit is rejected. The developer fixes and retries. The feedback loop is local and fast.

## CI on push (~30s-2min depending on repo size)

1. **Full graph rebuild** into a throwaway index.
2. **SHACL validation** of all instance data against all class shapes, including the new one.
3. **Semantic diff** computed: which triples were added, removed, changed.
4. **Impact analysis**: which other nodes reference Customer, Party, or the sales pipeline — flagged for reviewer attention.
5. **Governance gates**: the PR touches PII-bearing types (via Customer's lineage), so `team/pii-reviewers` is auto-added to reviewers.
6. **Signed commit verification** — gitsign OIDC identity matches an authorized steward per CODEOWNERS.

## What the reviewer sees

Standard GitHub/GitLab diff view, with one addition: a **semantic diff panel** (implemented as a bot comment or a CI-generated markdown artifact) summarizing what changed in the derived graph.

```
Semantic diff — PR #247 "Add Prospect subtype"

+ ConceptNote:   Prospect (urn:ce:e5f6a7b8-...)
+ OntologyClass: Prospect (urn:ce:f1a2b3c4-...)
+ Triple:        <Prospect> ce:broader <Customer>
+ Triple:        <Prospect-class> ce:classOf <Customer-class>
+ Triple:        <Prospect-class> ce:property <first_contact_date>
+ Triple:        <Prospect-class> ce:property <lead_source>
+ Triple:        <Prospect-class> ce:property <qualification_score>
+ Triple:        <sales-pipeline> ce:processesStage <Prospect>
~ Triple:        <Customer> ce:narrower  +<Prospect>

Impact:
  - 14 existing access nodes reference Customer. None require changes.
  - 3 existing policies govern Customer. All apply to Prospect via inheritance.
  - 0 instance-data rows would violate the new class shapes.
```

Two reviewers approve: an enterprise-data-governance steward (per CODEOWNERS on `knowledge/concepts/`) and a PII reviewer (auto-added). Merge.

## Post-merge (~5-30s to agent-visible)

1. Merge commit is signed by gitsign; Rekor log entry created; SLSA provenance attestation published.
2. Webhook fires to the indexing service. Incremental rebuild: 5 files changed, ~20 triples added, ~500ms.
3. Agents querying the graph see Prospect within seconds. MCP subscribers to `ce:ontology-changed` events receive a notification.
4. Changelog entry (`.ce/changelog/2026-04-21-prospect.md`) is already part of the merged tree; UI surfaces it in the "recent changes" feed.

## What this demonstrates for the meeting

Five files, one branch, one PR, standard review tooling. No database migration, no schema deploy, no out-of-band coordination. The ontology changed, the graph rebuilt, the agents adapted — all through a mechanism every developer in the room already knows how to operate. The semantic diff is the one bespoke piece, and it's straightforwardly a CI check that reads the before-and-after index and prints the delta.

---

*See also: Appendix A (file specimens showing the starting state before this PR); Appendix C (what happens when two edits of this shape collide).*
