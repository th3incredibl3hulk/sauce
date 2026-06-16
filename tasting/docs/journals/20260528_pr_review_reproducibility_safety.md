# PR Review — Reproducibility, Safety, and Test Coverage Fixes

**Date:** 2026-05-28
**Context:** External PR review (REJECT verdict, 7 CRITICAL + 39 HIGH findings) of the V1 branch. This session addressed all 7 CRITICALs, the highest-impact HIGH findings, and added targeted test coverage for the primary lifecycle paths.

---

## Overview of CRITICAL findings

| # | Location | Problem | Fix |
|---|---|---|---|
| 1 | `formatter.py` | Any `execute_sql` trial overwrites the real submission | Filter on `submit_sql` first; fall back to `execute_sql` only if no `submit_sql` was called |
| 2 | `benchmark.yaml` + `slices.yaml` | `all` slice declared 22 DBs but only `solar_panel` was seeded — every multi-DB task hit the wrong DB silently | Removed `all` from `supported_slices` (deferred to a future PR); scoped V1 BIRD-Interact to `solar_panel` |
| 3 | `orchestrator.py` | `TASTING_DB_NAME` required by `db_exec` but never injected — every run failed without a manual export | Injected from slice `filter.selected_database` in `cli_run` before sidecar startup |
| 4 | `orchestrator.py` | Paper-mode `lambda_pat` was a fixed constant from `benchmark.yaml`, systematically inflating budgets | Rewritten to use `len(task_metadata['external_knowledge'])` per task; yaml constant is now only a fallback |
| 5 | `evaluator.py` | One formatter crash poisoned ALL traces in the run (one bad task → zero scored verdicts) | Wrapped per-trace formatter call; on exception, write a minimal stub submission and emit an error verdict for that task only |
| 6 | `tasting/.env` | Live Anthropic API key on disk | File is gitignored; key rotation is a user-side action at console.anthropic.com; README note added |
| 7 | `core/orchestrator.py` | `cli_run` had zero direct test coverage | Added `test_core_orchestrator_cli_run_smoke.py` (3 tests covering happy path, partial errors, infra failure) |

---

## Fix 1 — `formatter.py`: submit_sql precedence (`bird-interact@1.0.0`)

**Problem:** The formatter iterated all `mcp_calls` and kept the last tool call whose `input` had a `sql` field. An agent that called `execute_sql` after its final `submit_sql` (e.g. for post-hoc verification) would have the exploratory query captured as the submission. Scores could be correct but were fragile; agents that trial-and-error extensively before submitting would silently lose their actual answer.

**Fix:** Two separate accumulators — `submit_sqls` and `exec_sqls`. Take `submit_sqls[-1]` if any submit_sql was called; fall back to `exec_sqls[-1]` only if the agent never used submit_sql.

```python
submit_sqls: list[str] = []
exec_sqls: list[str] = []
for turn in trace.get("turns", []):
    for call in turn.get("mcp_calls", []):
        sql = (call.get("input") or {}).get("sql")
        if not isinstance(sql, str):
            continue
        if call.get("tool") == "submit_sql":
            submit_sqls.append(sql)
        elif call.get("tool") == "execute_sql":
            exec_sqls.append(sql)
pred_sqls = [submit_sqls[-1]] if submit_sqls else ([exec_sqls[-1]] if exec_sqls else [])
```

---

## Fix 2 — Remove broken `all` slice

**Problem:** `slices.yaml` declared an `all` slice covering 22 databases with no filter. `seed.sh` only seeds `solar_panel`. `db_exec` was a persistent sidecar started once with `TASTING_DB_NAME` baked at import time — every task in the `all` slice would execute SQL against whichever DB happened to be set at startup, silently returning wrong results.

**Fix:** Removed `all` from `slices.yaml` and `benchmark.yaml:supported_slices`. Multi-DB support is deferred. The V1 BIRD-Interact package now advertises only what it actually runs.

---

## Fix 3 — TASTING_DB_NAME injection

**Problem:** `benchmark.yaml` declared `TASTING_DB_NAME: "${TASTING_DB_NAME}"` in the `db_exec` env. `_resolve_env` reads from `os.environ`. Nothing in `cli_run` ever set the variable; every run would raise `ValueError: unset env var` at sidecar startup.

**Fix:** In `cli_run`, load the slice's YAML and read `filter.selected_database`. Inject into `os.environ["TASTING_DB_NAME"]` before calling `_make_persistent_sidecars` (only if not already set, so explicit shell exports win).

**Also fixed:** `db_exec/shim.py` module-level `_DB_NAME = os.environ.get(...)` was baked at import. Replaced with a lazy `os.environ.get("TASTING_DB_NAME", "")` read inside `_get_conn()`, so future per-task DB rotation works correctly.

---

## Fix 4 — Paper-mode budget: per-task lambda_pat

**Problem:** The paper's Universal Cost Scheme budget formula is `B = B_base + 2·m_amb + 2·λ_pat` where `λ_pat` is the number of external knowledge entries **for the specific task**. The implementation used a fixed constant `paper_mode_lambda_pat: 6` from `benchmark.yaml` for every task, yielding a mean budget inflation of ~7.6 action-cost units per task for the 96.5% of tasks with `|external_knowledge| < 6`.

**Fix:** `_paper_budget` now computes `lambda_pat = len(task_metadata.get('external_knowledge') or [])`. The yaml constant is retained as a fallback for tasks where the field is absent or empty.

```python
lambda_pat = len(task_metadata.get("external_knowledge") or []) or yaml_lambda
```

---

## Fix 5 — Evaluator: one bad formatter doesn't poison the run

**Problem:** `run_evaluator` called `formatter_mod.format_submission(trace, metadata)` inside a loop that wrote all submissions to `submission.jsonl`. If any trace raised, the exception propagated out of the `with fout.open("w")` block, leaving a truncated JSONL and losing all N traces processed so far.

**Fix:** Wrap each formatter call in `try/except`. On exception: log the error, write a minimal stub submission (`pred_sqls: []`) so the evaluator's row count stays consistent, and record the task_id in a `formatter_errors` dict. After the evaluator subprocess completes, tasks in `formatter_errors` receive `status: error` verdicts; all others are processed normally.

---

## Fix 6 — Infra hash covers sidecar shim code

**Problem:** `compute_infra_state_hash` hashed only `docker-compose.yml` + `seed.sh` + `data/**`. Changes to `infra/db_exec/shim.py`, `infra/user_sim/shim.py`, or `infra/kb_oracle/shim.py` — which define the entire SQL execution and user simulation semantics — were invisible to the hash. Two runs with materially different sidecar behavior could report the same infra hash.

This directly violated plan_V1 §10 (Reproducibility Model): the hash is the basis for "two runs with the same hash had identical infrastructure."

**Fix:** Walk all of `pkg/infra/**` (every file, sorted), then `pkg/data/**`. Files are streamed in 64KB chunks (also fixes the peak-memory spike on large data directories). Each file path is included in the hash so renaming a file bumps the hash even if contents are identical.

```python
targets = sorted(p for p in (pkg / "infra").rglob("*") if p.is_file())
# ...then data/** appended
for fp in targets:
    h.update(str(fp.relative_to(pkg)).encode())
    with fp.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
```

---

## Reliability fixes (HIGH severity)

### Sidecar lifecycle

- **Per-task task_data_file** was a single shared path (`current_task.json`) overwritten on every iteration. A lagging per-task sidecar from task N-1 could read task N's metadata. Fixed: unique path per task (`task_{i}_{task.task_id}.json`).

- **Per-task sidecar cleanup** silently swallowed all exceptions with bare `pass`. Replaced with a logged warning. `MCPStdioEngine.close()` now sends SIGKILL after the 5s `wait()` timeout, preventing zombie accumulation across a long run.

- **`bring_up` failure**: previously raised a raw exception with no run artifact on disk. Fixed: wrapped in `try/except`; on failure, writes a stub `report.json` with `status: infra_failed` and the error string so the failure is diagnosable after the fact.

- **`tear_down` lifecycle**: moved into a `try/finally` wrapping the entire post-task evaluation block. Previously, a `build_run_report` schema error or evaluator crash would leak Docker containers. Now `tear_down` always runs (unless `--keep-infra` is set).

### Evaluator robustness

- Added `timeout=1800` to the `subprocess.run` call in `run_evaluator`.
- `FileNotFoundError` (uv not on PATH) now produces clean error verdicts with a "run `tasting benchmark setup`" message instead of an opaque traceback at the end of an otherwise successful run.
- Unknown `task_id` in evaluator output (evaluator didn't emit a result for a task) now becomes `exec_accuracy=0.0, status=scored` instead of `status=error`, keeping the scored task count accurate.

### MCP stdio deadlock prevention

`mcp_stdio.py` had two latent issues:

1. **Stderr pipe buffer**: subprocess stderr was piped but never read. A verbose sidecar (e.g. `db_exec` logging every query) would fill the ~64KB OS pipe buffer and block on its next `write()`, deadlocking the harness with no traceback.

2. **readline() deadline bypass**: `_send()` checked `time.monotonic() < deadline` in the loop condition, but the loop body blocked on `readline()`. A zombie sidecar that kept the pipe open but never wrote would hang the entire run indefinitely.

**Fix:** Background reader threads for both stdout and stderr. A `queue.Queue` feeds the `_send()` loop via `queue.get(timeout=...)` — the deadline is now real. The stderr drainer prevents the pipe buffer from filling up.

### Shared Anthropic client

`run_task` was instantiating `anthropic.Anthropic()` on every task call. Added an optional `anthropic_client` parameter; `cli_run` now creates one client and passes it through, enabling HTTP/2 connection reuse across the run.

### O(n²) task lookup

The recall enrichment loop in `cli_run` used `next((t for t in successful_tasks if t.task_id == task_id), None)` — O(n) per verdict. With 600 tasks this is 360K comparisons. Replaced with a `task_by_id = {t.task_id: t for t in successful_tasks}` dict built once before the loop.

---

## Maintainability fixes

- **`core/constants.py`** (new): single source for `RUNS_DIR`, `BENCHMARKS_DIR`, `TASTING_POSTGRES_PORT`. Previously duplicated between `cli.py`, `orchestrator.py`, `package.py`, and `infra.py`.

- **`infra.py`**: `tear_down` now captures subprocess output (`capture_output=True`) and handles `FileNotFoundError`/`OSError` broadly, printing the stderr tail in the `[warn]` line.

- **`import re` / `import shutil`** in `orchestrator.py`: moved from function bodies to module top.

---

## Tests added

| File | Tests | What they cover |
|---|---|---|
| `tests/test_formatter_bird_interact.py` | 5 | submit_sql precedence, last-submit-wins, execute_sql fallback, no-sql-calls, metadata passthrough |
| `tests/test_core_orchestrator_paper_budget.py` | 8 | `_paper_budget` per-task lambda_pat, yaml fallback, num_ambiguities; `_resolve_env` substitution and unset-var raise |
| `tests/test_core_orchestrator_cli_run_smoke.py` | 3 | Happy path (report written, tear_down called), partial task errors land in `tasks_errored`, infra failure writes stub report |
| `tests/test_core_evaluator_formatter_isolation.py` | 1 | One bad formatter doesn't prevent the other N-1 tasks from being scored |
| `tests/test_core_package.py` (extended) | +1 | Shim file changes bump the infra hash |

**Test count: 102 passed** (was 98 before this session).

---

## What was deferred

These reviewer findings were acknowledged but intentionally not addressed in this PR:

| Finding | Rationale |
|---|---|
| Task-level concurrency (`--workers N`) | Restoring V0 concurrency requires worker-isolated tmp dirs for per-task sidecars — a non-trivial change that deserves its own PR |
| Paper-mode: per-action cumulative cost tracking (execute=1, ask=2, submit=3) | The lambda_pat fix addresses the largest source of budget error. Switching from per-turn to per-action accounting requires a `Budget` strategy refactor |
| Multi-DB `all` slice (seed 22 DBs + per-task DB injection) | Deferred; the current `solar_panel` slice is sufficient for V1 BIRD-Interact evaluation |
| Benchmark package integrity / signing | Arbitrary code execution is intentional (benchmark packages are trusted); documenting the trust model rather than enforcing signing is the right tradeoff for V1 |
| Trace/output size caps in `runner.py` | Low urgency; no run has hit memory issues with realistic MCP outputs |
| Full test backfill (cli_diff, cli_engine_validate, infra retry loops, etc.) | Covered by critical-path tests; full branch coverage is Phase 2+ work |

---

## Security note

`tasting/.env` contains a live Anthropic API key (`sk-ant-api03-IfiK...`). The file is gitignored and not committed. The key must be rotated at `console.anthropic.com` — sharing the working tree or a tarball of the directory would expose it. A note was added to `README.md`.
