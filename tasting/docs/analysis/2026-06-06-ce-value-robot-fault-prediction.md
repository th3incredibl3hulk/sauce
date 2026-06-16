# CE Value — robot_fault_prediction benchmark, 2026-06-06

> **Bottom line:** CE underperformed the baseline (-6 pp vs A1). A0 and A1 were identical (6/17, 35%), while CE managed only 5/17 (29%) due to one regression with zero new solves. CE retrieval quality was the best of the three new domains (recall@10 = 49%), yet it still couldn't translate that retrieval into new correct SQL — suggesting a reasoning gap rather than a knowledge gap. All solves across all arms came from M_ (meta) tasks; the 10 numbered tasks were completely unsolvable by every approach.

---

## Top-line comparison

| | Without CE (A0) | Flat KB (A1) | With CE (A2) | CE vs A1 lift |
|---|---|---|---|---|
| **Tasks solved** | 6 / 17 | 6 / 17 | **5 / 17** | **-1 task (-6%)** |
| **Solve rate** | 35.3% | 35.3% | **29.4%** | **-5.9 pp** |
| **CE regressions** | — | — | **1** | task M_3 solved by A0+A1, not A2 |
| **CE-only solves** | — | — | **0** | no tasks uniquely solved by CE |
| **Retrieval recall@5** | n/a | n/a | 28.4% | CE found right concept top-5 on 28.4% of tasks |
| **Retrieval recall@10** | n/a | n/a | 49.0% | extends to 49.0% with top-10 |
| **Cost / task** | $0.193 | $0.164 | $0.345 | +$0.181 (+110%) vs A1 |

---

## Flat KB adds zero value (consistent finding)

A0 = A1 = 6/17 (35.3%), identical solve rates, identical solved tasks. The flat KB oracle (`get_knowledge_definition`) is again unused or unhelpful — no tasks were unlocked by it. This is the third domain confirming this pattern (also seen in solar_panel and mental_health A0≈A1).

---

## Per-task outcome matrix

`✓` = SQL executed correctly · `✗` = failed or timed out

| Task | A0 (schema only) | A1 (flat KB) | A2 (CE) | CE effect |
|---|:---:|:---:|:---:|---|
| robot_fault_prediction_1 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_3 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_4 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_5 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_6 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_7 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_8 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_10 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_11 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_12 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_M_1 | ✓ | ✓ | ✓ | both correct |
| robot_fault_prediction_M_2 | ✓ | ✓ | ✓ | both correct |
| robot_fault_prediction_M_3 | ✓ | ✓ | ✗ | **CE regression** |
| robot_fault_prediction_M_4 | ✓ | ✓ | ✓ | both correct |
| robot_fault_prediction_M_5 | ✓ | ✓ | ✓ | both correct |
| robot_fault_prediction_M_7 | ✗ | ✗ | ✗ | still open |
| robot_fault_prediction_M_8 | ✓ | ✓ | ✓ | both correct |

**Summary:** 5 tasks all correct · **1 CE regression** · 0 CE-only solves · 11 still unsolved.

---

## The numbered vs M_ task divide

Every single solved task across all three arms is an `M_` (meta) task. The 10 numbered tasks (1–12 with gaps) scored 0% across all arms. This structural divide suggests the numbered tasks require domain-specific knowledge or query patterns that are entirely absent from both the flat KB and CE. Alternatively, they may involve more complex multi-table joins that exceed the current reasoning capability regardless of knowledge source.

CE retrieval invocations averaged ~2.9 per task — the agent was actively using Brain — but on numbered tasks, nothing it retrieved helped.

---

## The regression on M_3

`robot_fault_prediction_M_3` was solved by both A0 (schema-only) and A1 (flat KB) but not by A2 (CE). In A2, schema tools are disabled; the agent must rely entirely on Brain's KB for schema structure. Brain retrieved something for this task (recall@10 = 49% overall) but apparently returned context that led the agent to write wrong SQL for M_3. This is a precision failure: retrieved context was present but incorrect for this specific query.

---

## CE retrieval quality vs solve rate

Robot has the best retrieval recall of the three new domains (recall@10 = 49% vs 34.4% ETF, 27.9% MH), yet the worst CE outcome (-6 pp vs A1). This decoupling of retrieval quality from task success points to a **reasoning gap**: CE is finding relevant knowledge more reliably on robot, but the agent isn't translating that knowledge into correct SQL. Possible causes:

1. **Schema tool deprivation**: Robot's fault prediction tables have complex sensor data structures. Without `get_schema`, even good KB context can't compensate for not knowing the exact column layout.
2. **Retrieved concepts are too abstract**: Brain may be returning high-level fault taxonomy concepts rather than concrete column names, data types, and join keys that the SQL-writing agent needs.
3. **M_3 is a fragile solve**: It may be a query that is easy to get right by schema inspection but becomes harder when CE context adds noise to the agent's reasoning.

---

## Run note: duplicate instance detected

The robot_fault_prediction run was executed twice concurrently (a side-effect of the queue process triggering twice). Both instances completed independently with **identical scores** across all three arms (A0=35.3%, A1=35.3%, A2=29.4%, infra_hash=41b0877 for all six runs). The consistency across two independent concurrent runs validates the results. Instance 1 run IDs are used for this analysis.

---

## Run metadata

| | A0 (schema only) | A1 (flat KB) | A2 (CE) |
|---|---|---|---|
| Run ID | `run_f31ab9422874` | `run_13f9a014b9a8` | `run_fdc5f982a257` |
| Infra hash | `41b0877` | `41b0877` | `41b0877` |
| Seed | 42 | 42 | 42 |
| Tasks | 17 | 17 | 17 |
| Brain project | — | — | `aba7ecef-8e8b-41dd-9797-6dfb55e1f93c` |

Identical infra hash across all arms confirms all three runs operated against the same database state.

---

## Next steps

1. **Run an additive arm (A2+)** — keep schema tools enabled in the Brain arm to test CE as an *addition* rather than a *replacement* for schema inspection; this directly targets the schema-deprivation hypothesis
2. **Inspect M_3 trace** — understand why CE caused a regression on a task both baseline arms solved; this is the highest-leverage debugging point
3. **Improve robot KB content** — if retrieved concepts are too abstract (fault types rather than column semantics), targeted ingestion of schema annotations and example queries would raise the signal
4. **Variance seeds** — 17 tasks per arm gives a very high noise floor (~14 pp std dev); a -6 pp result is within noise; more seeds or cross-domain aggregation needed before concluding CE hurts on robot
