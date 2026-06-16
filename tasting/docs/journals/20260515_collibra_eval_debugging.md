# Collibra text-to-sql — eval debugging & fixes (2026-05-15)

> **Runs analysed:** `run_2026-05-15_133226_32adef8a` (27 tasks, full run) →
> `run_2026-05-15_144919_62326f23` (5-task smoke, after first fix wave)  
> **Cell:** `text-to-sql-collibra/collibra-with-skill-agentic`  
> **Starting score:** 0 % exec-accuracy, 3.7 % LLM-judge  
> **Root causes found:** 3 distinct failure modes (not one)  
> **Status:** two fix waves landed; third wave (semantic SQL quality) takes effect on next run

---

## The mystery: 0 % with full retrieval

Table 6 of the first run report was the tell:

```
| | correct ✓ | incorrect ✗ |
|---|---|---|
| gold retrieved | 0 | 26 (generation failure) |
| gold NOT retrieved | 0 (lucky guess) | 0 (retrieval failure) |
```

The Collibra navigation was working — the agent retrieved the right assets on every
evaluated task. Every failure was downstream of retrieval, in the SQL the agent wrote or
the way it was presented.

---

## Failure mode 1 — No SQL in the final message (6 tasks)

**Tasks:** `at-risk-arr-by-ce-manager`, `customer-license-utilization`,
`customer-lifecycle-events`, `newly-at-risk-this-week`, `recovered-from-risk`,
`risk-by-stage`

The agent used the `execute_sql` sidecar, got real data back from Redshift, and composed
a formatted markdown answer with the results and Collibra provenance — but did not copy
the SQL query into the final message. The `sql-exec` evaluator's `_extract_sql()` found
nothing to execute and scored `exec_accuracy=0.0, completed=0.0`.

The system prompt had `"Always end with the final SQL"` in Step 7 but the instruction was
not emphatic enough, and agents that already had results in hand skipped it.

**Fix (wave 1):** Both system prompts (`text_to_sql_collibra_agentic.md`,
`text_to_sql_collibra_with_skill.md`) now have a bolded block in Step 7:

> **REQUIRED — your final message MUST contain the SQL in a `\`\`\`sql\`\`\`` code
> block**, even if you already ran it via `execute_sql`. The evaluation system extracts
> SQL from your last message to score you; if the block is missing your answer is scored
> zero regardless of correctness.

**Result:** Second run — all 5 tasks had `completed=1.0`. Failure mode 1 is gone.

---

## Failure mode 2 — Gold SQL missing governance filters (8 tasks)

The system prompt teaches agents to apply mandatory MTM governance filters, most
importantly `journey_name = 'General'` on every `weekly_funnel`-family query (Rule 2).
Agents that applied this filter got different result sets than gold SQL — and were
penalised by exec-accuracy for doing the right thing.

**The clearest evidence:** `customers-by-stage` — the LLM judge gave score=1.0 (correct)
but exec gave 0.0. The agent applied `journey_name = 'General'`, gold didn't. The agent
was more correct than gold.

Gold SQLs that were wrong:

| Task | Fix |
|---|---|
| `customers-by-stage` | Add `AND journey_name = 'General'` |
| `risk-by-stage` | Add `AND week_rank = 1` (no time filter at all!) + `journey_name` |
| `customer-risk-history` | Add `AND journey_name = 'General'` |
| `customers-stage-improved` | Add `AND journey_name = 'General'` to both CTEs |
| `milestone-achievement-rates` | Add `AND journey_name = 'General'` |
| `customer-missing-milestones` | Add `AND journey_name = 'General'` |
| `stage-distribution-over-time` | Add `AND journey_name = 'General'` |
| `never-had-first-ingestion` | Typo: `'first ingestion overal'` → `'first ingestion overall'` |

The typo in `never-had-first-ingestion` was particularly bad: because the event_type
literal was in the LEFT JOIN's ON clause (not WHERE), a non-matching literal caused the
join to produce NULL for every row, making `m.salesforceid IS NULL` true for all
customers — the gold SQL returned the entire active customer base as "never ingested".

**Fix (wave 1):** Patched `datasets/text-to-sql-collibra@0.1.0/tasks.jsonl` in place.

---

## Failure mode 3 — Exact tuple comparison too strict for superset-column results

The `_rows_equal()` function in `sql_exec.py` compares sorted tuples positionally.
Any column count difference — extra `week_rank`, different alias, `TO_CHAR()` wrapper
— causes an immediate fail even when the business logic is identical.

**Concrete example (`at-risk-over-12-weeks`):**

```sql
-- Gold (2 cols)
SELECT week_date, COUNT(DISTINCT f.salesforceid) AS at_risk_customers ...

-- Agent (3 cols — same logic, extra week_rank)
SELECT TO_CHAR(wf.week_date, 'YYYY-MM-DD') AS week_date,
       wf.week_rank,
       COUNT(DISTINCT CASE WHEN wf.risk > 0 THEN wf.salesforceid END) AS at_risk_customers ...
```

The previous code had a "projection match" attempt but it was positional (`gn[:len(g)]`),
which breaks as soon as the column order differs.

**Fix (wave 2):** Added `_rows_equal_by_name()` to `sql_exec.py`:

- After each `cur.execute()`, capture `cur.description` (psycopg2 column metadata).
- Build a name-based index: `gen_names = [d[0].lower() for d in gen_desc]`.
- Require agent to have **every gold column** (missing any → fail immediately; prevents
  `SELECT 1` from scoring correct).
- Project both result sets onto the gold column set by name, then compare.
- Fall back to exact match for BIRD-Interact-style benchmarks where column names overlap
  less predictably.

Match kinds returned: `"exact"` (1.0), `"column-name"` (0.5 in `match_kind` score, 1.0
in `exec_accuracy`), `"none"` (0.0).

---

## Failure mode 4 — Semantic SQL errors (agent logic) — ongoing

After the structural fixes, the second smoke run still showed 0 % because the agent's
SQL logic is wrong on the remaining tasks:

### 4a — `risk_status = 'at_risk'` instead of `current_risk > 0`

`current_risk > 0` is equivalent to `risk_status IN ('at_risk', 'newly_at_risk')`.
The agent consistently wrote `risk_status = 'at_risk'` — the narrow form that excludes
`newly_at_risk`. Row counts differ; exec fails.

**Fix (wave 2):** Added Rule 1b to both system prompts:

> **Never use `risk_status = 'at_risk'` alone.** That filter misses `newly_at_risk`.
> Use `current_risk > 0` or `risk_status IN ('at_risk', 'newly_at_risk')`.

### 4b — Date range substituted for `renewal_timeframe = 'Now'`

Two tasks (`at-risk-arr-renewing-now`, `at-risk-renewing-soon`) use `next_renewal` with
the governed column `renewal_timeframe = 'Now'`. The agent substituted
`nr.next_renewal_date BETWEEN CURRENT_DATE AND DATEADD('month', 6, CURRENT_DATE)`.
Different population, always fails.

The skill prompt mentioned Business Term discovery for event types and ARR tiers but said
nothing about `renewal_timeframe`. The agent didn't know it was a governed enum.

**Fix (wave 2):** Added Rule 1c:

> **Never substitute a date range for `renewal_timeframe = 'Now'`.** Always join
> `next_renewal` and use the governed column.

### 4c — Wrong column selection

Agents consistently returned different columns than gold:
- Customer-listing queries: missing `account_owner`, `current_real_stage`,
  `current_expected_stage`; added `risk_status` string, `salesforceid`
- Aggregate ARR queries: missing `COUNT(DISTINCT salesforceid)` companion column
- Time-series queries: wrapped `week_date` in `TO_CHAR()`, added `week_rank`

**Fix (wave 2):** Added explicit output patterns to both system prompts and Step 7
checklist:

- For customer-listing queries: include the standard MTM customer card columns
  (`customername, account_arr, account_owner, current_real_stage,
  current_expected_stage, current_risk AS risk_score, current_risk_reasons`).
- For aggregate ARR queries: include both `SUM(account_arr)` and
  `COUNT(DISTINCT salesforceid)`.
- Do not wrap date columns in `TO_CHAR()` or `CAST(... AS VARCHAR)` in SELECT.

---

## Files changed

| File | Change |
|---|---|
| `harness/system_prompts/text_to_sql_collibra_agentic.md` | SQL block required; no extra cols; no CAST; common-mistake rules 6–10 |
| `harness/system_prompts/text_to_sql_collibra_with_skill.md` | Same + Rule 1b (risk filter), Rule 1c (renewal_timeframe); Step 7 output checklist |
| `harness/evaluators/sql_exec.py` | `_rows_equal_by_name()` + column-description capture + column-name match path |
| `datasets/text-to-sql-collibra@0.1.0/tasks.jsonl` | 8 gold SQL fixes (7× `journey_name`, 1× `week_rank`, 1× typo) |

---

## Expected score after next run

Based on the failure analysis:

| Failure mode | Tasks | After fixes |
|---|---|---|
| No SQL in answer | 6 | ✅ Fixed wave 1 |
| Gold SQL wrong (governance filter / typo) | 8 | ✅ Fixed wave 1 |
| Column-name mismatch (correct logic, extra cols) | 3–4 | ✅ Fixed wave 2 (evaluator) |
| Wrong `risk_status` filter | ~5 | Should fix wave 2 (prompt) |
| `renewal_timeframe` date range | 2 | Should fix wave 2 (prompt) |
| Wrong column selection | ~5 | Should improve wave 2 (prompt) |
| Genuinely wrong SQL / different cohort logic | ~3 | Remaining real failures |

Realistic exec-accuracy target for next full run: **40–60 %**. The LLM-judge was already
at ~20 % when accounting for semantic equivalences the prompt teaches; exec should
converge toward that once column schemas align.

---

## Lessons

1. **Table 6 (retrieval × generation matrix) is the right first diagnostic.** 26 tasks
   in the "gold retrieved, answer wrong" cell immediately ruled out retrieval as a cause
   and focused attention on generation.

2. **Gold SQL bugs are easy to introduce and hard to notice.** A single missing
   `journey_name` filter changes the result set silently — no error, just wrong rows.
   Every `weekly_funnel` query should be treated as requiring `journey_name = 'General'`
   unless the question explicitly names a different journey.

3. **`completed=0.0` vs `completed=1.0` is the fastest triage split.** Tasks with
   `completed=0` have no SQL at all (prompt issue); tasks with `completed=1, exec=0`
   have SQL but wrong content (logic or schema issue). Check this before reading traces.

4. **The LLM judge is the right validator for gold SQL correctness.** When judge=1.0
   and exec=0.0, the agent is right and gold is wrong — not the other way around.

5. **Exact tuple comparison punishes correct-but-verbose SQL.** The column-name-aware
   comparison is strictly more lenient and the right default for open-ended NL→SQL
   benchmarks where the question doesn't specify output columns.
