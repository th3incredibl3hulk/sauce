# Design Discussion Pack
## Enterprise Context Engine — Files-as-Truth Architecture

*Version 3. Changes from v2: the pack is trimmed to its core narrative (decisions, the open question, the namespace, and pointers to companion artifacts). Six appendices are extracted into standalone versioned files for focused review. The* `ce:` *namespace is now fully specified in a companion* `ce_ontology.ttl` *rather than described only narratively.*

*Companion to* Files as Truth, Graph as Index: A Buildable Context Engine Architecture *(the research compendium, which argues the architecture is sound). This pack surfaces the decisions already made, the single question the design meeting exists to resolve, and the set of reference artifacts the discussion should use.*

---

## Companion artifacts

Read the main pack end-to-end. Open appendices during the meeting as specific questions arise.

| Artifact | Filename | What it answers |
|---|---|---|
| **Ontology** | `ce_ontology__v0.1.ttl` | The `ce:` namespace as a formal Turtle file — classes, properties, equivalences to SKOS/DC/FOAF, SHACL shapes. The authoritative specification. |
| **Appendix A** | `Design_Pack__Appendix_A__File_Specimens__v1.md` | Three concrete markdown files showing the format in use: a ConceptNote, an OntologyClass, and an AccessNode, each with its derived triples. |
| **Appendix B** | `Design_Pack__Appendix_B__Worked_PR_Walkthrough__v1.md` | A realistic ontology change (adding the "Prospect" subtype) walked end-to-end: files changed, pre-commit hooks, CI, semantic diff, merge, post-merge index rebuild. |
| **Appendix C** | `Design_Pack__Appendix_C__Failure_Mode_Scenarios__v1.md` | Three operational scenarios step-by-step: concurrent edit on the same node, rename cascade across 40k references, derived-index outage. |
| **Appendix D** | `Design_Pack__Appendix_D__TerminusDB_Comparison__v1.md` | Steel-manned answer to "why not just use TerminusDB." What it does well, where it's the wrong optimization target, and where it re-enters the architecture as a scale-regime option. |
| **Appendix E** | `Design_Pack__Appendix_E__Sizing_and_Regimes__v1.md` | Three scale regimes with concrete numbers (50k / 500k / 5M+ nodes). Which derived-index technology serves which regime; where the architecture strains. |
| **Appendix F** | `Design_Pack__Appendix_F__Adjacent_Tools_Positioning__v1.md` | How the product is and isn't like Notion, GitBook, Confluence, Roam, Obsidian, Logseq. Pre-answers the pattern-matching questions the meeting will attract. |

---

## Decisions recorded

Twelve design choices are already settled. Surfacing them here keeps the meeting from rediscovering work already done.

**Editing posture.** Humans write first. Agent-authored edits grow proportional to the system's success — if the human knowledge loop works, agents join it; if it fails, agent edits never materialize. The format and workflow are designed for the human-primary case and extended for agents, not the other way around.

**Product shape.** One product, three facets. The KNOW surface (ontology curation for humans), the ACCESS/PROTECT surface (governed retrieval for agents), and the change-management surface (Git-native review and provenance) share a backend, share a file format, and share an identity model. They are not three products with a common storage layer; they are three views onto one substrate.

**Relationship to existing Collibra.** A new product alongside the current platform, not a replacement backend, not an export format. The existing catalog, its customers, and its product trajectory continue independently. Overlap is an interop question handled later, not a v1 concern.

**Dogfooding.** Collibra runs on Collibra, but only after an external design partner validates the shape. The PoC's "Collibra-on-Collibra" framing is correct directionally but premature as the first production deployment — customer feedback drives shape before internal use cements it.

**Agent write protocol.** Agents assert facts onto a staging branch. Humans review and merge. Direct-to-main writes are reserved for a later phase in which agents have earned that trust through observed reliability. This is the conservative default consistent with the editing posture: humans keep control until evidence justifies loosening it.

**File format substrate.** Markdown with YAML frontmatter. Not Org-mode, not org-roam's property drawers. YAML carries the structured fields (identity, types, links, typed extensions); markdown body carries prose and human-readable wikilinks. Round-trippability to org-roam is a nice-to-have, not a constraint. The critical primitive — UUID-based identity for rename stability — survives the format change and is non-negotiable. Specimens in Appendix A.

**Ontology namespace.** The Context Engine defines its own scoped vocabulary (`ce:`) with OWL equivalences to SKOS, Dublin Core Terms, and FOAF. Consumers reason over one namespace; upstream semantics are recovered through alignment axioms. The `ConceptNote` class subclasses both `skos:Concept` and `foaf:Document`, collapsing what would otherwise be two IRIs per file into one. Full treatment below; formal specification in `ce_ontology__v0.1.ttl`.

**Performance target.** Two profiles. A mid-size deployment at ~50k nodes (SQLite or Oxigraph comfortable, full rebuild in minutes, incremental commit-to-query latency sub-second). A large enterprise deployment at ~500k nodes (Oxigraph mandatory, full rebuild in tens of minutes, file-layer size approaching 1 GB). The regime boundary matters more than either number: above ~5M nodes, reconsider whether files remain the right source of truth. Detail in Appendix E.

**TerminusDB position.** A graph-native version-controlled DB is the strongest alternative to the files-as-truth pattern. The meeting should expect the question and see a steel-manned answer. Appendix D.

**Failure modes as scenarios.** Concurrent edit, rename cascade, and index outage are walked through step-by-step in Appendix C. Lists don't resolve design debates; scenarios do.

**Worked example.** A full ontology-change PR (adding the "Prospect" subtype to the Customer hierarchy) is walked through in Appendix B. Reference for what any ontology change looks like in this system.

**Adjacent tools positioning.** One-page map of how the product is and isn't like Notion, GitBook, Confluence, Roam, Obsidian, and Logseq. Appendix F.

---

## The question the meeting exists to resolve

**Does the product expose Git directly, or is Git purely a substrate hidden behind a hosted UI?**

Git literacy cannot be required of an end user. That's settled. The open question is which Git surface — if any — to expose to which users.

Three shapes to consider. **Full exposure**: customers bring their own repository (GitHub, GitLab, Azure DevOps, Bitbucket). Branches, PRs, commits, reviews happen in their existing tooling. CODEOWNERS, signed commits, CI are all customer-managed. This maximizes enterprise trust (their data stays in their repo, their SDLC governs their knowledge) and minimizes our infrastructure burden, but narrows the buyer to organizations with mature Git practice. **Full hiding**: Collibra hosts the repo, the editor is a web UI, commits happen on save, branches are abstracted as "drafts," PRs as "submissions for review." The user never sees a diff. This maximizes addressable market (any data steward can use it) but cedes the Git-native advantages the architecture exists to deliver. **Tiered**: power users get direct Git access (BYO-repo, PR workflows, branch management); business stewards get a hosted editor that commits to the same repo on their behalf. This is the architecturally honest answer but doubles the UX surface area.

What the meeting should decide: not the final shape of the UX, but which of these three is the v1 target. The decision cascades into infrastructure scope, buyer persona, pricing model, and the first eighteen months of roadmap. It does not cascade into the file format — the format is already decided and works for all three options.

Likely outcome worth preparing for: v1 is the tiered model scoped tight — BYO-repo as the enterprise option for design partners, hosted editor as the v2 for broader adoption. But this is the design meeting's call, not the research's.

---

## The `ce:` namespace as an application profile

Rather than importing SKOS, Dublin Core Terms, and FOAF and asking consumers to reason across three external vocabularies, the Context Engine defines a small bridging ontology in the `ce:` namespace, aligned to each upstream term via OWL axioms. Consumers reason over one compact vocabulary; federated consumers recover standard semantics through declared equivalences. The pattern has a name — **application profile** in the Dublin Core tradition, **bridging ontology** more broadly — and is the approach taken by DCAT, PROV-O, Schema.org, FIBO, and RO-Crate. No semantic content is lost; the gains are a single namespace to document, a single surface to validate with SHACL, and a single target for agent reasoning.

The formal specification lives in `ce_ontology__v0.1.ttl`. The summary below captures the design shape; the Turtle file is authoritative.

### Three tiers of alignment

**Equivalences.** `ce:prefLabel ≡ skos:prefLabel`, `ce:altLabel ≡ skos:altLabel`, `ce:broader ≡ skos:broader`, `ce:narrower ≡ skos:narrower`, `ce:references ≡ dcterms:references`, `ce:subject ≡ dcterms:subject`, `ce:modified ≡ dcterms:modified`. These terms exist in `ce:` as aliases for developer and agent ergonomics; a reasoner expands them to the upstream form on demand.

**Specializations.** `ce:OntologyClass rdfs:subClassOf owl:Class` — the Context Engine's class records are OWL classes plus additional required properties (stewards, governance, SHACL shape) that OWL does not impose. `ce:AccessNode rdfs:subClassOf ce:Note rdfs:subClassOf foaf:Document` — every access node is a document about a retrieval surface, with typed affordances that upstream FOAF cannot express. One-directional: a `ce:OntologyClass` is always an `owl:Class`, but not every `owl:Class` is a `ce:OntologyClass`.

**Novel terms.** `ce:governedBy`, `ce:retrievalPointer`, `ce:affordance`, `ce:canonicalSystem`, `ce:classOf`, `ce:sourceFile`, `ce:commitSha`, `ce:assertedBy` — these have no upstream equivalent because they model concerns (runtime governance, executable retrieval, HATEOAS-style affordances, file-level provenance) absent from general-purpose semantic-web vocabularies. They live only in `ce:` and are documented inside the namespace itself. `ce:assertedBy` is declared `rdfs:subPropertyOf prov:wasAttributedTo` so that PROV-O reasoners pick up the provenance chain.

### The ConceptNote collapse

Every markdown file in `knowledge/concepts/` represents simultaneously a concept and the document describing the concept. Standard semantic-web practice models these as two IRIs linked by `foaf:primaryTopic`. The Context Engine chooses the simpler path: one IRI per file, typed `ce:ConceptNote`, which declares `rdfs:subClassOf skos:Concept, foaf:Document`. A reasoner sees it as both a concept and a document. A query in SKOS terms recovers the concept meaning; a query in FOAF terms recovers the document meaning. The decision is worth naming because it makes the specimens materially simpler, keeps the derived-triple output under half the size, and spares every consumer the choice of "which IRI do I use."

The tradeoff is philosophical tidiness. OWL DL permits multi-inheritance, but published ontologies usually split concept from document because of corner cases — translation is the canonical one (does a concept's French label live on the concept or the document?). The Context Engine's answer is that in the target use case — enterprise ontology and agent retrieval — the concept-document pair is a 1:1 relationship at the file level. If future requirements demand splitting (internationalization where one concept has many language-specific documents), the ontology can evolve by introducing a concept-document pair at that point, with backward-compatible axioms. We don't pay the cost until we need the capability.

### Where the ontology lives

The alignment is declared in a single Turtle file at `.ce/ontology.ttl` (with a JSON-LD projection for agent consumers at `.ce/context.jsonld`). Roughly 200 triples at the v0.1 specimen's current scope; hand-maintained, part of the ontology repo's CODEOWNERS. Every change to the namespace is a PR against this file, validated against the existing graph for backward compatibility. The context file is generated from the ontology file — edit the ontology, regenerate the context. One source of truth for the namespace itself.

---

## What the meeting should produce

One decision (the Git-surface question) and a set of go/no-go signals on the architecture presented.

**If the meeting says go:** the next work is scoping the v1 build along the decided Git-surface axis. The file format, ontology, indexing pipeline, and supporting technologies are specified. Construction begins.

**If the meeting says not yet:** the pack identifies which specific element is blocking. Each appendix is a standalone review surface — if the concern is scale, Appendix E is the focus; if competitive, Appendix D or F; if operational, Appendix C. The architecture is decomposable for targeted review.

**If the meeting says no:** the research compendium remains as the record of why this architecture was considered and what would need to be true for it to reappear. The decisions recorded here survive as a useful inventory of constraints the replacement approach must also satisfy.
