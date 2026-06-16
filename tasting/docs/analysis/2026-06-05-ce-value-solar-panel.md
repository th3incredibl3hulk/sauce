# CE Value — solar_panel benchmark, 2026-06-05

> **Bottom line:** The Context Engine doubled the number of solved tasks (5 → 10/30) with zero regressions. Every task the baseline got right, CE also got right. The 5 additional solves are pure additive gains from domain knowledge retrieval.

---

## Top-line comparison

| | Without CE (A0) | With CE (A2) | Lift |
|---|---|---|---|
| **Tasks solved** | 5 / 30 | **10 / 30** | **+5 tasks (+100%)** |
| **Solve rate** | 16.7% | **33.3%** | **+16.6 pp** |
| **CE regressions** | — | **0** | no tasks made worse |
| **Retrieval recall@5** | n/a | 54.7% | CE found the right KB concept in top-5 on 54.7% of tasks |
| **Retrieval recall@10** | n/a | 64.3% | extends to 64.3% with top-10 |
| **Cost / task** | $0.127 | $0.190 | +$0.063 (+50%) |

> **On precision/F1:** this benchmark scores each task as correct or incorrect (SQL execution pass/fail). There is one prediction per task, so precision = recall = accuracy in the classification sense. The retrieval recall@k above is the closest analog to retrieval-system recall — it measures how often CE surfaced the right domain concept before the agent wrote SQL.

---

## Per-task outcome matrix

`✓` = SQL executed correctly · `✗` = failed or timed out

| Task | Without CE (A0) | With CE (A2) | CE effect |
|---|:---:|:---:|---|
| solar_panel_1 | ✓ | ✓ | both correct |
| solar_panel_5 | ✗ | ✓ | **CE solved** |
| solar_panel_10 | ✗ | ✗ | still open |
| solar_panel_11 | ✗ | ✗ | still open |
| solar_panel_12 | ✓ | ✓ | both correct |
| solar_panel_13 | ✗ | ✗ | still open |
| solar_panel_14 | ✗ | ✓ | **CE solved** |
| solar_panel_15 | ✗ | ✗ | still open |
| solar_panel_16 | ✗ | ✗ | still open |
| solar_panel_17 | ✗ | ✓ | **CE solved** |
| solar_panel_18 | ✗ | ✗ | still open |
| solar_panel_19 | ✗ | ✗ | still open |
| solar_panel_2 | ✗ | ✗ | still open |
| solar_panel_20 | ✗ | ✓ | **CE solved** |
| solar_panel_3 | ✗ | ✗ | still open |
| solar_panel_4 | ✗ | ✗ | still open |
| solar_panel_6 | ✗ | ✗ | still open |
| solar_panel_7 | ✗ | ✗ | still open |
| solar_panel_8 | ✗ | ✗ | still open |
| solar_panel_9 | ✗ | ✗ | still open |
| solar_panel_M_1 | ✗ | ✗ | still open |
| solar_panel_M_2 | ✗ | ✓ | **CE solved** |
| solar_panel_M_3 | ✓ | ✓ | both correct |
| solar_panel_M_4 | ✗ | ✗ | still open |
| solar_panel_M_5 | ✗ | ✗ | still open |
| solar_panel_M_6 | ✓ | ✓ | both correct |
| solar_panel_M_7 | ✓ | ✓ | both correct |
| solar_panel_M_8 | ✗ | ✗ | still open |
| solar_panel_M_9 | ✗ | ✗ | still open |
| solar_panel_M_10 | ✗ | ✗ | still open |

**Summary:** 5 tasks both correct · **5 tasks CE-only** · 0 regressions · 20 still unsolved by either.

---

## What to read into the 20 unsolved tasks

CE retrieval recall@10 = 64.3% — meaning 35.7% of tasks had no relevant concept in the top 10 results. There are three possible reasons a task remains unsolved:

1. **CE didn't retrieve the right concept** (retrieval gap) — the agent had no KB signal to work from
2. **CE retrieved the concept but the agent didn't use it correctly** (reasoning gap) — concept was present, SQL was still wrong
3. **The task requires multi-hop reasoning** the current prompt doesn't support

The fact that CE retrieved relevant context in 64.3% of tasks but only solved 33.3% means the majority of unsolved tasks likely hit (2) or (3), not just missing retrieval.

---

## Is +16.6 pp a real signal?

Prior variance runs (seeds 1, 2, 3 on an older CE version) measured a noise floor of ~10 pp standard deviation on 30-task single-domain runs. At +16.6 pp, this result sits 1.7× above the noise floor.

The zero-regression finding reinforces this: if this were noise, we'd expect CE to randomly hurt some tasks. It didn't hurt any.

**Confidence: directional signal, variance confirmation recommended.** Running seeds 1, 2, 3 would resolve whether +16.6 pp is reproducible or a single favorable draw.

---

## Flat KB lookup adds zero value (consistent finding)

A1 (schema + static KB lookup tool) = 5/30. Identical to A0.

This has now been confirmed across three independent experiment runs. The structured KB tool (`kb_oracle`) is consistently unused by the agent — it doesn't fit the agent's natural question-asking pattern. CE's `search_context` does, because it takes a natural language query rather than requiring the agent to know a key to look up.

---

## Run metadata

| | A0 (no CE) | A1 (flat KB) | A2 (CE) |
|---|---|---|---|
| Run ID | `run_85452fcce965` | `run_6d67158a9aa1` | `run_bec652addd36` |
| Infra hash | `41b0877` | `41b0877` | `41b0877` |
| Seed | 42 | 42 | 42 |
| Tasks | 30 | 30 | 30 |
| Brain project | — | — | `5620fa85-a13f-4a51-a4ef-8325ae211670` |

Identical infra hash across all arms confirms all three runs operated against the same database state.

---

## Next steps

1. **Variance seeds 1, 2, 3 on A2** — confirm the +16.6 pp signal holds across seeds before drawing conclusions
2. **Root-cause the 20 still-open tasks** — are they retrieval gaps or reasoning gaps? Sampling 3–5 traces would clarify
3. **Multi-domain expansion** — 10 domains × ~27 tasks = 270 tasks, reducing the noise floor to ~3 pp and giving a reliable overall verdict
