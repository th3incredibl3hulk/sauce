# 2026-05-17 — BIRD-Interact M_ task evaluator fix: 6/30 → target ≥12/30

## TL;DR

Run `run_2026-05-17_122108_129344a4` scored **6/30** (up from 3/30 after the earlier
evaluator+simulator fixes). Q_ tasks improved 3→6 correct from the user_sim AMB router fix.
M_ tasks remained at **0/10** due to two evaluator bugs that caused every DDL test_case to
fail before assertions even ran. Both bugs are fixed in this session.

---

## Context

This journal continues from `20260517_bird_interact_brain_agentic_0_5_fix.md` which fixed 7
evaluator/simulator bugs (DDL detection, `conditions.order`, `task-success` noise, cell-local
prompt wiring, user_sim surface-match AMB pre-filter, dialog history, length cap).

After those fixes the run scored 6/30. The Q_ improvement (3→6) came from the AMB router
correctly routing clarification questions instead of returning UNA. The M_ improvement (0→0)
did not happen because two bugs still blocked every test_case from executing.

---

## Run forensics: what failed and why

### Q_ tasks — 6/20 correct

Solar panel tasks 2, 3, 4, 7, 12, 17 passed. Remaining 14 failures are reasoning drift:
the agent retrieves the gold KB note (rs=True) but writes SQL that doesn't match the gold
answer. These are not evaluator bugs — they require prompt or reasoning improvements.
Out of scope for this session.

### M_ tasks — 0/10 correct, two failure patterns

Reading per-task verdict files revealed two distinct failure modes:

#### Pattern A — "already exists" (M_1, M_3, M_4, M_8)

```
ddl_error="relation 'high_risk_alerts' already exists"
test_case_error=None
exec_accuracy=0.0
```

**Root cause:** `_score_ddl_with_test_cases` executed the agent's DDL (`dc.execute(gen_sql)`)
before calling the test_case Python. But the agent's `execute_sql` MCP tool had already
committed that same CREATE TABLE to the template DB during the agent run. The evaluator's
second execution hit "relation already exists" and returned `exec_accuracy=0` before the
test_case had a chance to run.

The test_case functions are self-contained: they do their own `DROP IF EXISTS` cleanup,
then call `execute_queries(pred_sqls, db_name, conn)` to re-execute the DDL, then assert.
Pre-executing in the evaluator was both redundant and destructive.

**Example test_case (M_1):**
```python
def test_case(pred_sqls, sol_sqls, db_name, conn):
    execute_queries('DROP TABLE IF EXISTS high_risk_alerts;', db_name, conn)
    execute_queries(pred_sqls, db_name, conn)       # <-- DDL runs here
    count = execute_queries('SELECT COUNT(*) FROM high_risk_alerts;', db_name, conn)[0][0][0]
    assert count == 3, f'Expected 3 rows, got {count}.'
    execute_queries('DROP TABLE IF EXISTS high_risk_alerts;', db_name, conn)
```

#### Pattern B — TypeError (M_2, M_6, M_7, M_9, M_10)

```
ddl_error=None
test_case_error="runtime_error: TypeError: 'int' object is not subscriptable"
exec_accuracy=0.0
```

**Root cause:** The official BIRD-Interact `execute_queries` contract returns a
**list-of-result-sets**: one list of rows per SQL statement. Test cases use 3-level
indexing `result[0][0][0]` meaning:
- `[0]` → result set for the first SQL statement
- `[0]` → first row (tuple)
- `[0]` → first column value (scalar)

Our `_execute_queries` shim returned a **flat list of rows from the last statement**:
`results = list(cur.fetchall())` was overwritten on each iteration and returned as-is.
So `result[0]` gave a row tuple `(42,)`, then `result[0][0]` gave `42` (int), then
`result[0][0][0]` raised `TypeError: 'int' object is not subscriptable`.

**Example test_case (M_2):**
```python
view_count = execute_queries(
    'SELECT COUNT(*) FROM v_plant_performance_overview;', db_name, conn
)[0][0][0]   # result_set[0] → row[0] → column[0]
```

---

## Fixes applied

Both bugs are in `harness/evaluators/sql_exec.py`.

### Fix 1 — `_execute_queries` returns list-of-result-sets

**File:** `harness/evaluators/sql_exec.py`, inside `_run_test_case_sandboxed`

```python
# Before (wrong — flat rows of last statement only):
results = []
for sql in ...:
    cur.execute(sql)
    if cur.description:
        results = list(cur.fetchall())   # overwrites on each statement
cur.close()
return results

# After (correct — list-of-result-sets, one per SQL statement):
all_results: list[list] = []
for sql_stmt in ...:
    cur.execute(sql_stmt)
    if cur.description:
        all_results.append(list(cur.fetchall()))
    else:
        all_results.append([])   # DDL appends empty list, not nothing
cur.close()
return all_results
```

Notes:
- Always uses outer closure `conn` — ignores the `_db_name`/`_password` positional args
  (shim runs everything in the evaluator's transaction, not a new connection per call).
- DDL statements (no `cur.description`) append `[]` so index arithmetic still works.
- On exception: appends `[]` then rolls back, so subsequent statements in the same call
  can still run.

### Fix 2 — remove DDL pre-execution from `_score_ddl_with_test_cases`

**File:** `harness/evaluators/sql_exec.py`, in `_score_ddl_with_test_cases`

Removed the entire "Execute agent's DDL" block (the `dc.execute(gen_sql)` block and its
`except` branch that returned early with `ddl_error`). Replaced with a comment explaining
why:

```python
# NOTE: test_case Python functions are self-contained — they call
# execute_queries(pred_sqls, ...) to run the agent's DDL themselves
# (after their own DROP IF EXISTS cleanup). Do NOT pre-execute gen_sql
# here: the agent's execute_sql MCP tool already committed the DDL to
# the template DB during the agent run, so a second execution would
# raise "relation already exists" before the test_case gets to clean up.
```

The `preprocess_sqls` block (for setting up pre-conditions like seeding rows) is kept —
that is genuinely needed before the test_case runs.

---

## Protocol: how M_ evaluation works after this fix

```
_score_ddl_with_test_cases(gen_sql, gold_sqls, test_cases, preprocess_sqls, conn, db_name)
  1. SET AUTOCOMMIT=False; SAVEPOINT sql_exec_task
  2. Run preprocess_sqls (seeding pre-conditions — NOT the agent's DDL)
  3. For each test_case Python string:
       a. compile + exec(test_case_src, namespace)
             namespace provides: execute_queries shim, pred_sqls=[gen_sql], sol_sqls=gold_sqls
       b. test_case() does: DROP IF EXISTS → execute_queries(pred_sqls,...) → assertions → cleanup
       c. AssertionError → fail with assertion_failed reason
       d. RuntimeError → fail with runtime_error reason
  4. ROLLBACK TO SAVEPOINT (restores template DB to pre-task state)
  5. Return exec_accuracy=1.0 if all assertions passed, else 0.0
```

The SAVEPOINT ensures the template DB is left clean for subsequent tasks even when test_cases
add/drop tables.

---

## Test results

```
73 passed in 0.11s
```

All 73 tests in `tests/test_sql_exec_comparator.py` and `tests/test_user_sim_router.py` pass.
Notable tests that exercise the fixed paths:

- `TestRunTestCaseSandboxed::test_execute_queries_receives_shim` — verifies the shim is
  present in the namespace (was NameError before the DDL work in the prior session)
- `TestRunTestCaseSandboxed::test_passing_assertion` — end-to-end test_case execution
- `TestRunTestCaseSandboxed::test_failing_assertion` — assertion_failed reason reported

---

## Expected score after this fix

| Category | Before | Expected |
|---|---|---|
| Q_ (20 tasks) | 6/20 | 6/20 (unchanged — Q_ uses `_score_pair`, not `_score_ddl_with_test_cases`) |
| M_ (10 tasks) | 0/10 | ≥3/10 — depends on agent SQL correctness; evaluation path is now unblocked |
| **Total** | **6/30** | **≥9/30** |

M_ score depends on the agent writing valid DDL that satisfies each test_case's assertions.
The evaluator was the bottleneck; now it will pass/fail on actual SQL correctness.

Run to verify:
```bash
source ship/.envrc
export TASTING_DB_DSN=postgresql://postgres:postgres@127.0.0.1:55432/postgres
tasting run --cell bird-interact/brain-agentic
```

---

## Remaining known gaps

| Issue | Impact | Next step |
|---|---|---|
| Q_ reasoning drift (14/20 failing despite gold KB retrieved) | Medium | Prompt work: aggregation grain, join selection, abstain heuristic |
| `solar_panel_5` 0 turns / $0.000 | Low | Investigate runner crash or budget error (may be task parse issue) |
| Turn budget flat at 25 (not paper's `B = 6 + 2·m_amb`) | Low | Budget injection as orchestrator prompt-suffix (separate bead) |
| HKB-JSON corpus path | Low | `_brain_seed.py` has the ingest code; needs `bird_interact.py` to pass `corpus_kind="hkb-json"` |
| `temperature=0` for paper comparability | Low | Check Claude Agent SDK exposure; document divergence if missing |

---

## Files changed this session

| File | Change |
|---|---|
| `harness/evaluators/sql_exec.py` | Fix `_execute_queries` to return list-of-result-sets; remove DDL pre-execution from `_score_ddl_with_test_cases` |
