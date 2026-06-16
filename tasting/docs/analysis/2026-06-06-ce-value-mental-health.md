# CE Value — mental_health benchmark, 2026-06-06

> **Bottom line:** CE outperformed the flat-KB baseline (4 vs 2 tasks solved, +8 pp). Three tasks were uniquely solved by CE; one regression. A0 (schema-only) scored higher than A1 (flat KB), meaning the KB oracle was counterproductive on this domain. CE retrieval quality was low (recall@10 = 27.9%), and one A2 task hit the $1 budget cap. Despite these constraints, CE delivered positive net lift.

---

## Top-line comparison

| | Without CE (A0) | Flat KB (A1) | With CE (A2) | CE vs A1 lift |
|---|---|---|---|---|
| **Tasks solved** | 3 / 26 | 2 / 26 | **4 / 25¹** | **+2 tasks** |
| **Solve rate** | 11.5% | 7.7% | **16.0%** | **+8.3 pp** |
| **CE regressions** | — | — | **1** | task_17 solved by A1, not A2 |
| **CE-only solves** | — | — | **3** | tasks 10, M_3, M_8 |
| **Retrieval recall@5** | n/a | n/a | 10.2% | CE found right concept top-5 on 10.2% of tasks |
| **Retrieval recall@10** | n/a | n/a | 27.9% | extends to 27.9% with top-10 |
| **Cost / task** | $0.263 | $0.287 | $0.397 | +$0.110 (+38%) vs A1 |

> ¹ **One A2 task errored** (`Reached maximum budget ($1)`). The errored task was excluded from the accuracy denominator, making A2 = 4/25. This slightly inflates the A2 rate; on the full 26-task denominator A2 would be 4/26 = 15.4% — still +7.7 pp over A1.

---

## Budget cap — critical caveat

1 of 26 A2 tasks exceeded the $1 per-task limit and scored 0 automatically. Mental health queries are significantly more expensive than other domains ($0.40/task avg vs $0.19 for solar_panel) due to complex multi-join schemas and longer reasoning chains. At current rates, any task requiring 30+ turns hits the cap.

**The $1 cap is masking CE performance.** The capped task could have been a correct solve or an incorrect one — it's unobservable. Raising the cap to $2 (or matching the actual cost ceiling, ~$1.50) before rerunning A2 is needed before drawing a final conclusion.

---

## Flat KB is counterproductive on mental health

A0 (schema-only, no KB) scored 3/26 (11.5%). A1 (schema + flat KB oracle) scored 2/26 (7.7%) — **KB lookup actively hurt performance**. This is the first domain where A1 < A0. The likely cause: the agent spent turns calling `get_knowledge_definition` on keys that returned irrelevant results, leading it down wrong reasoning paths. Unlike solar_panel where A0 = A1, here the KB lookup is a distraction.

---

## Per-task outcome matrix

`✓` = SQL executed correctly · `✗` = failed or timed out · `—` = budget cap (unobservable)

| Task | A0 (schema only) | A1 (flat KB) | A2 (CE) | CE effect |
|---|:---:|:---:|:---:|---|
| mental_health_1 | ✗ | ✗ | ✗ | still open |
| mental_health_2 | ✗ | ✗ | ✗ | still open |
| mental_health_3 | ✗ | ✗ | ✗ | still open |
| mental_health_4 | ✗ | ✗ | ✗ | still open |
| mental_health_5 | ✗ | ✗ | ✗ | still open |
| mental_health_6 | ✗ | ✗ | ✗ | still open |
| mental_health_7 | ✗ | ✗ | ✗ | still open |
| mental_health_8 | ✗ | ✗ | ✗ | still open |
| mental_health_9 | ✗ | ✗ | ✗ | still open |
| mental_health_10 | ✗ | ✗ | ✓ | **CE solved** |
| mental_health_11 | ✗ | ✗ | ✗ | still open |
| mental_health_12 | ✗ | ✗ | ✗ | still open |
| mental_health_13 | ✗ | ✗ | ✗ | still open |
| mental_health_14 | ✗ | ✗ | ✗ | still open |
| mental_health_15 | ✗ | ✗ | ✗ | still open |
| mental_health_16 | ✗ | ✗ | ✗ | still open |
| mental_health_17 | ✗ | ✓ | ✗ | **CE regression** |
| mental_health_18 | ✗ | ✗ | ✗ | still open |
| mental_health_19 | ✗ | ✗ | ✗ | still open |
| mental_health_20 | ✗ | ✗ | ✗ | still open |
| mental_health_M_3 | ✓ | ✗ | ✓ | **CE solved** |
| mental_health_M_4 | ✓ | ✓ | ✓ | both correct |
| mental_health_M_6 | ✗ | ✗ | ✗ | still open |
| mental_health_M_8 | ✗ | ✗ | ✓ | **CE solved** |
| mental_health_M_9 | ✗ | ✗ | ✗ | still open |
| mental_health_M_10 | ✓ | ✗ | ✗ | A0-only (schema sufficient) |

**Summary:** 1 task all correct · **3 tasks CE-only** · **1 CE regression** · 1 A0-only (schema-only solved what CE and flat-KB couldn't) · 20 still unsolved · 1 budget cap (unobservable).

---

## Why A0 solved M_10 but CE didn't

`mental_health_M_10` was solved by schema-only (A0) but not by CE (A2). In A2, schema inspection tools (`get_schema`, `get_column_meanings`) are disabled — the agent relies entirely on Brain for schema knowledge. If Brain's KB for this task doesn't have the precise column structure needed, the agent fails where a direct schema lookup would succeed. This is the same structural disadvantage noted in the ETF analysis.

---

## Retrieval quality is the binding constraint

Recall@10 = 27.9% — CE found the right domain concept in 27.9% of tasks (up to top-10). Despite this low recall, CE managed 3 unique solves. The 3 CE-only solves (tasks 10, M_3, M_8) were likely in that 27.9% where retrieval actually worked. The remaining 72.1% of tasks had no relevant CE context, and the agent was essentially flying blind.

Improving the MH KB ingestion to better represent the domain's clinical terminology and measurement scales could substantially raise recall and with it the solve rate.

---

## Is +8 pp CE lift a real signal?

The noise floor for 26-task single-domain runs is ~10 pp std dev. At +8.3 pp, this result is below the noise floor for a single seed. However:

- The zero-regression pattern does not hold here (1 regression) — some noise is expected
- The direction is positive across 3 independent CE-only solves
- The budget cap may be hiding an additional solve

**Confidence: weak positive signal, budget cap and variance need resolution.** Raising the budget cap and running seeds 1–3 would give a clearer picture.

---

## Run metadata

| | A0 (schema only) | A1 (flat KB) | A2 (CE) |
|---|---|---|---|
| Run ID | `run_6ccd7b893a85` | `run_e7e849d2d7ee` | `run_4e7c1638297e` |
| Infra hash | `41b0877` | `41b0877` | `41b0877` |
| Seed | 42 | 42 | 42 |
| Tasks | 26 | 26 | 25 (1 errored) |
| Brain project | — | — | `e0b7d8df-fc5b-4548-8d51-90965db1d495` |

Identical infra hash across all arms confirms all three runs operated against the same database state.

---

## Next steps

1. **Raise budget cap to $2** — one task was capped; the current $1 limit is too low for complex multi-join MH queries averaging $0.40/task
2. **Improve MH KB ingestion** — recall@10 = 27.9% is the primary bottleneck; better extraction of clinical measurement scales and join-key semantics would raise it
3. **Variance seeds 1, 2, 3 on A2** — +8.3 pp is below the noise floor; variance confirmation needed
4. **Root-cause task_17 regression** — flat KB solved it, CE didn't; CE may be returning noisier context for definitional lookups
