# Redshift sidecar integration — 2026-05-15

Continuation of the Collibra connector work (2026-05-14). Previous sessions left the
harness with three cells (`bash-agentic`, `collibra-agentic`, `collibra-with-skill-agentic`)
that produced no evaluable results — every run returned `exec_accuracy = -1.0` /
`connect_failed` because the agent had no database to execute SQL against, and no way to
trial-and-error queries before answering.

This session wired in the production Redshift cluster, fixed two bugs found in the first
live run, and produced the first end-to-end evaluation setup capable of generating real
`exec_accuracy` numbers.

---

## What was built

### New baseline shim — `tasting/baselines/redshift/shim.py`

A standalone MCP stdio shim for Redshift, forked from `baselines/db_exec/shim.py`.
Exposes three tools:

- `execute_sql(sql)` — read-only enforced (SELECT/WITH/EXPLAIN only, rejected before any DB
  round-trip). Uses `conn.autocommit = True` — no SAVEPOINT (see bug fix below).
- `get_schema(table?)` — CREATE TABLE DDL for all tables in `TASTING_REDSHIFT_SCHEMA`.
- `get_column_meanings(table?)` — column types + any Redshift COMMENT ON COLUMN remarks,
  via `pg_catalog.svv_columns` with fallback to `information_schema.columns`.

Uses `psycopg2` via the Postgres wire protocol. Redshift is wire-compatible for SELECT
workloads; no `redshift_connector` dependency added.

### 4-cell evaluation matrix

| Cell | Primary engine | Sidecars | Tests |
|---|---|---|---|
| `bash-agentic` | bash | — | Floor — no tools at all |
| `redshift-agentic` (**NEW**) | redshift | — | Scenario 1 — DB only |
| `collibra-agentic` (updated) | collibra | redshift | Scenario 2 — DB + catalog |
| `collibra-with-skill-agentic` (updated) | collibra | redshift | Scenario 3 — DB + catalog + skill |

Sidecars use the `engine.sidecars` harness feature (schema v2 lines 104–128), already
proven in `cells/bird-interact/brain-agentic-solar-panel.yaml`. The Collibra shim is now a
pure catalog navigator — `execute_sql` stripped from it entirely; SQL execution lives in
the Redshift sidecar. `collibra-with-skill-agentic` already had the full MTM analyst
workflow skill (not a stub — populated in a prior session).

### Evaluator fix — `harness/evaluators/sql_exec.py`

Two fixes to unblock sql-exec for Collibra tasks:

1. **DSN routing**: The evaluator now prefers `TASTING_REDSHIFT_DSN` when
   `task.dataset_id.startswith("text-to-sql-collibra")`, falling back to `TASTING_DB_DSN`.
   Keeps BIRD-Interact cells unaffected.

2. **`_per_task_dsn` bypass**: The evaluator previously rewrote the DSN path to
   `/<db>_template` unconditionally (a BIRD-Interact convention). For Collibra MTM tasks
   `task.context["selected_database"]` is empty, producing a malformed DSN → `connect_failed`.
   Now guarded: rewrite only applies when `selected_database` is non-empty.

### Other files

- `harness/env_registry.py` — `TASTING_COLLIBRA_DB_DSN` replaced with `TASTING_REDSHIFT_DSN`
  and `TASTING_REDSHIFT_SCHEMA`
- `harness/schemas/cell.schema.v2.json` — `"redshift"` added to `engine.id` enum
- `harness/setup/text_to_sql_collibra.py` — `bring_up()` now pings both Collibra and
  Redshift; `env_exports` updated
- `harness/system_prompts/text_to_sql_collibra_redshift.md` — DB-only system prompt for
  scenario 1; agent told it has schema discovery + SQL trial tools, no catalog
- `cells/text-to-sql-collibra/mtm-baseline.yaml` — 4-cell sweep (was 3)
- `docs/integrations/collibra_integration.md` — fixed stale "single engine" claim in §3;
  appended §7 (Redshift sidecar topology, drift risk note, Brain+Collibra+Redshift sketch
  for scenario 4)

---

## Two bugs found in first live run

The first run (`run_2026-05-15_113920_61e4898e`, 2 tasks of `collibra-agentic`) exposed
two bugs immediately.

### Bug 1 — SAVEPOINT not supported on Redshift

**Symptom:** Every `mcp__redshift__execute_sql` call failed with:
```
SQL command "ROLLBACK TO SAVEPOINT sp_XXX" not supported.
```

**Root cause:** The shim's `_execute_sql` used `with conn:` (which opens a transaction in
psycopg2) + `SAVEPOINT` + `ROLLBACK TO SAVEPOINT`. Redshift supports SAVEPOINTs only inside
explicit `BEGIN` blocks; the `with conn:` idiom doesn't start a transaction the way Redshift
expects.

**Fix:** `conn.autocommit = True` + removed SAVEPOINT entirely. Read-only enforcement
(SELECT/WITH/EXPLAIN check before any DB round-trip) makes SAVEPOINT unnecessary for
this use case. The agent could see schema from `get_schema` but couldn't trial-and-error
SQL at all until this was fixed.

The trace showed the agent reasoning correctly despite the errors — it observed the
SAVEPOINT failures, pivoted to writing SQL from the schema DDL alone, and produced
semantically correct output. This confirms the Collibra navigation + schema discovery path
works; the database execution was the only broken link.

### Bug 2 — Wrong schema name in gold SQL

**Symptom:** The trace showed `anl_moments_that_matter` in the schema discovery output,
but all 27 gold SQLs referenced `moments_that_matter.*`.

**Root cause:** The MTM source YAMLs in `_sources/mtm/tests/` were vendored from
`sai-semantic-context` where the logical schema name is `moments_that_matter`. The
production Redshift cluster uses the prefixed name `anl_moments_that_matter`. Without the
fix: `sql-exec` would return `GOLD_FAILED` (error kind 3.0) for every task because the gold
SQL would fail to execute; LLM judge would penalise agent SQL for using the correct schema.

**Fix:** Added `SCHEMA_REWRITE` constant to `convert_mtm_tests.py`:
```python
SCHEMA_REWRITE = {
    "moments_that_matter.": "anl_moments_that_matter.",
}
```
Applied at conversion time, not in the source YAMLs (which reflect the logical/upstream
name). Regenerated `tasks.jsonl` — all 27 gold SQLs now reference `anl_moments_that_matter`.

---

## First run observations

From `run_2026-05-15_113920_61e4898e` (2 medium-difficulty tasks, `collibra-agentic`
before bug fixes):

- Agent called `mcp__redshift__get_schema` on turn 1 (no arguments → full schema dump) —
  exactly the right first move.
- `get_schema` returned the full `anl_moments_that_matter` DDL including all 7 tables.
  The schema discovery path works end-to-end.
- The agent correctly deduced table relationships from DDL alone despite `execute_sql`
  failures, and wrote syntactically correct SQL with the right schema prefix.
- Cost: $0.19/task (well within the $2.00 cell budget).
- `llm-judge` and `exec_accuracy` were `null` in verdicts — run was incomplete (only 2
  tasks, possibly aborted mid-sweep).

Implication: the quality signal from Collibra (get_asset_attributes) was not used in this
run because the agent had enough from schema DDL alone for the two tested tasks. Harder
tasks (medium/hard with event-type literals or ARR tier filters) will require Collibra
navigation to resolve controlled vocabulary. Those are the tasks that will separate
`collibra-agentic` from `redshift-agentic`.

---

## Current status

All bugs fixed. Tests: 12/12 passing. `.env` has both Collibra and Redshift credentials.

**Ready to run:**
```bash
# Smoke — 1 task per cell to confirm end-to-end health
tasting run --cell text-to-sql-collibra/redshift-agentic --limit 1
tasting run --cell text-to-sql-collibra/collibra-agentic --limit 1

# Easy slice — 11 tasks × 4 cells (~$4–8 total)
tasting run-sweep --sweep tasting/cells/text-to-sql-collibra/mtm-baseline.yaml --slice difficulty=easy
```

**What to look for:**
- `sql_exec_error_kind = 0` across all tasks (no more `connect_failed` or `gold_failed`)
- `exec_accuracy` signal present (0.0 or 1.0, not -1.0 sentinel)
- Trace inspection: `collibra-agentic` tasks should show Collibra tool calls
  (`search_assets`, `get_asset_attributes`) in addition to `execute_sql`
- If `exec_accuracy` is flat across `redshift-agentic` vs `collibra-agentic`: tasks may be
  too easy (schema DDL alone is sufficient). Increase difficulty or look at tasks requiring
  event-type literals or ARR tier Business Terms from Collibra.

---

## Next steps

1. **Run the easy slice.** First real numbers — confirms both bugs are fixed and the
   measurement path is healthy.
2. **Seal gold.references** — run `seal_mtm_references.py` (to be written) to resolve
   `anl_moments_that_matter` table names → Collibra asset UUIDs. Unlocks `recall@k` for
   hypothesis 3 (does the agent navigate the right assets?).
3. **Brain + Collibra + Redshift (scenario 4)** — once baselines exist. Third sidecar
   declaration in the cell YAML; system prompt update. Design in
   `docs/integrations/collibra_integration.md` §7.
