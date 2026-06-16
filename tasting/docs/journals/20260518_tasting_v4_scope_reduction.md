# Tasting v4 — Scope reduction, manifest-driven cells, schema fork cleanup

**Date:** 2026-05-18
**Branch:** `feat/collibra-connector`
**Scope:** Platform-wide refactor — datasets, cells, harness, setup classes

---

## Motivation

Over 16 waves the harness had accreted five classes of brittleness:

1. **Out-of-scope datasets** — hotpotqa, wixqa, solar-panel-md, tau-bench-banking, and four tau2 domains (airline, retail, telecom, mock) were maintained but never drove a real experiment. Their transformers, adapters, and cells added noise and broke whenever an upstream changed.
2. **Markdown corpus derivation in tasting** — `bird_interact.py` and `tau2.py` transformers wrote derived markdown from upstream JSON. This was content authoring, not benchmark integration, and meant tasting owned a transformation step that belonged to the user.
3. **Brain seeding inside the eval harness** — `_brain_seed.py` + per-bench `_seed_brain()` paths in three setup files. Eval and engine configuration were mixed, making it impossible to separate "what does the model know?" from "how do we measure it?".
4. **Schema v2/v3 forks** — orchestrator, cli, and placeholders each had `isinstance(corpus, dict)` branches, `cell.interaction` vs `cell.budget_policy` forks, and v2 tool-binding paths. Five separate check points, growing with every schema iteration.
5. **Cell duplication** — 10 tau2 cells differed only by domain string; `task_type`, `corpus`, and `evaluators` were repeated in every cell instead of living in the manifest.

---

## What shipped

### Scope reduced to 3 benchmark families

**Kept:**
- `bird-interact@1.0.0` — full BIRD-Interact paper protocol (BI + DM tasks, user_sim, q₂)
- `tau2-banking-knowledge@v1.0.0` — banking_knowledge domain only
- `text-to-sql-collibra@0.1.0` — Collibra + Redshift live-API scenario ladder

**Deleted (datasets):**
- `datasets/solar-panel-md@1.0.0/` — derived markdown corpus; users author their own
- `datasets/tau-bench-banking@1.0.0/` — V0 synthetic placeholder, supplanted by tau2
- `datasets/tau2-mock@17e07b1/` — non-banking tau2 domain
- Transformers: `datasets/transformers/hotpotqa.py`, `wixqa.py`, `solar_panel_finch.py`

**Deleted (baselines):**
- `baselines/bm25/`, `baselines/vector/`, `baselines/hybrid/` — unused by any live cell
- `baselines/tau_bench_banking/` — V0 placeholder, no current cell

**Deleted (harness):**
- `harness/datasets/hotpotqa.py`, `wixqa.py`, `tau_bench_banking.py`
- `harness/task_types/qa.py` — no QA benchmarks remain
- `harness/setup/_brain_seed.py` — Brain seeding no longer tasting's concern
- `harness/system_prompts/ontology_rag.md`, `plain_search.md` — orphaned

**Deleted (cells):**
- `cells/tau2/` — all 10 cells (airline×2, mock×2, retail×2, telecom×2, banking_knowledge×2)
- `cells/tau-bench-banking/tau-bench-banking-agentic.yaml`
- `cells/example.yaml`
- `cells/text-to-sql-collibra/bash-agentic.yaml` — floor cell not in the final inventory
- `cells/text-to-sql-collibra/mtm-baseline.yaml` — sweep manifest, not a cell

### Cell inventory (12 cells, down from 22)

```
cells/bird-interact/
  grep-retrieval-only.yaml    # free deterministic floor
  bash-agentic.yaml           # bash + user_sim + db_exec sidecars
  brain-agentic.yaml          # Brain HTTP + user_sim + db_exec sidecars
  brain-retrieval-only.yaml   # Brain retrieval floor

cells/tau2-banking-knowledge/
  grep-retrieval-only.yaml
  bash-agentic.yaml
  brain-agentic.yaml

cells/text-to-sql/
  grep-retrieval-only.yaml    # sanity floor for any T2SQL dataset

cells/text-to-sql-collibra/
  redshift-agentic.yaml       # S1: Redshift only
  collibra-agentic.yaml       # S2: + Collibra navigation
  collibra-with-skill-agentic.yaml  # S3: + static analyst skill
  collibra-with-brain-agentic.yaml  # S4: + Brain dynamic retrieval
```

All cells are schema_version: 4 and no longer declare `task_type` — it is read from the manifest.

### Manifest-driven cell loading

`harness/cell_loader.py` now loads the dataset manifest for every v4 cell and derives:
- `task_type` from `manifest.task_type` (eliminating the per-cell field)
- `corpus` default from `manifest.corpus.{kind,path}` when the cell omits it
- Default evaluators from `manifest.evaluators.{retrieval_only,agentic}`
- sql-exec DSN binding from `manifest.evaluator_config["sql-exec"]` (replaces the hardcoded `_DATASET_DSN_MAP` in `sql_exec.py`)

Three manifests upgraded to schema v4:
- `bird-interact@1.0.0/manifest.json` — `evaluator_config.sql-exec` with `dsn_env: TASTING_DB_DSN`, `per_task_db_field: selected_database`, `db_template_suffix: _template`; `holdout: {sha256_mod100, 30}`; `corpus: {kind: directory, path: corpus/hkb_json}`
- `text-to-sql-collibra@0.1.0/manifest.json` — `corpus: {kind: live-api, path: null}`; `evaluator_config.sql-exec` with `dsn_env: TASTING_REDSHIFT_DSN`
- `tau2-banking-knowledge@v1.0.0/manifest.json` — new directory; `corpus: {kind: directory, path: corpus}`; `evaluators: {retrieval_only: [recall@k, precision@k, mrr, kb-coverage], agentic: [task-success, tau2-pass, cost-and-turns, calibration]}`

### Schema v2/v3 fork removal

Five forks eliminated across three files:

**`harness/orchestrator.py`**
- `_corpus_raw if isinstance(_corpus_raw, str) else ...get("source")` → `corpus_path: str | None = cell.get("corpus")`
- `interaction_cfg = cell.get("interaction") or {}` v2 nested budget reading → dropped; only reads `cell.budget_policy` / `cell.budget_overrides`
- `_corpus_raw.get("kind") if isinstance(_corpus_raw, dict) else None` → `corpus_kind=None` (kind not stored in v4 cells)
- v2 tools-block retrieval path (static `search_binding.get("name")`) → dropped; always uses `_discover_search()` (renamed from `_v3_search`)
- Stale `mode = "agentic" if ... else cell.get("mode", "retrieval-only")` → `mode = "agentic" if cell.get("runner") else "retrieval-only"`

**`harness/cli.py`**
- `_validate_schema()` → no longer auto-selects v2/v3 schema files; uses `cell.schema.v4.json` only
- `_validate_evaluator_compat()` → `corpus_kind=None` (v4 cells don't carry corpus.kind)
- `_corpus_kind()` in sweep → constant `"unknown"` (no dict-style corpus)
- `migrate` subparser + `cmd_migrate()` → removed
- `_import_all_setups` skip list → removed `_brain_seed.py` (already deleted)
- Prefix fallback comment updated: `tau2-banking-knowledge → tau2`

**`harness/core/placeholders.py`**
- `build_cell_variables()` → dropped `isinstance(corpus, dict)` v2 branch entirely

### Brain seeding removed from tasting

All three setup classes (`bird_interact.py`, `tau2.py`, `text_to_sql_collibra.py`) stripped of:
- `_seed_brain()` methods (imported the deleted `_brain_seed` module)
- `seed_engine("brain")` dispatch to `_seed_brain`
- Brain env var exports (`TASTING_ENGINE_BRAIN_URL/TOKEN/TENANT`)
- Brain prereq checks

`seed_engine("brain")` now prints: "seed your own Brain instance before running — tasting does not manage Brain ingestion."

### Setup classes updated

**`bird_interact.py`:**
- Removed bm25/vector/hybrid from `seed_engine()` and `env_exports()`
- Fixed bash corpus path: `corpus/markdown` → `corpus/hkb_json/solar_panel` (markdown derivation is removed)
- `cell_template()` emits schema v4 without explicit `task_type`

**`tau2.py`:**
- `KNOWN_DOMAINS` reduced to `["banking_knowledge"]`
- `cell_template()` emits schema v4 with `dataset: tau2-banking-knowledge@v1.0.0` (hyphen, not underscore) and no `task_type`

**`text_to_sql_collibra.py`:**
- Removed Brain prereq check block, `_seed_brain()`, brain env vars from `env_exports()`
- Removed unused `Any`, `urlparse` imports
- `cell_template()` emits schema v4

---

## Before / after at a glance

| Metric | Before | After |
|---|---|---|
| Dataset families | 8 (hotpotqa, wixqa, solar-panel, tau-bench-banking, 4 tau2 domains, bird-interact, text-to-sql) | 3 |
| Active cells | 22 | 12 |
| Schema forks in orchestrator | 4 | 0 |
| Brain seeding methods in setup classes | 3 × `_seed_brain()` | 0 |
| `_DATASET_DSN_MAP` in sql_exec.py | hardcoded 1-entry map | manifest-driven |
| `task_type` declared in cell YAML | required in every cell | derived from manifest |

---

## What this does NOT change

- MCP-only engine contract (unchanged)
- Verdict / run-record JSON shapes (unchanged)
- CLI verbs: `ingest`, `validate`, `run`, `run-sweep` (unchanged)
- Anthropic SDK runner internals (unchanged)
- Any live benchmark data or corpus files in the three active datasets

---

## Follow-up items (not done)

| Item | Notes |
|---|---|
| Phase 2: encapsulate task-type behavior | Move `orchestrator.py:380-434` (q₂ follow-up) into `BirdInteractTaskType.run_post_pass()`. Move task_files mapping into `BirdInteractTaskType.build_task_files()`. Create `Tau2BankingKnowledgeTaskType`. |
| Phase 2: manifest-driven sql-exec DSN | `evaluators/sql_exec.py` still has per-dataset dispatch; manifests now carry `evaluator_config.sql-exec` but the evaluator doesn't read it yet. |
| Phase 3: strip markdown derivation | `datasets/transformers/bird_interact.py` still writes `corpus/markdown/`. Drop `_node_to_md`, `_generate_markdown`, `_slug` (lines 170-253). |
| Phase 3: tau2 transformer banking-only | `datasets/transformers/tau2.py` still processes all 5 domains. Reduce to banking_knowledge, drop `documents/*.json → documents/*.md` conversion. |
| New example.yaml | Deleted the old one; a v4 minimal documented reference cell should be written. |
