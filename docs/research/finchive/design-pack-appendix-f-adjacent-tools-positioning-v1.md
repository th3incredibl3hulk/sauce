# Appendix F — Adjacent Tools Positioning

*Appendix F of the Enterprise Context Engine design discussion pack. How the product is and isn't like tools customers already know: Notion, GitBook, Confluence, Roam, Obsidian, Logseq. Pre-answers the pattern-matching questions the meeting will attract. For the overall architecture, see the main pack (`Design_Discussion_Pack__Enterprise_Context_Engine__v3.md`). For the TerminusDB comparison (which sits in a different corner of the market), see Appendix D.*

---

Customers will pattern-match the product against tools they already know. A one-page map of how this is and isn't like each of them.

**Notion.** Block-oriented, proprietary database, opaque storage, excellent UX. No Git semantics, no portability, no ontology schema. Buyers who love Notion will expect the editing experience to feel that good and will not care about the substrate — until their compliance team asks where the data lives. Our positioning: "Notion-quality editing surface, with a Git substrate your security team can audit." The edit ergonomics bar is set by Notion; meeting it is a product commitment.

**GitBook.** Docs over Git, read-oriented, published rather than operational. Good at rendering, weak at linking semantics (no graph, no typed relations). Our positioning: "GitBook's Git-native substrate, with graph-native structure for agents to query." GitBook solved the human-readable-over-Git problem; we're solving the machine-readable-over-Git problem on the same substrate.

**Confluence.** Page-oriented, weak linking, Atlassian-locked. Smart Links are shallow. Widely deployed. Our positioning: "Confluence for stewards, but with a machine-readable ontology underneath that agents can actually reason over." Not a replacement — a complement, living alongside Confluence deployments and ingesting from them where needed.

**Roam Research.** Block-oriented graph editor, proprietary DataScript DB, no versioning, no ontology schema. Passionate user base, small footprint. Our positioning: "Roam's graph-native editing ergonomics on a persistent, versioned, multi-tenant substrate with actual ontology support." Roam fans are a target persona for the power-user surface.

**Obsidian.** Local-first, filename-keyed, vault-based, plugin ecosystem. No signed provenance, no enterprise access control beyond filesystem, no native ontology schema. Our positioning: "Obsidian-like ergonomics plus the enterprise primitives — UUID identity, signed commits, SpiceDB access control, SHACL shapes." Obsidian sets the power-user expectation; we satisfy it and add the governance layer Obsidian deliberately doesn't have.

**Logseq.** File-backed (markdown or org), DataScript rebuilt at startup, open source. Known scale cliff around 30k files or 300 MB. Our positioning: "Same files-as-truth architecture, engineered past the cliff — persistent incremental index, content-hash rebuild, no startup-time rebuild cost." Logseq is the closest architectural cousin; the differentiation is engineering maturity and enterprise primitives, not thesis.

## Roam Research vs. TerminusDB vs. us, as a triangle

Roam optimizes for human editing ergonomics and abandons both persistence-grade versioning and enterprise primitives. TerminusDB optimizes for graph-native versioning and abandons human editing ergonomics. The files-as-truth pattern attempts the underserved middle: human editing ergonomics plus Git-native versioning, with enterprise primitives added and graph scale limits acknowledged. Whether the middle is defensible is the market question; whether it is buildable is what the research compendium answers in the affirmative.

---

*See also: Appendix D (TerminusDB, the graph-database corner of this triangle); the main pack's decisions-recorded section (which spells out what "enterprise primitives" means in practice).*
