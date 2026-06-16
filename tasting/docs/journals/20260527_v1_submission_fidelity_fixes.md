# V1 Submission Fidelity Fixes — Session Journal

**Date:** 2026-05-27
**Context:** Smoke run `run_e47a9aaa5a44` returned `exec_accuracy = 0.0` and no `retrieval_recall@k`. Full investigation and fix across 8 areas of the BIRD-Interact benchmark package and Tasting core.

---

## Root cause investigation

Prior journal (`20260527_v1_phase0_phase1_verification.md`) attributed the 0.0 score to a Brain KB ingestion mismatch. This session's deeper investigation found the real cause: **wrong docker image**.

The upstream BIRD-Interact ships two Postgres images:
- `bird-interact-postgresql:latest` — LITE/300-task, **obfuscated** LiveSQLBench schema (`plant`, `maintenance`, `performance`, …)
- `bird-interact-postgresql-full:latest` — FULL/600-task, **semantic** BIRD-Interact schema (`plants`, `plant_record`, `operational_metrics`, …)

Our `data/tasks.jsonl` is the 600-task FULL set. Its `sol_sql` fields use the semantic schema. We had the LITE image, so every gold query failed with `relation "plants" does not exist`. The agent's `pred_sqls` actually ran fine (it had learned the obfuscated schema from `get_schema`). The failure was entirely in the evaluator's gold-query execution, not the agent.

Confirmed by reading `eval_output.json` from the smoke run: all 5 tasks showed `sol_sql` failing with relation-not-found errors, not the `pred_sql`.

---

## Fix 1 — Docker image (root cause of exec_accuracy = 0)

**Files:** `infra/docker-compose.yml`, `infra/seed.sh`

- Switched image to `docker.io/shawnxxh/bird-interact-postgresql-full:latest`
- Renamed volume from `tasting_bird_interact_pgdata` to `tasting_bird_interact_pgdata_full` so existing machines pull fresh data rather than reusing the LITE volume
- `seed.sh` was previously cloning `solar_template → solar_panel_template` because the LITE image only ships `solar_template`. The FULL image ships `solar_panel_template` directly. Dropped that clone; now just `createdb --template solar_panel_template solar_panel` if missing.

---

## Fix 2 — retrieval_recall@k not emitted

**File:** `core/orchestrator.py:225`

The orchestrator was reading `task.metadata.get("gold_knowledge_ids")` to get gold KB IDs. Tasks in `data/tasks.jsonl` store this as `external_knowledge` — a list of integers (e.g. `[4, 11, 28]`). Field name mismatch meant `gold_ids` was always empty.

Fix: read `external_knowledge` first with `gold_knowledge_ids` as a fallback (for any future benchmark that adopts the canonical name). Coerce all values to `str` before comparison, since the engine's `knowledge_id_field` extraction always returns strings but task metadata stores integers.

---

## Fix 3 — Budget enforcement (tasks overrunning max_cost_usd)

**File:** `core/runner.py`

The `while` condition checked `total_cost_usd < budget.max_cost_usd` only at the **start** of each turn iteration. A full LLM completion plus all tool calls in that turn ran before the next check. The smoke run showed every task spending ~$1.15 against a declared $1.00 cap.

Fix: check cost immediately after each LLM completion, before dispatching any tool calls. If the budget is already consumed, record the partial turn and break with `_budget_exceeded: true` in the trace. This prevents the tool-call batch from running at all once the budget is gone.

---

## Fix 4 — Paper-mode submission fidelity

To produce numbers comparable to the BIRD-Interact leaderboard, we need the upstream action surface, prompts, and budget formula. Added via `--paper-mode` flag.

### db_exec sidecar extensions (`infra/db_exec/shim.py`)
Added three tools from the paper's 9-action surface that were missing:
- `submit_sql(sql)` — agent's final submission; SAVEPOINT-wrapped like `execute_sql` but semantically distinct. The formatter's `last_sql_wins` logic already captures it correctly since it has a `sql` input field.
- `get_all_column_meanings()` — shorthand for `get_column_meanings` with no table filter
- `get_column_meaning(table, column)` — single-column lookup (cost 0.5 in paper vs 1.0 for full table)

### kb_oracle sidecar (`infra/kb_oracle/shim.py`) — new file
Serves the vendored KB JSONL directly, exposing:
- `get_all_external_knowledge_names()` — returns JSON array of entry names
- `get_knowledge_definition(knowledge_name)` — returns `{knowledge, description, definition}` JSON
- `get_all_knowledge_definitions()` — dumps all entries as markdown

Reads from `data/kb/<TASTING_DB_NAME>/<db>_kb.jsonl`. Used by the noop baseline engine and optionally by `--paper-mode` runs.

### system_prompt_paper.txt — new file
Verbatim ReAct XML template from `bird_interact_agent/experiments/utils/prompts.py:TemplateReActUserBirdInteract` at commit 451fe2c. Includes the full `<thought>/<interaction_object>/<action>` format, the 9-action space documentation, and a toy example interaction. Activated when `--paper-mode` is set; default `system_prompt.txt` is unchanged.

### action_space.json (`eval/vendor/action_space.json`) — new file
Canonical record of the 9 actions, their MCP tool names, interaction objects, and action costs from the Universal Cost Scheme (paper §3.2). Used as documentation; also consumed by future paper-mode budget enforcement.

### Paper-mode budget formula
Budget `B = B_base + 2·m_amb + 2·λ_pat` (B_base=6, λ_pat=6 by default, `m_amb` from `task.metadata["num_ambiguities"]`). Added `paper_mode_B_base` and `paper_mode_lambda_pat` fields to `benchmark.yaml` and to the `benchmark_package.json` schema. Computed per-task in orchestrator and passed as `max_turns` to the runner.

---

## Fix 5 — Vendored KB materials

**Files added:** `data/kb/solar_panel/solar_panel_kb.jsonl` (49 entries), `solar_panel_schema.txt`, `solar_panel_column_meaning_base.json`

Source: local copy at `/sauce/benchmarks/external/bird-interact/raw/solar_panel/` (the KB files are not committed to the upstream GitHub repo — they're distributed via the HuggingFace dataset `birdsql/bird-interact-full`).

KB entry shape: `{"id": <int>, "knowledge": "<name>", "description": "...", "definition": "...", "type": "...", "children_knowledge": -1}`. The `id` field is the integer that appears in `tasks.jsonl["external_knowledge"]` — engine authors must preserve it as the value returned by `knowledge_id_field` for `retrieval_recall@k` to work.

Added `tasting benchmark export-kb <n@v> --db <db> --out <file>` CLI command to make KB export self-service for engine authors.

---

## Fix 6 — Noop baseline engine

To measure the lift from attaching a context engine, we need a baseline run that uses only the benchmark's own KB tools with no retrieval engine.

**Files:**
- `engines/noop.engine.yaml` — sentinel engine with `tool_name: "__none__"` and `mcp_server_url: "__none__"`
- `core/contract.py` — new `is_noop_engine()` function; `validate_engine_against_contract` returns empty failures for noop when `contract.yaml` has `allow_noop_baseline: true`
- `benchmarks/bird-interact@1.0.0/contract.yaml` — added `allow_noop_baseline: true`
- `core/orchestrator.py` — noop path skips `_make_primary_client` entirely; builds `MultiMCPClient` from benchmark sidecars only (with `include_optional=True` so `kb_oracle` is attached)

The `benchmark.yaml` `kb_oracle` entry has `optional: true` so it is skipped on regular (non-noop, non-paper-mode) runs and only attached when needed.

---

## Fix 7 — Schema validation regression

After updating `benchmark.yaml` to add `paper_mode_B_base`, `paper_mode_lambda_pat` (in `budget_policy`) and `optional` (on provided tools entries), `load_benchmark_yaml` threw:

```
ValueError: benchmark.yaml in bird-interact@1.0.0 is invalid:
  $.budget_policy: Additional properties are not allowed ('paper_mode_B_base', 'paper_mode_lambda_pat' were unexpected)
  $.provided_tools[2]: Additional properties are not allowed ('optional' was unexpected)
```

Fix: extended `schemas/benchmark_package.json` to document the three new fields. All existing schema tests continue to pass.

---

## Fix 8 — Infra timing: seed.sh fails on first FULL image boot

**File:** `core/infra.py`

Two related issues:

**Issue A — `_wait_for_healthy` premature return:** The health condition was `Health in ("healthy", "")`. On some Docker versions, before the first healthcheck runs, `Health` is `""` and `State` is `"running"`. The function returned true immediately, before `pg_isready` had ever been called. Changed condition to require at least one service reporting `"healthy"`.

**Issue B — FULL image init takes 60–90 seconds post-pg_isready:** The FULL image runs init scripts for ~22 databases after postgres first accepts connections. `pg_isready` passes once postgres binds the port, but `psql` queries fail with "server closed the connection unexpectedly" while init scripts are still running. Added a retry loop around `seed.sh` execution: up to 18 retries × 5 seconds = 90 seconds, only retrying on connection errors. Prints progress on each retry.

---

## Test additions (98 total, up from 71)

| File | Count | What it covers |
|------|-------|----------------|
| `tests/test_core_runner_budget.py` | 3 | `_budget_exceeded` flag set, no tool calls dispatched when budget hit post-completion |
| `tests/test_core_orchestrator_recall.py` | 7 | Recall math, integer-ID coercion, k-truncation, empty gold returns None |
| `benchmarks/bird-interact@1.0.0/tests/test_kb_oracle.py` | 8 | Load, names list, definition lookup, case-insensitive fallback, all-defs dump, integer ID presence, missing dir |
| `tests/test_core_contract.py` (extended) | 4 | noop passes with `allow_noop_baseline`, fails without, `is_noop_engine` detection |

---

## Security scan

Snyk code scan run on the full tasting directory. All 7 findings (SQL injection, code injection, hardcoded password) are in `eval/vendor/eval_bird_interact_batch.py` and `eval/vendor/postgresql_utils.py` — byte-identical copies of the upstream evaluator at commit 451fe2c. These files are exempt from modification per the cardinal "vendor verbatim" rule. No findings in any new first-party code.

---

## What to expect from the next smoke run

With the FULL image and the fixes above, a 5-task solar_panel run should produce:
- `exec_accuracy > 0.0` (at least some tasks pass — the prior 0.0 was purely a DB schema mismatch)
- `retrieval_recall@5` present in `aggregate.tasting_scores`
- Per-task cost ≤ `$1.00` (budget guard fires after each completion now)
- On first boot: ~60–90 seconds of "postgres still initializing" retries before seed succeeds; subsequent `--keep-infra` runs skip this entirely
