# Appendix C — Failure-Mode Scenarios

*Appendix C of the Enterprise Context Engine design discussion pack. Three operational scenarios walked step-by-step: concurrent edit on the same node, rename cascade across tens of thousands of references, derived-index outage. For the overall architecture, see the main pack (`Design_Discussion_Pack__Enterprise_Context_Engine__v3.md`).*

---

Three scenarios the architecture must survive. Each written as what-actually-happens, step by step, not as a risk bullet.

## Scenario 1 — Concurrent edit on the same node

**Setup.** Human steward Lisa edits `knowledge/concepts/customer.md` to clarify the Prospect boundary. Simultaneously, an agent on the staging branch adds an alias ("Buyer") to the same file, based on signals from a recent customer-support ticket corpus.

**Timeline.**
- T+0 — Lisa pulls `main`, opens the file, starts editing the body prose.
- T+15s — Agent's scheduled batch completes; it pushes commit to branch `agent/alias-enrichment-2026-04-21` and opens a PR modifying the `aliases:` array.
- T+40s — Lisa saves, commits to branch `lisa/prospect-boundary-clarification`, pushes, opens a PR.
- T+60s — Both PRs pass CI independently. Neither references the other.

**Resolution.** The two changes are semantically disjoint: agent touched frontmatter `aliases`, Lisa touched body prose. Standard Git 3-way merge succeeds automatically when the second PR merges. Whichever merges first wins the merge-base position; the second PR auto-rebases cleanly and merges without human intervention on the merge itself (though human review of each PR still happens).

**What if they overlap?** Both edit `aliases`. Textual merge conflict. The PR that merges second shows the conflict in GitHub's UI; the reviewer resolves it manually, knowing both intents because both are in-flight PRs visible in the repo. This is strictly better than the hidden-write problem in a shared-database system, where concurrent writes silently overwrite and only post-hoc audit reveals the conflict.

**What if the conflict is semantic, not textual?** Lisa adds a `narrower` reference to a new concept. Agent adds a `broader` reference that creates a cycle. Textual merge succeeds; SKOS-consistency check in CI fails on the merged result. Second PR is blocked until the reviewer resolves. The graph never enters an inconsistent state because the check runs pre-merge.

**Mitigation at scale.** For nodes with high concurrent-edit rates (rare, but possible), the pattern is CRDT-backed editing sessions (Automerge/Yjs) that snapshot to Git on checkpoint. This is a v2 concern, not a v1 blocker — GitHub itself handles millions of concurrent PRs on shared files without CRDTs.

## Scenario 2 — Rename cascade

**Setup.** A steward renames the `Customer` class to `Account` as part of a terminology alignment with a recent regulatory framework. Forty thousand instance references exist across the repo, split between frontmatter (structured) and body prose (unstructured wikilinks).

**What the UUID discipline already solves.** All frontmatter references to Customer use its UUID (`4b5a6c7d-8e9f-0a1b-2c3d-4e5f6a7b8c9d`). These don't break on rename. The pre-commit hook enforces UUID references in frontmatter; anything else fails validation. This is the core architectural bet: *identity is by UUID, display is by title*.

**What breaks.** Human wikilinks in body prose (`[[Customer]]`) are title-resolved at index time. When the file's `title` changes from "Customer" to "Account", those wikilinks stop resolving cleanly — they point at a title that no longer exists.

**Two mitigations, both supported.**

First, the *alias mechanism*. The renamed file retains "Customer" as an `alias`. Wikilinks resolve against title + aliases; old `[[Customer]]` wikilinks continue to resolve to the same UUID, which now displays as "Account." The alias is added at rename time by the tooling, not by the steward. Zero manual work.

Second, an *optional migration*. A background job scans all body prose for `[[Customer]]` wikilinks and rewrites them to `[[Account]]`, batched as a follow-up PR. The migration is reviewable, revertable, and separate from the rename commit itself. Stewards can choose whether to run it.

**Timeline.**
- T+0 — Steward opens the rename PR. Tool updates `title:`, adds "Customer" to `aliases:`, generates the migration PR as a linked companion.
- T+1min — Rename PR merges. Incremental index rebuild: title changes, 1 triple modified, body wikilinks still resolve via alias.
- T+5min — Migration PR merges (or is left pending for human timing). 40k wikilinks rewritten, 40k commits in one PR, diff shows only `s/[[Customer]]/[[Account]]/g`.

**What's lost.** Nothing permanent. Git history preserves every prior reference form; `git blame` still works; `git bisect` still works. The graph never entered an inconsistent state.

## Scenario 3 — Derived index outage

**Setup.** The Oxigraph-based derived index service crashes at 14:32 UTC. Agents across the tenant are actively querying.

**What stays up.** The Git repository (files are fine). Checkouts (new ones work; existing clones still work). Pre-commit hooks (local; no dependency on the index service). CI for PRs (runs its own throwaway index). Human editing workflows (editors don't depend on the index). Signed-commit history (Rekor is external).

**What goes down.** Agent SPARQL/hypermedia queries against the live graph. Any HATEOAS affordance generation that depends on resolving caller-identity-filtered relationships via the live index.

**Graceful degradation.** The index service maintains periodic checkpoints — the last-known-good state is available as a read replica, lagging by whatever the checkpoint cadence is (target: 5 minutes). Agent queries route to the replica during outage, with a `ce:staleness` annotation in response payloads indicating the lag. Agents with strict freshness requirements (rare; most agent use cases tolerate 5-minute staleness) receive a `503 Service Degraded` and can retry or fail gracefully per their policy.

**Recovery.** Replay from last checkpoint + incremental rebuild from Git log of commits since. For a 50k-node deployment, a cold rebuild is minutes; for 500k, tens of minutes. The checkpoint-plus-replay pattern reduces this to seconds — only the commits since the last checkpoint need reindexing, regardless of total graph size.

**What's lost.** Nothing from the source of truth. The files are intact; history is intact; signed commits are intact. Only the derived index's in-memory state is lost, and it's derived from immutable inputs. This is the architectural advantage of files-as-truth over database-as-truth: the index is disposable, the truth is not.

**Postmortem data.** Full audit trail is in Git log and Rekor. Queries made during the degraded window are logged with their staleness annotations, so downstream analyses can account for it.

---

*See also: Appendix E (scale-regime analysis — rebuild times as a function of node count); Appendix B (the normal, non-failure case of how an edit flows through the system).*
