# Appendix D — Why Not Just Use TerminusDB

*Appendix D of the Enterprise Context Engine design discussion pack. A steel-manned answer to the question every skeptical engineer will ask first. For the overall architecture, see the main pack (`Design_Discussion_Pack__Enterprise_Context_Engine__v3.md`). For related scale-regime analysis, see Appendix E.*

---

The first skeptical engineer in the room will ask this. The answer deserves its own appendix.

## What TerminusDB does well

Native graph version control with Git-like branch, merge, diff, push, pull. Delta-encoded succinct data structures that store ~13.5 bytes per triple — an order of magnitude tighter than text-based RDF. Scale well beyond where markdown-as-truth strains (tens of millions of triples, comfortably). Three-way merge of structured graph data, which the files-as-truth pattern explicitly does not solve natively. Schema weakening and strengthening operations across branches, which are genuine research contributions. Working product, not a research prototype.

## Where the pitch ends

TerminusDB is optimized for the case where *the graph is the product* and humans interact with it through a query interface or an API. The files-as-truth pattern optimizes for the case where *the files are the product* and humans interact with them through the editor they already use. These are different optimization targets with different wins.

## Five things TerminusDB cannot deliver that the files-as-truth pattern does

**Editing ergonomics.** Every text editor, IDE, grep, ripgrep, sed, awk, and LSP already works on markdown. Every engineer in the room can open a file and edit it. TerminusDB editing requires a client — either its own tooling or an API call. Business stewards cannot be handed a TerminusDB instance and expected to feel at home. The whole product's human surface would require custom UI, against a market where Obsidian, Notion, Confluence, and GitBook set the expectation for what knowledge editing *feels like*.

**Git ecosystem reuse.** GitHub, GitLab, Azure DevOps, Bitbucket — the entire enterprise SDLC infrastructure — handles review, CI, signed commits, CODEOWNERS, branch protection, audit log, and provenance. TerminusDB has its own tooling for these concerns, but it's isolated from the tooling enterprises already own, audit, and trust. A TerminusDB deployment is another system to secure and govern; a Git-based deployment inherits the governance the customer already has.

**Signed-commit provenance.** Gitsign + Rekor + SLSA attestations are production-grade supply-chain infrastructure, already deployed by organizations the Context Engine would sell to. Every knowledge assertion carries the same cryptographic trust guarantees as the organization's software supply chain. TerminusDB has no equivalent — its internal audit is a database feature, not a supply-chain feature.

**BYO-substrate.** An enterprise that doesn't want to run a new database can say so, point at their existing Git host, and accept the Context Engine's writes to a repo they already own. The trust model becomes "this is our repo; we can audit every change; we can revoke the deployment's credentials any time." A TerminusDB deployment requires the enterprise to run a new stateful service, which some will accept and many will not.

**Portability under adversarial conditions.** `tar czf knowledge.tgz vault/` is a complete export. The customer can walk at any time with full fidelity. A TerminusDB export is possible but is a database operation, not a file operation. For regulated industries (the Context Engine's primary buyer), exit clauses that demand "portable, open-format, no-vendor-tooling-required" extracts are common. Files-as-truth satisfies this by construction.

## The honest synthesis

TerminusDB isn't worse; it's targeting a different product. It is also not an either/or. For a deployment that outgrows the files-as-truth scale envelope (beyond ~5M nodes, where the index rebuild window stops being tolerable), TerminusDB is a defensible *derived index* rather than a replacement for the file substrate. The files remain the truth; TerminusDB becomes the query-serving layer that Oxigraph handled at smaller scale. This keeps the editing ergonomics, the Git ecosystem, the signed-commit provenance, and the portability, while adding TerminusDB's indexing and merge capabilities at the scale they're designed for.

The v1 answer to "why not TerminusDB": wrong optimization target for the human-and-Git surface we're selling. The v3 answer to "why not TerminusDB": actually yes, as the index layer for the top end of the scale range. The meeting should be clear-eyed that v1 and v3 are not the same product.

---

*See also: Appendix E (scale regimes — where TerminusDB re-enters the architecture); Appendix F (how the product positions against other adjacent tools in the knowledge-editing market).*
