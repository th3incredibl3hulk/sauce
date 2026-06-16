# 2026-05-24 — PR separation: Tasting harness improvements vs Brain engine changes

## TL;DR

The current branch (`tasting-with-supercharged-retrieval`) mixes two concerns:
(a) genuine improvements to Tasting as an engine-agnostic benchmarking platform,
and (b) changes to Brain's retrieval stack plus the Brain-specific cell configs
that were tuned to reflect Brain's new API contract.

This journal maps every modified file to one of two buckets so they can land in
separate PRs without cherry-pick collisions.

---

## Rule of separation

**Tasting PR:** Any change that makes the _eval system itself_ more correct,
reliable, scalable, or maintainable — regardless of which engine is under test.
No reference to Brain API fields, Brain tool names, or solar_panel corpus
specifics belongs here.

**Brain PR:** Any change that (1) modifies Brain's Go codebase, (2) adapts a
cell YAML or system prompt to Brain's new response contract, or (3) adds
Brain-specific operational tooling.

---

## Bucket A — Tasting-only PR

### Core harness (engine-agnostic improvements)

| File | Change | Reason it belongs in Tasting |
|---|---|---|
| `harness/orchestrator.py` | Task-level concurrency (`concurrent.futures` + `threading.Lock`), per-task `TraceWriter` | Scalability — applies to every cell/engine |
| `harness/orchestrator.py` | `UnboundLocalError` fix: q1 scoring moved before q2 gate | Python scoping bug; crashes any `follow_up` cell regardless of engine |
| `harness/orchestrator.py` | `q1_context` forwarded to q2 runner via `prior_context=` | Multi-turn evaluation feature; engine-agnostic (runner receives context string, not Brain payloads) |
| `harness/orchestrator.py` | Retrieval-only path: was `[h.id for h in hits]`, now uses `extract_id(h, id_field)` + TraceEvent recording | Latent correctness bug present from inception; affects any retrieval-only cell |
| `harness/orchestrator.py` | Verdict field flattening: `db_id`, `difficulty`, `category`, `retrieval_applicable` emitted at top level | Removes the need to join `verdicts.jsonl` against `tasks_meta.jsonl`; analysis ergonomics |
| `harness/runners/base.py` | `RunnerResult.q1_context: str \| None` field; `Runner.run(prior_context=)` param; remove `canonicalizer=` kwarg | Interface cleanup and q2 forwarding; engine-agnostic |
| `harness/runners/claude_agent_sdk.py` | `_build_q1_context()`: reconstructs schema DDL + KB snippets from q1 trace for q2 injection | Engine-agnostic — reads generic `tool_result` events regardless of which MCP server produced them |
| `harness/runners/claude_agent_sdk.py` | Expand `disallowed_tools`: add `Bash`, `Read`, `Write`, `Edit`, `Glob`, `Grep`, `NotebookEdit`, `Monitor`, `Task` | Security hardening — prevents agents from escaping their MCP sandbox; applies to every cell |
| `harness/runners/claude_agent_sdk.py` | Remove `canonicalizer` branch from `_extract_ids`; always use `extract_id(hit, id_field)` | Removes dataset-specific dispatch; `_id_field.py` already supports any depth of nesting |
| `harness/runners/claude_agent_sdk.py` | `_extract_ids` now `str(val)` coercion | Correctness: int values (e.g. `4`) were not stringified before comparison |
| `harness/core/models.py` | `Verdict` fields: `db_id`, `difficulty`, `category`, `retrieval_applicable` | See orchestrator row above |

### Evaluators

| File | Change | Reason |
|---|---|---|
| `harness/evaluators/sql_exec.py` | `[ABSTAIN:` detection → partial reward 0.3, `abstain_rate=1.0` | Engine-agnostic scoring policy: abstain beats confidently wrong. Eliminates the tie that caused agents to always guess. |
| `harness/evaluators/sql_exec.py` | `SQLExecStrictEvaluator` / `sql-exec-strict` alias | Paper-replication cells need a strict evaluator that doesn't apply lenient column-projection widening; alias is engine-agnostic |
| `harness/evaluators/base.py` | Import `sql_failure_kind` in `load_evaluators` | Registers the new taxonomy evaluator so any cell can opt in via `+sql-failure-kind` |
| `harness/evaluators/recall_at_k.py` | Register `recall_at_10` as primary score at priority 6 | Makes recall visible as a headline metric in any retrieval cell |

### Benchmark data / contract

| File | Change | Reason |
|---|---|---|
| `harness/datasets/bird_interact.py` | `refs = [str(r) for r in ...]` (was `f"kb-{r}"`); update `resolve_reference` docstring | Removes harness-invented `kb-` prefix that had no basis in `tasks.jsonl`. Gold refs are now upstream verbatim. Engine compliance is the engine's job. |
| `datasets/transformers/bird_interact.py` | `_collect_masked_ids` + modified `_extract_hkb_jsonl`: honour `knowledge_ambiguity.is_mask=True` at ingest time | Implements paper §3.2/Appendix H correctly. Previously every HKB node shipped regardless of mask — agents bypassed the ambiguity path the benchmark is designed to test. Engine-agnostic: any engine seeded from the rebuilt corpus sees the correct masked corpus. |
| `datasets/transformers/bird_interact.py` | Masking metadata in `_write_manifest` and `canonicalize_summary.json` | Observability: masking policy visible in manifest and corpus hash changes between masked/unmasked builds |
| `datasets/bird-interact@1.0.0/manifest.json` | `reference_id_space: "bird-interact-int-string"`, `knowledge_masking` block | Documents the new gold-ref space and masking policy; any engine building against this manifest sees the new contract |
| `tests/test_bird_interact_loader.py` | `test_gold_references_are_bare_int_strings`, `test_resolve_reference_is_identity` | Updated assertions to match corrected gold-ref format |
| `harness/schemas/cell.schema.v4.json` | `id_field` description updated (mention nested paths, remove `canonicalizer`) | Schema docs now match the generic `_id_field.py` utility; `canonicalizer` removed |

### Baselines / infra

| File | Change | Reason |
|---|---|---|
| `baselines/user_sim/shim.py` | `_STRICT` env flag: disables surface-match pre-filter, dialog-memo shortcut; restores paper's terse UNA text | Paper-faithful user_sim variant for replication cells. Engine-agnostic — any cell can set `TASTING_USERSIM_STRICT=1` |
| `scripts/bird-interact-db/docker-compose.yml` | Mount path: `datasets/bird-interact@1.0.0/databases/` → `datasets/_sources/bird-interact-postgres/` | Corrects the volume mount to the canonical raw-sources path; unrelated to Brain |
| `docs/README.md` | Add link to `tasting_architecture.md` | Documentation pointer |
| `uv.lock` | Dependency updates | Standard lockfile maintenance |

---

## Bucket B — Brain PR

### Brain codebase (`ship/brain/`)

All `ship/brain/` changes belong in the Brain PR. Summary:

| Area | Files | What changed |
|---|---|---|
| BM25 fix | `db/explore.go` | `plainto_tsquery` → OR candidate set + CASE-based AND prioritisation; `ts_rank_cd` flag 1 |
| FTS health | `db/health.go` (new), `server/server.go` | `CountNullFTS` + `FTSNullCountByType`; startup WARN log; per-type fts null logging |
| BM25 regression guard | `db/hybrid_search_bm25_test.go` (new) | Integration test: seeds a note, verifies `maxScore > 1/61` |
| FTS migration | `migrations/00020_notes_fts_index.sql` (new) | `fts GENERATED ALWAYS AS ... STORED` column + GIN index |
| Auto-migrate env | `../.envrc.example`, `../Makefile` | `BRAIN_AUTO_MIGRATE=true` in dev env; `make dev` self-heals on fresh DB |
| Edge filter | `db/explore.go`, `api/notes.go` | `ListLinksFromInProject` gains `includeRelTypes`; `follow_links` excludes `ce:extractedFrom` by default |
| `list_kb_concepts` | `api/mcp_explore.go`, `db/notes.go`, `api/explore_types.go`, `api/notes.go` | New MCP tool mirroring paper's `get_all_external_knowledge_names()` |
| ts_headline snippets | `db/explore.go`, `api/explore_types.go`, `api/mcp_explore.go` | Query-anchored snippets replace naive rune truncation |
| `source_document` contract | `api/explore_types.go`, `api/search.go`, `db/search.go`, `api/explore.go`, `api/mcp_explore.go` | Every hit carries upstream `ce:Page` inline; `Body: ParseBodyJSON(raw)` |
| Decision-support fields | `api/explore_types.go` | `match_signal`, `definition_present` on `ExploreHit` (W2 workstream) |
| Debug endpoint | `api/debug_retrieval.go` (new), `api/router.go` | `GET /v1/projects/{pid}/debug/retrieval` — BM25 health probe |
| Test stubs | `api/notes_harness_test.go`, `api/mcp_explore_test.go`, `api/search_test.go`, `db/search_test.go` | Fake/noop store updates + new contract tests |

### Brain-specific Tasting cell configs and system prompts

These files live in `tasting/` but their content is specific to Brain's new API
contract. They should travel with the Brain PR, not with Tasting improvements.

| File | Why Brain PR, not Tasting PR |
|---|---|
| `cells/bird-interact/brain-agentic.yaml` | `id_field` changed to `source_document.body.id` — Brain API contract. `+sql-failure-kind` added to analyse Brain-specific failure modes. |
| `cells/bird-interact/brain-retrieval-only.yaml` | Same `id_field` update |
| `cells/bird-interact/brain-agentic-paper.yaml` (new, untracked) | Brain-only A/B cell for paper-prompt comparison |
| `harness/system_prompts/bird_interact_agentic.md` | Rewritten to reference Brain-specific API fields: `match_signal`, `definition_present`, `score≥0.03`, `list_kb_concepts()`, `source_document`. Worked example uses `tempcoeff = -0.446` from the solar_panel corpus. Engine-agnostic rules (colloquial trigger, abstain) are embedded but not extractable without rewriting the file. |
| `harness/system_prompts/bird_interact_agentic_paper.md` (new, untracked) | Brain paper-replication prompt; only meaningful with a Brain-backed cell |
| `harness/setup/bird_interact.py` | Added Brain-specific re-seed guidance: "masked KB nodes change between builds… drop the Brain project and re-create before re-seeding… distill cache". The first sentence was already Brain-specific; new lines add Brain operational detail. |
| `docs/journals/20260521_brain_retrieval_v3_foundation.md` (untracked) | Brain workstream journal |
| `docs/journals/20260521_brain_retrieval_recovery_fixes.md` (untracked) | Brain recovery journal |
| `docs/journals/20260521_brain_retrieval_rework_slim_hits_rrf.md` (untracked) | Brain rework journal |
| `docs/journals/20260521_brain_retrieval_smoke_regression.md` (untracked) | Brain regression post-mortem |
| `docs/journals/20260521_brain_retrieval_v3_1_w2_w3_w4.md` (untracked) | Brain v3.1 journal |

The journal `20260520_engine_agnostic_retrieval_contract.md` (untracked) describes
both the Tasting-side gold-ref fix and the Brain-side `source_document` struct. It
should travel with the Brain PR since the motivation was Brain's API; the Tasting
side is captured in the commit message and tests.

---

## Files that need splitting (mixed content, no clean file boundary)

### `harness/system_prompts/bird_interact_agentic.md`

The rewrite contains two classes of content:

- **Engine-agnostic evaluation guidance** (belongs in any engine-neutral prompt):
  - Colloquial/qualitative term → `ask_user` trigger
  - KB-trust principle ("do not override with physical intuition")
  - Abstain rule ("emit `[ABSTAIN:...]` instead of guessing")

- **Brain-specific content** (belongs only in a Brain cell prompt):
  - `list_kb_concepts()` tool description and "call this first" instruction
  - `match_signal`, `definition_present`, `score≥0.03` decision shortcut
  - `source_document` reference in tool description
  - `tempcoeff = -0.446` worked example (solar_panel corpus datum)

The cleanest resolution: put the full rewritten prompt in the Brain PR as-is.
If a future engine gets its own cell it will get its own system prompt anyway.
Do not attempt to partially revert for the Tasting PR.

### `harness/setup/bird_interact.py`

The added lines are Brain-specific guidance. Revert to the previous single-line
message for the Tasting PR:
```python
print("  brain: seed your own Brain instance before running — tasting does not manage Brain ingestion")
```
The four-line Brain re-seed instruction ships with the Brain PR.

---

## Separation summary

```
Tasting PR
├── harness/orchestrator.py          (concurrency, q2 fix, q1-context, retrieval-id fix, verdict flatten)
├── harness/runners/base.py          (q1_context field, prior_context param, remove canonicalizer)
├── harness/runners/claude_agent_sdk.py  (q1_context build, disallowed_tools hardening, remove canonicalizer)
├── harness/evaluators/sql_exec.py   ([ABSTAIN] partial reward, sql-exec-strict)
├── harness/evaluators/base.py       (sql_failure_kind import)
├── harness/evaluators/recall_at_k.py (recall_at_10 primary score)
├── harness/core/models.py           (Verdict field flattening)
├── harness/schemas/cell.schema.v4.json  (id_field description, remove canonicalizer)
├── harness/datasets/bird_interact.py (bare int refs, remove kb- prefix)
├── harness/setup/bird_interact.py   (revert to single-line Brain message)
├── datasets/transformers/bird_interact.py  (KB masking — paper §3.2)
├── datasets/bird-interact@1.0.0/manifest.json  (knowledge_masking, reference_id_space)
├── tests/test_bird_interact_loader.py  (updated assertions)
├── baselines/user_sim/shim.py       (_STRICT mode)
├── scripts/bird-interact-db/docker-compose.yml  (mount path fix)
├── docs/README.md                   (architecture diagram link)
└── uv.lock

Brain PR
├── ship/.envrc.example
├── ship/Makefile
├── ship/brain/internal/**           (all Brain Go changes — BM25, edge filter, source_document,
│                                     list_kb_concepts, ts_headline, debug endpoint, tests)
├── ship/brain/migrations/00020_notes_fts_index.sql
├── cells/bird-interact/brain-agentic.yaml        (id_field, +sql-failure-kind)
├── cells/bird-interact/brain-retrieval-only.yaml (id_field)
├── cells/bird-interact/brain-agentic-paper.yaml  (new)
├── harness/system_prompts/bird_interact_agentic.md   (Brain-specific rewrite)
├── harness/system_prompts/bird_interact_agentic_paper.md  (new)
├── harness/setup/bird_interact.py   (4-line Brain re-seed guidance, reverted in Tasting PR)
└── docs/journals/20260520_engine_agnostic_retrieval_contract.md
    docs/journals/20260521_brain_retrieval_*.md
```

---

## Notes on ordering

The Tasting PR **must land first** (or be independent of) the Brain PR:
- The gold-ref format change (`kb-{N}` → bare int strings) is a Tasting-side change.
- Brain cells that use `id_field: source_document.body.id` depend on it being correct,
  but the Brain cell YAML files travel with the Brain PR, so there is no ordering
  constraint at the file level.
- Both PRs are safe to merge independently: Tasting doesn't call Brain APIs,
  and Brain doesn't import Tasting code.
