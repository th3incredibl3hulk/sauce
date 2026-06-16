# V1 Phase 0 + Phase 1 Verification — Observations

**Date:** 2026-05-27
**Run inspected:** `~/.tasting/runs/run_ca8aa69b3432` (Brain engine, bird-interact@1.0.0, solar_panel, 5 tasks)
**Relevant plan:** `docs/plan_V1.md`, `docs/status_v1.md`

---

## What was verified

Full code audit of Phase 0 (schemas + validator CLI) and Phase 1 (BIRD-Interact end-to-end pipeline) against `plan_V1.md`. Every core module checked for benchmark-specific imports. Smoke test traces and verdicts analysed.

---

## Phase 0 — Clean pass

All five schemas (`trace_v1`, `verdict_v1`, `run_report_v1`, `engine_declaration`, `benchmark_package`) exist, are Draft-07, and match the appendices. `core/schemas.py`, `tasting schema validate`, and the 24-test suite are all in place. No issues.

---

## Phase 1 — Two architectural decisions that were undocumented in the plan

### 1. Benchmark-provided MCP sidecars (`provided_tools`)

The original plan in §3/§5/§13 assumed the **engine** provides `sql_execution`. The actual implementation has the **benchmark package** ship its own MCP sidecar tools declared in `benchmark.yaml` under `provided_tools`:

- `infra/db_exec/shim.py` — exposes `execute_sql` (SAVEPOINT-wrapped, rolls back automatically), `get_schema`, `get_column_meanings`
- `infra/user_sim/shim.py` — exposes `ask_user`, seeded per-task with expected clarification answers

`core/orchestrator.py` (`_make_persistent_sidecars`, `_make_per_task_sidecars`) starts these alongside the engine and fans them into a single `MultiMCPClient`. The agent sees a unified tool namespace.

`schemas/benchmark_package.json` already had `provided_tools` documented. `plan_V1.md` did not. **Now fixed:** §4.1, §4.6, §4.8 (new), §5, §6.2, §13 updated.

**Why this design is correct:** SQL execution is benchmark-controlled infrastructure (the benchmark needs SAVEPOINT rollback, its own DB, no state pollution). Placing it in the engine would mean every engine author must implement it identically and correctly, making cross-engine scores incomparable. The `provided_tools` pattern keeps the engine contract to what actually varies across engines: retrieval.

### 2. `contract.yaml` only requires `retrieval`, not `sql_execution`

Direct consequence of (1). Previously noted as undocumented. Now documented in `status_v1.md` intentional drifts and reflected in the updated `plan_V1.md §5` canonical error example (which used to show `sql_execution` missing as the demo failure case).

---

## Smoke test analysis — `run_ca8aa69b3432`

### Pipeline health

- 5/5 tasks completed, 0 errored — harness ran cleanly
- `infra_state_hash` captured, `engine_declaration` snapshotted, `schema_version: 1`
- Vendored evaluator ran via `uv run --project benchmarks/bird-interact@1.0.0/eval` — output normalised into `eval_output.json`. No Tasting-authored scoring.

### Headline numbers

```
exec_accuracy       0.0    (0/5 tasks)
cost_usd_total      $5.77  ($1.15/task)
latency_p50/p95     22/43ms  (MCP RPC latency, not wall-clock)
```

### Why exec_accuracy = 0.0 — schema obfuscation mismatch

The failure mode is consistent across all 5 tasks. The root cause is a two-layer schema description problem:

**Layer 1 — Brain KB (semantic schema):**
`search_notes` returns entries that describe the database in BIRD-Interact's *semantic* schema: `solar_panel|plants|SiteKey`, `solar_panel|plant_record|SnapKey`, `electrical_performance.elec_perf_snapshot`, column names like `MTTRh`, `SiteLabel`, etc.

**Layer 2 — Actual Postgres DB (obfuscated schema):**
`get_schema` returns the *actual* table names: `plant`, `electrical`, `environment`, `inverter`, `maintenance`, `panel`, `performance`, with columns like `growregistry`, `growalias`, `gencapmw`, `initdate`.

These are entirely different. The BIRD-Interact benchmark uses schema obfuscation as a robustness probe — the KB is supposed to help the engine understand *domain concepts*, while `get_schema`/`get_column_meanings` provide the *actual column names*. A well-functioning engine would retrieve the domain concept from the KB and then resolve it to actual columns via the DB introspection tools.

In the smoke test, the agent did retrieve relevant KB entries (e.g. for "downtime score" it found `Chronic Downtime Asset`, `MTTRh`, `MTBFh`) but then generated SQL using the KB's semantic schema names (`solar_panel.plants`, `"MTTRh"`) instead of the obfuscated DB columns (`plant`, `mttrh` in a different schema). The SQL errored with `relation "plants" does not exist`.

**What this means for engine evaluation:**

The `exec_accuracy = 0.0` result is a real signal but it conflates:
1. Brain's retrieval quality (did it surface the right KB entries?)
2. The agent's ability to cross-reference KB semantics with obfuscated column names
3. The agent's raw SQL generation skill

To isolate (1), we need `retrieval_recall@k` — which was **not emitted** in this run. The run report's `tasting_scores` contains only cost and latency. This is the most important gap: the only metric that directly measures engine quality is absent.

**Likely cause of the KB mismatch:** The solar_panel KB in Brain was ingested from the original semantic schema descriptions (BIRD-Interact paper's column glossary), not from the obfuscated DB. The engine would need to also ingest the mapping between semantic concepts and obfuscated column names to bridge the gap.

### Cost overrun

`max_cost_usd: 1.0` in `benchmark.yaml` budget policy. Average task cost was $1.15. This suggests the budget guard either isn't enforced per-task or there's off-by-one timing (budget checked after turn completion, not before). Worth auditing `core/runner.py` budget enforcement logic.

### Latency percentiles misleading

`latency_p50_ms: 22`, `p95_ms: 43` in the aggregate are MCP RPC latency across all tool calls. This does not represent task wall-clock time. Each task took 6-7 turns across multiple tools; the 22ms figure is Brain's average search latency per call. The actual task duration is not captured in the current report schema.

---

## Open issues for the next agent

Listed in priority order:

1. **Emit `retrieval_recall@k`.** Without it, we cannot assess engine quality from a run. Check whether BIRD-Interact task metadata provides gold knowledge IDs. If not, document the gap explicitly in `benchmark.yaml` (e.g. `retrieval_gold_ids: unavailable`).

2. **Audit `max_cost_usd` enforcement** in `core/runner.py`. Every task exceeded the declared $1.00 cap.

3. **Brain KB ingestion mismatch.** The KB was ingested with semantic schema names; the DB uses obfuscated columns. Either (a) ingest the obfuscated schema alongside semantic descriptions, or (b) ingest only obfuscated columns with semantic annotations. This is an engine concern (Brain), not a Tasting concern.

4. **Move hardcoded port `55432` out of `core/infra.py`.** It is a BIRD-Interact-specific assumption leaked into generic core. Source it from the compose file or from `benchmark.yaml`.

5. **Add wall-clock task duration to traces.** The current `duration_ms` on `TastingTrace` is intended for this, but verify it's populated correctly from task start to end, not summed MCP latency.
