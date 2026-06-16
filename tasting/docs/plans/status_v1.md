# Tasting V1 — Status

> **Last updated:** 2026-05-28 (PR review fixes: reproducibility, safety, tests)
> **Author:** erkan.turut@collibra.com
> **Plan:** [plan_V1.md](plan_V1.md)

---

## Phase 0 — Schemas and Interfaces `DONE`

**Goal:** Define all V1 interfaces before writing any implementation. Nothing ships without a schema.

### Deliverables

#### JSON Schemas (`schemas/`)

| File | Schema | Status |
|---|---|---|
| `schemas/trace_v1.json` | TastingTrace — every MCP call recorded per task (Appendix A) | Done |
| `schemas/verdict_v1.json` | Verdict — merged benchmark + Tasting scores per task (Appendix D) | Done |
| `schemas/run_report_v1.json` | RunReport — aggregate of all verdicts in a run (Appendix E + `schema_version: 1` added) | Done |
| `schemas/engine_declaration.json` | tasting.engine.yaml — engine compliance declaration (Appendix B) | Done |
| `schemas/benchmark_package.json` | benchmark.yaml — benchmark package metadata (§4.1) | Done |

All schemas are Draft-07 (`$schema: http://json-schema.org/draft-07/schema#`), matching the appendices verbatim. One intentional drift from the plan: `run_report_v1.json` adds `schema_version: const 1` (Appendix E shows only an example instance, not a schema; the field was added for forward-compatibility parity with Trace and Verdict — user-approved).

#### Core validator module (`core/`)

| File | Purpose | Status |
|---|---|---|
| `core/__init__.py` | Establishes `tasting.core` namespace (off-limits to benchmark-specific code) | Done |
| `core/schemas.py` | `load_schema`, `load_instance`, `validate`, `format_errors` | Done |

`core/schemas.py` public surface:
- `SCHEMA_REGISTRY` — short name → filename map for all five schemas
- `load_schema(name)` → `dict` — resolves short name or filesystem path; clear `KeyError` listing valid names on miss
- `load_instance(path)` → `(dict, fmt)` — JSON or YAML, decided by extension
- `validate(name, instance)` → `list[ValidationError]` — uses `Draft7Validator.iter_errors`; empty list on success
- `format_errors(errors, path)` → `str` — one line per error with `field/path: message` format

#### CLI subcommand

| Command | Status |
|---|---|
| `tasting schema validate <schema> <file>` | Done |

Wired as a new `schema_app` Typer sub-app in `harness/cli.py` (one additive block; no V0 code touched). Accepts a short registry name or a filesystem path to a schema file. Exits 0 on success, non-zero with field-level error messages on failure.

#### Example engine declaration

| File | Status |
|---|---|
| `examples/tasting.engine.yaml` | Done — validates cleanly against `engine_declaration.json` |

#### Test suite

| File | Tests | Status |
|---|---|---|
| `tests/test_v1_schemas.py` | 24 passing | Done |

Test matrix:
- `test_schema_loads[*]` (×5) — each schema file parses and passes `Draft7Validator.check_schema`
- `test_*_positive` (×5) — Appendix example instances validate without errors
- `test_trace_missing_required_task_id` — missing required field fails
- `test_verdict_invalid_status` — enum violation fails
- `test_engine_declaration_strict_no_extra_properties` — `additionalProperties: false` enforced
- `test_engine_declaration_retrieval_requires_knowledge_id_field` — role-level required field enforced
- `test_run_report_bad_variance_value` — variance enum enforced
- `test_benchmark_package_bad_name_uppercase` — name pattern enforced
- `test_benchmark_package_bad_eval_commit` — commit hash pattern enforced
- `test_load_instance_json` / `test_load_instance_yaml` — both formats parse correctly
- `test_cli_validate_success` — CLI exits 0 on valid input
- `test_cli_validate_failure` — CLI exits non-zero on invalid input
- `test_cli_unknown_schema_name` — CLI exits non-zero and lists all valid names

V0 test suite (`tests/test_schemas.py`, 4 tests) continues to pass unchanged.

### Done criteria from plan

> All schemas are in `tasting/schemas/` with JSON Schema validation. A schema validator CLI (`tasting schema validate`) can validate any artifact against its schema.

Met. Every schema is in place, the validator CLI works, and the test suite covers valid instances passing and invalid instances failing with clear messages.

---

## Phase 1 — First Benchmark End-to-End (BIRD-Interact) `DONE`

**Target:** `tasting run --benchmark bird-interact@1.0.0 --slice solar_panel --engine ./examples/tasting.engine.yaml --tasks 5` completes end-to-end and writes traces + verdicts + a run report that validates against `run_report_v1.json`.

### Deliverables

#### Core modules (`core/`)

| File | Purpose | Status |
|---|---|---|
| `core/task.py` | `TastingTask` frozen dataclass — benchmark-agnostic task type | Done |
| `core/package.py` | `find_package`, `load_benchmark_yaml`, `load_contract`, `load_slices`, `load_tasks`, `compute_infra_state_hash` | Done |
| `core/contract.py` | `validate_engine_against_contract(engine_decl, contract) -> list[str]` | Done |
| `core/infra.py` | `bring_up`, `tear_down`, `_wait_for_healthy` — docker compose lifecycle | Done |
| `core/runner.py` | `run_task` — generic Anthropic API agent loop with MCP tool calls, jmespath knowledge_id extraction, budget enforcement | Done |
| `core/evaluator.py` | `run_evaluator` — per-task formatter invocation, `uv run` subprocess, `eval_output.json` parsing → Verdict dicts | Done |
| `core/tasting_evaluators.py` | `retrieval_recall_at_k`, `cost_and_turns` | Done |
| `core/reporter.py` | `build_run_report`, `print_summary_table`, `diff` | Done |
| `core/orchestrator.py` | `cli_run`, `cli_diff`, `cli_engine_validate` — wires the full lifecycle | Done |

#### Benchmark package (`benchmarks/bird-interact@1.0.0/`)

| File | Status |
|---|---|
| `benchmark.yaml` — validates against `schemas/benchmark_package.json` | Done |
| `contract.yaml` — retrieval requires `knowledge_id_field`; sql_execution requires `tool_name` | Done |
| `slices.yaml` — `solar_panel` (30 tasks, filter by selected_database); `all` removed (deferred — multi-DB seeding not implemented) | Done |
| `tasks.py` — `load_tasks(slice_cfg)` reads `data/tasks.jsonl`, yields `TastingTask` | Done |
| `formatter.py` — `format_submission(trace, task_metadata) -> dict`; last-sql-wins; pure function | Done |
| `data/tasks.jsonl` — copied verbatim from `datasets/bird-interact@1.0.0/tasks.jsonl` | Done |
| `infra/docker-compose.yml` — `shawnxxh/bird-interact-postgresql:latest`, port 55432, healthcheck | Done |
| `infra/seed.sh` — idempotent: verifies `solar_panel_template` exists via psql | Done |
| `eval/__main__.py` — argparse `--submission`/`--output`/`--pg-host`/`--pg-port`; patches `DEFAULT_DB_CONFIG`; calls upstream batch eval; writes normalized `eval_output.json` | Done |
| `eval/pyproject.toml` — `python>=3.10,<3.11`, `sqlglot==26.16.4`, `psycopg2-binary==2.9.9` | Done |
| `eval/vendor/{eval_bird_interact_batch,eval_bird_interact,postgresql_utils,logger}.py` — byte-identical at commit `451fe2c` | Done |
| `tests/test_formatter.py` — 6 tests, 100% line coverage of `formatter.py` | Done |

#### CLI additions (`harness/cli.py`)

| Command | Status |
|---|---|
| `tasting run --benchmark <n@v> --engine <yaml> [--slice] [--tasks N] [--seed N] [--keep-infra]` | Done |
| `tasting run diff <run-id-a> <run-id-b>` | Done |
| `tasting engine validate --benchmark <n@v> --engine <yaml>` | Done |
| V0 `run_app` remounted as `tasting run-legacy` | Done |

#### Schema update

| File | Change | Status |
|---|---|---|
| `schemas/benchmark_package.json` | Added optional `budget_policy` property (`max_turns`, `max_cost_usd`) | Done |

#### Test suite

| File | Tests | Status |
|---|---|---|
| `tests/test_core_task.py` | TastingTask frozen, hashable | Done |
| `tests/test_core_contract.py` | valid pass, missing role, missing field, extra role OK | Done |
| `tests/test_core_tasting_evaluators.py` | recall math (perfect/partial/zero/undefined/k-truncation), cost_and_turns | Done |
| `tests/test_core_package.py` | yaml loading, slice predicate, task ordering, hash stability | Done |
| `tests/test_core_infra.py` | compose+seed called, project name pinned, tear_down graceful | Done |
| `tests/test_core_runner.py` | knowledge_id extraction (scalar/array/none), trace structure, budget enforcement | Done |
| `tests/test_core_evaluator.py` | formatter invoked per trace, subprocess args, verdict schema, crash → error verdicts | Done |
| `tests/test_core_reporter.py` | report validates against `run_report_v1.json`, aggregate math, diff format | Done |
| `benchmarks/bird-interact@1.0.0/tests/test_formatter.py` | 6 tests — last-sql-wins, no-sql, single-sql, missing-metadata raises, output fields, pure function | Done |

Total new tests: 36. Full suite: **563 passed, 4 skipped** (Phase 0 regression: all 24 tests still pass).

### Intentional drifts from `plan_V1.md`

| Drift | Reason |
|---|---|
| **`provided_tools` in `benchmark.yaml` / benchmark-provided MCP sidecars** | Plan §5/§13 assumed the engine provides `sql_execution`. In practice, BIRD-Interact ships its own `db_exec` sidecar (execute_sql, get_schema, get_column_meanings) and `user_sim` sidecar (ask_user) as benchmark-controlled infrastructure. The engine is only contracted for `retrieval`. This is a better design: scores across engines are comparable because every engine hits the same SQL layer. `benchmark_package.json` schema documents `provided_tools`. `plan_V1.md` now reflects this in §4.1, §4.6, §4.8 (new), §5, §6.2, §13. |
| **BIRD-Interact `contract.yaml` requires only `retrieval`, not `sql_execution`** | Direct consequence of `provided_tools` design above. `sql_execution` is benchmark-provided so no engine needs to declare it. `plan_V1.md §5` canonical error example updated accordingly. |
| Added `budget_policy` to `benchmark.yaml` (not in original plan §4.1) | Plan §6.2 requires `max_turns`/`max_cost_usd` to halt the agent loop; the field must live somewhere — `benchmark.yaml` is the natural owner. `benchmark_package.json` schema extended to permit it. |
| V0 `run_app` renamed to `run-legacy` (not `run-legacy` in plan — plan just said "rename") | V0 deprecated per plan §12; V1 owns `tasting run` cleanly. |
| Added `core/task.py:TastingTask` (not explicit in plan §B at the module level — described as a dataclass inline) | The runner needs a benchmark-agnostic task type importable from `tasting.core`; module boundary made explicit. |
| `eval/__main__.py` patches `postgresql_utils.DEFAULT_DB_CONFIG` before calling upstream | Upstream hardcodes `host: bird_interact_postgresql` (the Docker service name); patching is required to run from the host machine against port 55432. |
| `--pg-host`/`--pg-port` added to `eval/__main__.py` argparse | Generalizes the host/port override; default values (`localhost`/`55432`) make it zero-config for the standard dev setup. |
| `formatter.py` signature is `(trace: dict, task_metadata: dict) -> dict` instead of plan §4.7 `(trace: TastingTrace) -> BenchmarkSubmission` | Upstream BIRD-Interact evaluator requires `sol_sql`, `conditions`, `test_cases` etc. in the submission file. The formatter copies these from `task_metadata` verbatim — it does not interpret them. `plan_V1.md §4.7` updated to reflect the actual signature. |

---

## V0 Dead-Code Cleanup `DONE`

**Goal:** Remove all V0 infrastructure now that V1 is self-sufficient, so the repo contains only V1-relevant files.

**Full details:** `docs/journals/20260527_v0_cleanup.md`

### What was deleted

| Path | What it was |
|---|---|
| `harness/` | V0 CLI, evaluators (`sql_exec`, `llm_judge`, `recall_at_k`, ...), wizard, system prompts, registry, cell loader |
| `service/` | V0 FastAPI service API, routes, jobs, storage |
| `cells/` | V0 cell YAMLs (bird-interact, tau2, text-to-sql-collibra) |
| `datasets/` (bulk) | V0 datasets + transformers; `_sources/` (3.2GB) moved to TMPDIR before deletion |
| `baselines/` | V0 MCP baseline shims |
| `scripts/` | V0 ops/import scripts |
| ~53 test files | All V0 tests importing `tasting.harness.*` / `tasting.datasets.*`; guard tests `test_no_harness_imports.py` and `test_migration_parity.py` |

### What was rewritten

- **`pyproject.toml`** — explicit package discovery allowlist (no V0 glob)
- **`Makefile`** — V1-only targets; removed `install-interactive`, `tasting new`
- **`README.md`** — full V1 rewrite
- **`.claude/skills/tasting/SKILL.md`** — full V1 rewrite: §8 deleted, V0 triggers stripped, V0 CLI block removed; added `provided_tools`/sidecars (§4.8), `infra_state_hash` + `variance_declaration` (§7), fixed formatter signature and engine validate expected output

### Notable incident

`datasets/solar-panel-md@1.0.0/` (hand-authored knowledge base, 79 files) was accidentally deleted with the rest of `datasets/` and recovered via `git checkout 2479c2b3`. Now lives as the sole entry under `datasets/`. Permanent home TBD before Phase 2.

### Test baseline after cleanup

**71 passed** — 11 `test_core_*` / `test_mcp_*` / `test_v1_schemas` + 6 `benchmarks/bird-interact@1.0.0/tests/test_formatter.py`

### Remaining orphans

- **`ui/`** — V0 React frontend (non-functional; `service/` is gone). Kept intentionally; follow-up cleanup.
- **`docs/`** — V0-era docs (`tasting_architecture.md`, `ui_handoff.md`, `evals/`, older journals) not yet pruned.
- **`datasets/solar-panel-md@1.0.0/`** — restored; needs placement decision before Phase 2.

---

## Phase 1.5 — Submission Fidelity + Baseline (BIRD-Interact) `DONE`

**Goal:** Fix exec_accuracy = 0 (wrong docker image), emit retrieval_recall@k, enforce budget correctly, add paper-mode for leaderboard-comparable runs, and provide a no-context-engine baseline.

### Root cause of exec_accuracy = 0

`infra/docker-compose.yml` used `bird-interact-postgresql:latest` (LITE/300-task, obfuscated LiveSQLBench schema). Our 600-task `data/tasks.jsonl` uses `sol_sql` referencing the semantic BIRD-Interact schema (`plants`, `plant_record`, `operational_metrics`). Every gold SQL failed with `relation "plants" does not exist`. The agent's pred_sqls (which had learned the obfuscated schema via `get_schema`) actually executed fine — the evaluator itself was failing, not the agent.

### What was fixed

| Item | Change |
|------|--------|
| Docker image | Switched to `bird-interact-postgresql-full:latest` (FULL/600-task, semantic schema); renamed volume to `tasting_bird_interact_pgdata_full` |
| seed.sh | Dropped the `solar_template → solar_panel_template` clone; FULL image ships `solar_panel_template` directly |
| retrieval_recall@k | `core/orchestrator.py` was reading `gold_knowledge_ids`; tasks store `external_knowledge` (integers). Fixed field name; integers coerced to str for comparison |
| Budget enforcement | `core/runner.py` now checks cost immediately after each LLM completion (before tool calls). Traces get `_budget_exceeded: true` when halted |
| Paper-mode prompts | `system_prompt_paper.txt` vendored from upstream ReAct XML template (commit 451fe2c). Activated via `--paper-mode` |
| Paper-mode budget | Action-cost formula `B = B_base + 2·m_amb + 2·λ_pat` (defaults B_base=6, λ_pat=6); per-task from `num_ambiguities` in task metadata |
| db_exec extensions | Added `submit_sql`, `get_all_column_meanings`, `get_column_meaning` to match paper's 9-action surface |
| kb_oracle sidecar | New `infra/kb_oracle/shim.py` exposing `get_all_external_knowledge_names`, `get_knowledge_definition`, `get_all_knowledge_definitions` from vendored KB JSONL |
| Vendored KB | `data/kb/solar_panel/` — `solar_panel_kb.jsonl` (49 entries), `solar_panel_schema.txt`, `solar_panel_column_meaning_base.json` |
| action_space.json | `eval/vendor/action_space.json` — 9 actions with costs per Universal Cost Scheme |
| Noop baseline | `engines/noop.engine.yaml` + `core/contract.py` sentinel + orchestrator noop path; contract sets `allow_noop_baseline: true` |
| benchmark export-kb | `tasting benchmark export-kb <n@v> --db <db> --out <file>` CLI for engine authors |
| README | Rewritten Quick start with noop baseline path and Brain engine path |

### Test additions

| File | Tests |
|------|-------|
| `tests/test_core_runner_budget.py` | 3 tests — budget_exceeded flag, no tool calls dispatched when budget hit |
| `tests/test_core_orchestrator_recall.py` | 7 tests — recall math, integer id coercion, k-truncation, empty gold |
| `benchmarks/bird-interact@1.0.0/tests/test_kb_oracle.py` | 8 tests — load, names list, definition lookup, case-insensitive, all defs, integer id presence, missing dir |
| `tests/test_core_contract.py` (extended) | 4 new tests — noop passes with allow flag, fails without, is_noop_engine detection |

Full suite: **98 passed** (from 71 before Phase 1.5).

### Intentional drifts from plan

| Drift | Reason |
|-------|--------|
| `system_prompt_paper.txt` includes demos inline (not a separate file) | Upstream `get_init_msg()` + `get_demos()` are logically one prompt; separating would add complexity without benefit |
| Paper-mode uses `max_turns` as the action-cost budget, not a new budget type | The paper action-cost budget and the turn-count budget are equivalent in our architecture (each turn ≈ one agent action). This avoids a new `Budget` strategy class |

---

## PR Review — Reproducibility, Safety, and Test Coverage `DONE`

**Journal:** `docs/journals/20260528_pr_review_reproducibility_safety.md`

**Context:** External PR review (REJECT) surfaced 7 CRITICAL + 39 HIGH findings against the Phase 1.5 code. All 7 CRITICALs and the highest-impact HIGHs were fixed in this session.

### Critical fixes

| Fix | Files |
|---|---|
| `formatter.py`: `submit_sql` takes precedence over `execute_sql` trials | `benchmarks/bird-interact@1.0.0/formatter.py` |
| `all` slice removed — only `solar_panel` is seeded; multi-DB deferred | `benchmark.yaml`, `slices.yaml` |
| `TASTING_DB_NAME` injected from slice config before sidecar start | `core/orchestrator.py` |
| Paper-mode `lambda_pat` computed per-task from `external_knowledge` | `core/orchestrator.py` |
| One bad formatter no longer poisons the entire run | `core/evaluator.py` |
| `infra_state_hash` now walks all of `infra/**` including sidecar shims | `core/package.py` |
| `cli_run` smoke tests added (lifecycle, partial errors, infra failure) | `tests/test_core_orchestrator_cli_run_smoke.py` |

### High/maintainability fixes

- `bring_up` failure writes a stub `report.json` before exiting
- `tear_down` moved into `try/finally` wrapping the post-task evaluation block — infra cleanup is guaranteed even if evaluator or reporter crashes
- Per-task `task_data_file` uses a unique path per task (no shared-file race)
- `MCPStdioEngine`: background stderr drainer thread (prevents OS pipe-buffer deadlock); `_send()` uses a queue with real per-iteration deadline (fixes `readline()` hanging forever); `close()` SIGKILL fallback
- Evaluator: `timeout=1800`, clean `uv`-not-found error, unknown task_id → `exec_accuracy=0.0` not error
- `core/constants.py` introduced as single source for `RUNS_DIR`, `BENCHMARKS_DIR`, `TASTING_POSTGRES_PORT`
- One shared `anthropic.Anthropic()` client per run (was per-task)

### Tests

| File | New tests |
|---|---|
| `test_formatter_bird_interact.py` | 5 |
| `test_core_orchestrator_paper_budget.py` | 8 |
| `test_core_orchestrator_cli_run_smoke.py` | 3 |
| `test_core_evaluator_formatter_isolation.py` | 1 |
| `test_core_package.py` (extended) | +1 |

**Full suite: 102 passed** (was 98).

### Deferred

Task-level concurrency regression, paper-mode per-action cumulative cost (execute=1/ask=2/submit=3), multi-DB `all` slice, full test backfill for remaining untested branches.

---

## Phase 2 — Second Benchmark + Stability (τ²-bench) `NOT STARTED`

**Target:** `tasting run --benchmark tau2@1.0.0` works with zero changes to harness runner code.

**Deliverables pending:**
- Benchmark package `benchmarks/tau2@1.0.0`
- `tasting benchmark setup`, `tasting benchmark list`, `tasting benchmark info` commands
- `latency_percentiles` Tasting evaluator
- Infra state hash in all run reports
- `variance_declaration` in run reports
- `--tasks N` smoke test mode

---

## Phase 3 — Remaining Benchmarks + Contribution Guide `NOT STARTED`

**Target:** All four benchmarks run cleanly; an engineer unfamiliar with Tasting internals can add a fifth by following the contribution guide.

**Deliverables pending:**
- Benchmark package `benchmarks/beaver@1.0.0`
- Benchmark package `benchmarks/spider2@1.0.0`
- `tasting run ls` and `tasting run show` commands
- Empirical variance band documentation per benchmark
- Contribution guide: how to add a new benchmark package

---

## Architecture notes

- V0 directories (`harness/`, `service/`, `cells/`, `datasets/` (bulk), `baselines/`) have been deleted. See `docs/journals/20260527_v0_cleanup.md`.
- V1 core namespace (`tasting/core/`) is off-limits to benchmark-specific code by spec. Enforced by convention (boundary guard test deleted with V0 tests; the constraint is structural — nothing in `core/` imports `benchmarks/`).
- V1 schemas use Draft-07. The five schemas under `tasting/schemas/` are the only schemas in the project.
- `engine_declaration` and `benchmark_package` schemas share a role enum (`retrieval`, `sql_execution`, `tool_use`). Introducing a new benchmark role requires bumping both schemas.
- No Pydantic/dataclass mirrors of V1 schemas exist — JSON Schema is the source of truth. In-process types are generated at runtime in `core/contract.py` from the engine YAML.
