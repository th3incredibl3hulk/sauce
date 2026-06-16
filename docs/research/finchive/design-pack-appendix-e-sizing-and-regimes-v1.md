# Appendix E — Sizing and Regime Boundaries

*Appendix E of the Enterprise Context Engine design discussion pack. Three scale regimes with concrete numbers. Which derived-index technology serves which regime; where the architecture strains. For the overall architecture, see the main pack (`Design_Discussion_Pack__Enterprise_Context_Engine__v3.md`). For the TerminusDB alternative that re-enters at the top end, see Appendix D.*

---

Three regimes, defined by scale. The architecture runs comfortably in two of them and strains in the third.

## Regime A — Mid-size enterprise: ~50,000 nodes

Typical profile: a mid-size bank, a regional insurer, a mid-market SaaS company with a mature data function. Roughly 10k concept nodes (the glossary), 20k instance nodes (data products, reports, dashboards, models), 20k policy and relationship nodes. After inference, ~200k-400k triples.

Storage: ~100 MB of markdown. Fits Git without LFS. Checkout time negligible. Full index rebuild on cold start: under a minute with SQLite as the derived store, seconds with Oxigraph. Incremental commit-to-query latency: sub-second. Agent query latency: sub-50 ms for typical ontology traversal.

No meaningful scale concern in this regime. SQLite is sufficient as the derived index for simple queries; Oxigraph is recommended for any non-trivial SPARQL. This is the PoC target and the early-customer target.

## Regime B — Large enterprise: ~500,000 nodes

Typical profile: a global financial institution, a Fortune 100 manufacturer, a major insurer. Roughly 50k glossary, 200k instance, 250k policy and relationship. After inference, ~2-4M triples.

Storage: ~1 GB of markdown. Git handles it, but repo operations (clone, log, grep) get slower. Consider splitting into multiple repos along domain lines — one for core ontology, one per business unit for instance data. Full rebuild on cold start: tens of minutes. Incremental commit-to-query: still sub-second. Agent query latency: tens of milliseconds on Oxigraph with appropriate indexes; SQLite is out of regime.

This is the upper end of what the architecture handles without reconsidering substrates. Index replicas and checkpoints become essential for outage tolerance.

## Regime C — Mega-enterprise: 5M+ nodes

Typical profile: the largest global banks, the largest tech companies, very large governments. Tens of millions of triples after inference. Storage in the tens of GB range for the markdown alone.

This regime strains the file-as-truth pattern meaningfully. Full rebuild times become intolerable (hours). Git operations on a single repo become painful. The honest answer is one of two adaptations: *multi-repo federation* (split into dozens of repos, one per business domain, with a cross-repo index layer) or *hybrid substrate* (files-as-truth for the ontology and curated knowledge, a graph-native DB like TerminusDB as the source of truth for the instance layer, with the ontology layer governing the instance layer through schema references). The second is the architecturally cleaner move at this scale and is worth designing the v1 format to allow.

## What the meeting should take from this

The regime matters for two decisions: which derived-index technology to build v1 around (Oxigraph, almost certainly, because it covers regimes A and B without reconfiguration) and whether to invest early in the multi-repo federation pattern (probably not for v1 — design for it, but don't build it until a design partner needs it). The regime C answer is a v3 problem; naming it now prevents architecture debt that compounds.

---

*See also: Appendix D (where TerminusDB fits in the scale story); Appendix C (how the index-rebuild numbers here affect failure recovery time).*
