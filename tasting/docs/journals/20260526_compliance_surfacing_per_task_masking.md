# 2026-05-26 — Compliance surfacing, per-task KB masking, and evaluator alignment

## Motivation

Run `run_2026-05-26_095454_ff898bb9` (cell `bird-interact/brain-agentic`) completed
successfully with Brain MCP + `db_exec` + `user_sim` all firing — but every retrieval
metric (R@1/5/10, P@1/5/10, MRR, `gold_seen`, `hops_to_all_kb`) was **0.000 across all
17 tasks**. The operator suspected the evaluators were broken.

Root cause audit identified three problems:

1. **Engine non-compliance (F1)** — `brain-agentic.yaml:47` declares
   `engine.retrieval.id_field: source_document.body.id`, which is correct per the
   engine-agnostic contract. But Brain's MCP `search_notes` currently returns flat
   `{note_id, title, score, snippet, aliases:[...]}` with no `source_document` envelope.
   `_id_field.extract_id` returned `None` for every hit, `retrieved_ids` was empty for
   every task, and **all IR metrics were structurally zero** — silently, with no signal
   in `verdicts.jsonl` or `report.md` that explained why.

2. **KB masking is global-union, not per-task (F4)** — `manifest.json` masked a single
   union of node IDs per database for all tasks in that DB. Paper §3.2 specifies per-task
   `knowledge_ambiguity[*].is_mask` annotations. The union over-masked: tasks like
   `solar_panel_11` became structurally unanswerable (gold formula lived in a node masked
   for this specific task only, not all tasks), and false-confidence was inflated to
   81.2%.

3. **`datasets/bird_interact.py:default_evaluators` mismatch (F2)** — The dataset
   adapter returned `["recall@k", "precision@k", "mrr", "ndcg@k", "kb-coverage"]`,
   omitting `sql-exec`, `column-f1`, and `cost-and-turns`. The cell_loader uses the
   TaskType adapter (`task_types/bird_interact.py`) not the Dataset adapter for the eval
   path, so the run wasn't broken by this, but the wizard setup used the Dataset adapter
   and would have produced misconfigured cells.

---

## Governing principle (load-bearing for all changes here)

**Tasting owns the contract; engines comply or score zero.**

The fix was NOT to revert `id_field` back to `aliases.0` to match what Brain currently
emits. That would bake engine knowledge into harness config — the exact thing the
engine-agnostic contract exists to prevent. The fix is to make non-compliance **fail loud
instead of failing silently**, and to fix the per-task masking so scores are accurate once
Brain does comply.

---

## Changes made

### 1. Engine compliance surfacing (P0a)

**Problem:** hits-with-no-ids disappeared silently into `retrieved_ids=[]` with no
explanation.

**Files changed:**

`harness/runners/_id_field.py`
- Added `extract_ids_with_compliance(hits, id_field, *, engine_id, tool_name)` alongside
  the existing `extract_id`. Returns `(ids, noncompliant: bool)`. When `noncompliant=True`
  (non-empty hit list, all yielded `None`), prints to stderr immediately with engine id,
  tool name, declared `id_field`, and the first hit's top-level keys so the operator can
  diagnose the shape mismatch in the run log.

`harness/runners/base.py`
- Added `noncompliant_retrievals: int = 0` field to `RunnerResult`. Counts how many
  tool-result blocks had this condition.

`harness/runners/claude_agent_sdk.py`
- Added `self._engine_id = engine_cfg.get("id") or "unknown"` to `__init__`.
- Added `noncompliant_retrievals: int = 0` counter in `_query`.
- Replaced the `_extract_ids(raw_content, id_field)` call in the `UserMessage` handler
  with `_extract_ids_with_compliance(raw_content, id_field, engine_id=..., tool_name=...)`
  and increments the counter on non-compliance.
- Added `_extract_ids_with_compliance` module-level wrapper function (delegates to the
  `_id_field` version after parsing the raw text into a hit list via the existing
  `_parse_hits` helper, refactored from the old `_extract_ids` body).
- `_extract_ids` kept as a no-compliance legacy wrapper so call sites outside the runner
  loop are unchanged.
- `noncompliant_retrievals` propagated through the `_query` return dict and into
  `RunnerResult`.

`harness/orchestrator.py`
- After `result = runner.run(...)`, reads `result.noncompliant_retrievals`. If > 0,
  injects `id_field_compliant: 0.0` into `scores` before evaluators run.

`harness/reporters/markdown_leaderboard.py`
- Added `⚠ Engine compliance — id_field contract violation` block rendered before Table 2
  whenever any verdict carries `id_field_compliant == 0.0`. Shows count, affected task ids
  (when ≤ 10), and directs the operator to fix the engine.

**Effect on next run (Brain non-compliant):** `report.md` will show the compliance block
listing all affected tasks. Retrieval metrics stay zero, but the *reason* is now legible.
Brain-side fix required: see "Out of scope / what's left" below.

---

### 2. Per-task KB masking (P1c)

**Problem:** `manifest.json` used `policy: global-union` — same masked IDs for every task
in a database. Paper §3.2 attaches `knowledge_ambiguity[*].is_mask=true` per-task.

**Files changed:**

`harness/datasets/bird_interact.py:_to_task`
- Extracts `per_task_mask: list[int]` from `raw["knowledge_ambiguity"][*]` where
  `ka["is_mask"] == True`, reading `ka["deleted_knowledge"]` as the masked node ID.
- Stores as `task.context["kb_mask"]`.
- Falls back gracefully: tasks with no `knowledge_ambiguity` or no `is_mask=True` entries
  get `kb_mask: []`, equivalent to the old global-union behaviour when the manifest is
  also updated.

`harness/orchestrator.py`
- After `retrieved_ids` is collected (post-runner), reads `task.context.get("kb_mask")`,
  converts to `set[str]`, and filters out masked IDs from `retrieved_ids` before the
  evaluator loop. This is a harness safety net — engines may apply their own filtering,
  but the harness guarantees masked IDs can never inflate recall.

`datasets/bird-interact@1.0.0/manifest.json`
- Updated `knowledge_masking.policy` from `"global-union"` to `"per-task"`.
- The `masked_by_db` dict is retained for reference and for corpus ingestion scripts that
  still need the union mask to filter what gets seeded into Brain.

**Important distinction:** the manifest's `masked_by_db` union is still used by the
corpus seeder (which controls what Brain sees). The harness evaluator now uses per-task
masks from `task.context["kb_mask"]` for IR scoring. The two are consistent: a task's
per-task mask is always a subset of the database-level union.

---

### 3. Dataset default evaluators alignment (P0b)

**File changed:** `harness/datasets/bird_interact.py:88`

Changed from:
```python
return ["recall@k", "precision@k", "mrr", "ndcg@k", "kb-coverage"]
```
to:
```python
return ["sql-exec", "recall@k", "mrr", "column-f1", "cost-and-turns", "kb-coverage"]
```

Matches `datasets/bird-interact@1.0.0/manifest.json:default_evaluators`.

Note: the cell_loader uses `task_types/bird_interact.py:default_evaluators()` (not the
Dataset adapter) for the normal run path — so this bug didn't affect the audited run.
It would have affected any path that called `dataset.default_evaluators` directly, e.g.
the wizard's evaluator selection step.

---

## What was NOT changed (and why)

**`cells/bird-interact/brain-agentic.yaml:47` (`id_field: source_document.body.id`) —
left as-is.** This is the correct Tasting contract. Reverting to `aliases.0` would
be engine-specific knowledge leaking into harness config. Brain must populate
`source_document`.

**`sql_exec.py` reward scoring — already correct.** The q1/q2 NR-like scoring
(`reward = 0.7` for q1-only pass, `1.0` for both) was already implemented. The reporter
already shows Table 1q with q₁/q₂/reward breakdown. No changes needed.

**`budget_policies/bird_interact_a_interact.py` — already correct.** The budget
policy (`B = b_base + 2·m_amb + 2·λ_pat`) was already implemented and firing (traces
show budget events). No changes needed.

**`task_types/bird_interact.py:default_evaluators()` — not changed.** For agentic mode
it returns `["sql-exec", "cost-and-turns", "calibration"]` which is the correct baseline
for the cell_loader path.

---

## Out of scope — what's left for the next agent

### Brain-side compliance (engine ticket, not Tasting)

Brain MCP explore handler must populate the `source_document` envelope on every hit per
journal `20260520_engine_agnostic_retrieval_contract.md`. The Go types already exist
(`SourceDocument` on `ExploreHit`/`SearchResult` in `ship/brain/internal/db/search.go`
and `ship/brain/internal/api/mcp_explore.go`). The binary on `${BRAIN_PROJECT_MCP_URL}`
was either not rebuilt after that journal's changes were committed, or the MCP handler
path returns a different shape than the orchestrator/HTTP path.

Verification: after Brain rebuild, rerun `--cell bird-interact/brain-agentic --limit 3
--q1-only`. Expect:
- `report.md` shows NO compliance block (id_field_compliant violation absent)
- `recall@1/5/10`, `mrr`, `kb_coverage.gold_seen` non-zero on tasks with unmasked gold
  refs (e.g. `solar_panel_18` has `external_knowledge: [30]`, not in the solar_panel
  global-union mask)

### Test coverage for new compliance path

`tests/` has no test for `extract_ids_with_compliance`. Should add:
- Returns `([], True)` when hits are non-empty and id_field doesn't resolve
- Returns `(ids, False)` when hits resolve correctly
- Prints expected stderr message on non-compliance
- `RunnerResult.noncompliant_retrievals` propagates to `id_field_compliant: 0.0` in
  orchestrator scores (integration-level)

### Paper-faithful normalized reward as primary headline metric

The `reward` field (0.7·q1 + 0.3·q2, debug-penalty not yet applied) is computed by
`sql_exec.py` and rendered in Table 1q. It's not yet the primary score driving
`verdict.correct`. The paper uses NR (mean reward across tasks) as its headline number.
To compare against Table 2 in arXiv:2510.05318v3, you'd want to register `reward` as the
primary score for bird-interact cells, or add a separate `mean_reward` aggregate in
the reporter. Currently `correct` = q1 passed (binary exec_accuracy ≥ 1.0).

### Debug retry penalty

`sql_exec.py` computes reward as 0.7 flat for q1-only pass. The paper §4.1 applies a
penalty for debug retries. The penalty constant lives in
`bird_interact_agent/src/` (upstream repo). Until that's read and wired in, NR will
be slightly higher than paper numbers for tasks that required retries.

---

## Verification checklist

```
# 1. Compliance warning fires on non-compliant Brain
tasting run --cell bird-interact/brain-agentic --limit 3 --q1-only
# → report.md shows "⚠ Engine compliance" block
# → verdicts.jsonl has id_field_compliant: 0.0 on affected tasks
# → stderr shows [COMPLIANCE] lines with brain engine id + hit shape

# 2. After Brain rebuild
tasting run --cell bird-interact/brain-agentic --limit 3 --q1-only
# → report.md shows NO compliance block
# → recall@1, mrr non-zero on solar_panel_18 (gold=[30], unmasked)

# 3. Per-task masking: solar_panel_11 has kb_mask=[36,7] in context
tasting run --cell bird-interact/brain-agentic --limit 1 --slice 'task_id=solar_panel_11'
# → task.context.kb_mask == [36, 7]  (check tasks_meta.jsonl)
# → retrieved_ids in verdict doesn't contain '36' or '7'

# 4. Tests still pass
python3 -m pytest tests/ -q
```

---

## Key files touched

| File | Change |
|---|---|
| `harness/runners/_id_field.py` | Added `extract_ids_with_compliance()` |
| `harness/runners/base.py` | Added `noncompliant_retrievals` to `RunnerResult` |
| `harness/runners/claude_agent_sdk.py` | Compliance tracking in `_query`; `_engine_id` on runner |
| `harness/orchestrator.py` | `id_field_compliant` score injection; per-task mask filter |
| `harness/reporters/markdown_leaderboard.py` | Engine compliance block before Table 2 |
| `harness/datasets/bird_interact.py` | `default_evaluators` fix; `kb_mask` in `_to_task` |
| `datasets/bird-interact@1.0.0/manifest.json` | `knowledge_masking.policy` → `per-task` |
