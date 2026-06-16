# CE Value — insider_trading benchmark, 2026-06-06

> **Bottom line:** CE shows a net +1 task on the evaluatable set (7/24 vs 6/24 for A1 on the same tasks), with one true CE-only solve and zero genuine regressions. However, 6/30 tasks (20%) hit the $1 budget cap in A2, making the comparison noisy — one of those capped tasks was an A1 solve that CE never got to attempt. The flat KB oracle is again counterproductive (A0=30% > A1=23%), continuing a consistent cross-domain pattern.

---

## Top-line comparison

| | Without CE (A0) | Flat KB (A1) | With CE (A2) | CE vs A1 lift |
|---|---|---|---|---|
| **Tasks solved** | 9 / 30 | 7 / 30 | **7 / 24¹** | **+1 task on comparable set** |
| **Solve rate (all tasks)** | 30.0% | 23.3% | **29.2%** | — (incomparable denominators) |
| **Solve rate (24 evaluated)** | — | 6 / 24 (25.0%) | **7 / 24 (29.2%)** | **+4.2 pp** |
| **True CE regressions** | — | — | **0** | task_14 was budget-capped, not a CE error |
| **CE-only solves** | — | — | **1** | task_18 |
| **Budget cap errors** | 0 | 0 | **6** | tasks 5, 12, 14, 15, M_2, M_10 |
| **Retrieval recall@5** | n/a | n/a | 28.2% | |
| **Retrieval recall@10** | n/a | n/a | 41.5% | |
| **Cost / task** | $0.304 | $0.206 | $0.422 | +$0.216 (+105%) vs A1 |

> ¹ **6 A2 tasks errored** (`Reached maximum budget ($1)`): insider_trading_5, _12, _14, _15, M_2, M_10. The eval denominator for A2 is 24. Task_14 was solved by both A0 and A1 but budget-capped in A2 — the most impactful miss.

---

## Budget cap — the dominant uncertainty

6 of 30 A2 tasks (20%) hit the $1 ceiling. This is the highest budget cap rate across all domains tested:

| Domain | A2 budget cap errors |
|---|---|
| solar_panel | 0 / 30 |
| exchange_traded_funds | 0 / 28 |
| mental_health | 1 / 26 |
| robot_fault_prediction | 0 / 17 |
| **insider_trading** | **6 / 30** |

Insider trading queries are expensive — the domain likely involves complex temporal joins, aggregations across transaction and company tables, and disambiguation of trading windows. CE adds latency and cost on top of already-expensive tasks. At $0.42/task average on the 24 that completed, several tasks were clearly approaching or exceeding the cap.

**Task_14 is the critical case**: A0 and A1 both solved it, A2 was capped. This task is likely CE-solvable (it's not fundamentally hard — the noop baseline got it), and the cap prevented CE from demonstrating whether it helps or hurts here.

---

## Flat KB is counterproductive (third domain, strongest signal)

| Domain | A0 | A1 | A1 vs A0 |
|---|---|---|---|
| solar_panel | 17% | 17% | 0 pp |
| mental_health | 12% | 8% | −4 pp |
| exchange_traded_funds | 0% | 11% | +11 pp (only domain KB helped) |
| robot_fault_prediction | 35% | 35% | 0 pp |
| **insider_trading** | **30%** | **23%** | **−7 pp** |

A1 lost 2 tasks vs A0 (tasks 17 and 19 solved by A0 only). On insider trading, the KB oracle appears to consume extra turns on unproductive lookups, steering the agent away from SQL it could have written from schema alone. ETF remains the only domain where A1 > A0 (possibly because of its JSONB schema where domain hints are essential).

---

## Per-task outcome matrix

`✓` = SQL executed correctly · `✗` = failed · `⊘` = budget cap (unobservable)

| Task | A0 (schema only) | A1 (flat KB) | A2 (CE) | CE effect |
|---|:---:|:---:|:---:|---|
| insider_trading_1 | ✗ | ✗ | ✗ | still open |
| insider_trading_2 | ✗ | ✗ | ✗ | still open |
| insider_trading_3 | ✗ | ✗ | ✗ | still open |
| insider_trading_4 | ✗ | ✗ | ✗ | still open |
| insider_trading_5 | ✗ | ✗ | ⊘ | budget cap (A0+A1 failed anyway) |
| insider_trading_6 | ✗ | ✗ | ✗ | still open |
| insider_trading_7 | ✗ | ✗ | ✗ | still open |
| insider_trading_8 | ✗ | ✗ | ✗ | still open |
| insider_trading_9 | ✗ | ✗ | ✗ | still open |
| insider_trading_10 | ✗ | ✗ | ✗ | still open |
| insider_trading_11 | ✗ | ✗ | ✗ | still open |
| insider_trading_12 | ✗ | ✗ | ⊘ | budget cap (A0+A1 failed anyway) |
| insider_trading_13 | ✗ | ✗ | ✗ | still open |
| insider_trading_14 | ✓ | ✓ | ⊘ | **budget cap — CE never ran** |
| insider_trading_15 | ✗ | ✗ | ⊘ | budget cap (A0+A1 failed anyway) |
| insider_trading_16 | ✗ | ✗ | ✗ | still open |
| insider_trading_17 | ✓ | ✗ | ✗ | A0-only (schema sufficient) |
| insider_trading_18 | ✗ | ✗ | ✓ | **CE solved** |
| insider_trading_19 | ✓ | ✗ | ✗ | A0-only (schema sufficient) |
| insider_trading_20 | ✓ | ✓ | ✓ | both correct |
| insider_trading_M_1 | ✓ | ✓ | ✓ | both correct |
| insider_trading_M_2 | ✗ | ✗ | ⊘ | budget cap (A0+A1 failed anyway) |
| insider_trading_M_3 | ✗ | ✗ | ✗ | still open |
| insider_trading_M_4 | ✓ | ✓ | ✓ | both correct |
| insider_trading_M_5 | ✓ | ✓ | ✓ | both correct |
| insider_trading_M_6 | ✗ | ✗ | ✗ | still open |
| insider_trading_M_7 | ✗ | ✗ | ✗ | still open |
| insider_trading_M_8 | ✓ | ✓ | ✓ | both correct |
| insider_trading_M_9 | ✓ | ✓ | ✓ | both correct |
| insider_trading_M_10 | ✗ | ✗ | ⊘ | budget cap (A0+A1 failed anyway) |

**Summary:** 6 tasks all correct · **1 CE-only solve** · 0 true CE regressions · 2 A0-only (schema sufficient) · 5 budget caps (unobservable, all failed by A0+A1 too) · **1 critical budget cap** (task_14, both baselines solved it) · 16 still open.

---

## CE signal: cautiously positive

On the 24 tasks A2 evaluated: CE got 7 correct vs A1's 6 on those same tasks (+1 task, +4.2 pp). With zero genuine regressions, this is structurally a cleaner positive signal than mental_health (which had 1 regression) — but the budget cap on task_14 means CE's true comparison point is unknowable.

The retrieval recall@10 of 41.5% is mid-range across domains. CE is finding relevant context on roughly 4 in 10 tasks, but translating that into correct SQL only on 1 additional task beyond the baseline. Insider trading's complex temporal and regulatory logic likely requires the agent to combine CE knowledge with schema inspection in ways the current A2 arm (which disables schema tools) doesn't support.

---

## Run metadata

| | A0 (schema only) | A1 (flat KB) | A2 (CE) |
|---|---|---|---|
| Run ID | `run_4f33b3ba6d1b` | `run_aac701f223e0` | `run_5e4839f871ac` |
| Infra hash | `41b0877` | `41b0877` | `41b0877` |
| Seed | 42 | 42 | 42 |
| Tasks | 30 | 30 | 24 (6 budget cap) |
| Brain project | — | — | `4ecea6d7-38f0-48d1-b838-d5ed8b5bb97d` |

---

## Next steps

1. **Raise the budget cap to $2** — 6/30 tasks capped is too high to draw conclusions; task_14 alone justifies this
2. **Run an additive A2+ arm** — keep schema tools on; insider trading tasks appear to need both domain knowledge and schema access simultaneously
3. **Root-cause tasks 17 and 19** — these are A0-only solves (schema was sufficient, KB and CE both failed); understanding why would clarify where CE context is noise vs signal
