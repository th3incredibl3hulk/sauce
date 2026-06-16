# Judgment: finchive Enterprise Context Engine design pack

- **Judged at**: 2026-04-21T00:00:00Z
- **Mode**: review
- **Target**: `/Users/connor.savage/collibra/sauce/docs/research/finchive/` — main pack `design-discussion-pack-enterprise-context-engine-v3.md`, appendices A–F, and `ce-ontology-v0.1.ttl`
- **Verdict**: holds-with-caveats

### Reasoning

The pack is unusually disciplined for design material of this kind. It pre-commits twelve decisions, narrows the meeting to one actual question (Git exposure), and backs almost every architectural claim with a concrete scenario — the worked PR in Appendix B, the rename cascade and index-outage walks in Appendix C, and the three-regime sizing in Appendix E. The core thesis (files-as-truth with graph-as-derived-index) is coherent, the `ce:` application-profile pattern is a well-established move (DCAT, PROV-O, FIBO, RO-Crate cited correctly), and the TTL in `ce-ontology-v0.1.ttl` is internally consistent with the prose — the SHACL shapes match the specimens in Appendix A, the equivalences are declared, and the novel terms are scoped to governance/retrieval/provenance concerns that genuinely have no upstream equivalent.

Where it does not fully hold is at the places the pack quietly trades concreteness for handwave: the sizing numbers in Appendix E are plausible but unsourced, Logseq's "30k files / 300 MB cliff" in Appendix F is community lore stated as fact, the checkpoint-plus-replay recovery in Appendix C has no format or mechanism, and the signature semantic move — collapsing concept and document into one IRI via `ce:ConceptNote rdfs:subClassOf skos:Concept, foaf:Document` — is defended by a "we'll evolve the axioms later" punt rather than engaged on its merits. The tiered-vs-full-exposure Git question is framed as the decision, but the pack already signals the answer ("Likely outcome worth preparing for: v1 is the tiered model"), which undercuts its framing as a genuinely open question. None of these are fatal, but they are the spots a skeptical engineer should push on.

### What supports the claim

- **Scenarios, not lists.** Appendix B walks a real PR through five files, local hooks (~2s), CI (~30s–2min), semantic diff, governance auto-routing, signed merge, and webhook-driven incremental rebuild. Appendix C's rename cascade correctly identifies UUID-identity-plus-alias as the mechanism that keeps the graph stable across rename and separates the optional title-migration PR from the identity-preserving rename commit. These are concrete and load-bearing.
- **TerminusDB steel-man in Appendix D is honest.** It enumerates five specific advantages of TerminusDB (13.5 bytes/triple, three-way graph merge, schema weakening/strengthening) and then names five specific things the files-as-truth pattern delivers that TerminusDB cannot (editor ergonomics, Git ecosystem reuse, signed-commit provenance inheritance, BYO-substrate, tar-based portability). The v3 synthesis (TerminusDB as derived index at top-end scale, not a replacement for the file substrate) is the architecturally right answer and the pack arrives at it without flinching.
- **Ontology matches the prose.** The TTL declares what the main pack promises: `ce:ConceptNote` with the advertised multi-subclass, `owl:equivalentProperty` alignments to SKOS/DC, `rdfs:subPropertyOf prov:wasAttributedTo` on `ce:assertedBy`, and SHACL shapes for `ce:Note`, `ce:ConceptNote`, `ce:AccessNode`, `ce:OntologyClass`. The specimens in Appendix A project into triples that satisfy those shapes.
- **Regime boundaries are named honestly.** Appendix E does not claim the architecture scales arbitrarily. The 5M-node regime is explicitly called a strain and the v3-era fix (multi-repo federation or TerminusDB-as-index) is described. Acknowledging the scale cliff in writing is the opposite of the usual design-doc failure mode.
- **Decisions-recorded section removes a whole class of meeting derailments.** Twelve pre-committed decisions with a single open question is a cleanly framed artifact; most design docs of this kind are an undifferentiated wish-list.

### What undermines it

- **Sizing is unsourced throughout Appendix E.** "50k nodes → 200k–400k triples after inference," "500k nodes → 2–4M triples," "full rebuild tens of minutes at 500k," "sub-50 ms agent query." These are in defensible ballparks for Oxigraph but no benchmark, reference, or measurement is cited. For a design pack whose regime story is load-bearing, this is the biggest evidence gap.
- **The Logseq scale cliff is asserted as fact.** "Known scale cliff around 30k files or 300 MB" in Appendix F is community lore, not a published figure. If the pack's positioning against Logseq hinges on "engineered past the cliff," the cliff should be cited.
- **The concept-document IRI collapse is a real semantic commitment, under-defended.** `ce:ConceptNote rdfs:subClassOf skos:Concept, foaf:Document` is OWL-DL legal but conflicts with how SKOS integrity conditions assume concept and document are distinct (e.g., S37's per-language prefLabel semantics are modeled on concepts, not documents). The pack's acknowledgment of the i18n corner case and the "we'll evolve with backward-compatible axioms" answer is a punt — schema evolution of a foundational identity decision is exactly the thing that does not stay backward-compatible in practice.
- **Checkpoint-plus-replay is handwaved.** Appendix C claims recovery "reduces to seconds" via checkpoint-plus-replay but does not describe the checkpoint format, storage substrate, invalidation rules, or how the replay log is authoritative relative to Git's own log. This is the load-bearing mechanism for the "index is disposable" claim and it's a sentence long.
- **Framing the open question as open when it isn't.** The main pack names the Git-exposure decision as the meeting's purpose, then in the next paragraph signals the expected answer ("Likely outcome worth preparing for: v1 is the tiered model scoped tight"). Either it is the decision or it isn't; telegraphing the answer undercuts the framing and invites the meeting to be a rubber-stamp rather than a decision.
- **"Agent writes on staging, humans merge" is a conservative default, not a protocol.** The pack settles the editing posture but does not specify agent-identity provenance (SPIFFE is mentioned), rate limits on staging-branch PRs, or how a tenant's review capacity is protected from agent-generated PR volume. For a product that bets its trust model on signed-commit attestations, the agent-write protocol deserves more than one paragraph.
- **SLSA/Rekor/gitsign for knowledge assertions is overreach.** These are production supply-chain infrastructure for *software*. The pack assumes enterprises will adopt supply-chain-level signing for *knowledge* contributions authored by business stewards. That is a cultural and tooling adoption the pack does not defend — it is possible but non-trivial, and claiming the architecture "inherits" this trust model from existing enterprise Git assumes a coupling that does not generically hold outside software teams.
- **Minor but real: "40k commits in one PR" in Appendix C.** The rename-migration scenario describes "40k wikilinks rewritten, 40k commits in one PR" where it means 40k edits in one commit. Sloppy phrasing on a load-bearing claim about review simplicity.

### Fouls

- **Unsubstantiated facts stated as evidence**: the sizing numbers throughout Appendix E, the Logseq cliff in Appendix F, and the "~500ms incremental rebuild" in Appendix B. All are load-bearing; none are sourced.
- **Punt dressed as engagement** on the concept-document IRI collapse. The pack names the i18n corner case and then defers to "backward-compatible axioms later," which is not a resolution.
- **Rhetorical pre-answer** on the Git-surface question. Framing it as the meeting's decision while signaling the expected outcome is a goalpost-adjacent move — the reader is offered a choice the author has already made.
- **Scope expansion via supply-chain analogy**: importing the trust model of software SDLC (gitsign/Rekor/SLSA) into knowledge curation as if the coupling is automatic. It isn't.
- **Handwave on checkpoint-plus-replay mechanism** (Appendix C) — the recovery claim rests on a mechanism described in one sentence.

### What would change the verdict

- **Toward "holds":** (1) citable benchmarks for the Appendix E regime numbers — ideally Oxigraph measurements on a 50k- and 500k-node corpus with typical query shapes, plus an incremental-rebuild measurement. (2) A cited reference for the Logseq scale cliff, or a softer claim. (3) A real engagement with the concept-document IRI collapse that either adopts the split (`foaf:primaryTopic`) as the default and defends the collapse as an optimization, or names the specific queries that break under SKOS integrity conditions and shows they don't occur in the target use case. (4) A two-to-three-paragraph specification of the checkpoint-plus-replay mechanism: checkpoint format, cadence, storage, invalidation, and the relationship to the Git log as the authoritative replay source.
- **Toward "does-not-hold":** would require showing that the files-as-truth substrate cannot support one of the claimed scenarios at the claimed scale — e.g., a demonstration that a 500k-node Oxigraph rebuild exceeds the "tens of minutes" budget by an order of magnitude, or that the signed-commit provenance chain breaks under realistic multi-author/agent conditions. The pack is not in that position based on the evidence in the record; it is in "plausible and mostly concrete, but with specific unsourced claims" territory, which is holds-with-caveats.

Files in scope:
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-discussion-pack-enterprise-context-engine-v3.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-pack-appendix-a-file-specimens-v1.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-pack-appendix-b-worked-pr-walkthrough-v1.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-pack-appendix-c-failure-mode-scenarios-v1.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-pack-appendix-d-terminusdb-comparison-v1.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-pack-appendix-e-sizing-and-regimes-v1.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/design-pack-appendix-f-adjacent-tools-positioning-v1.md`
- `/Users/connor.savage/collibra/sauce/docs/research/finchive/ce-ontology-v0.1.ttl`
