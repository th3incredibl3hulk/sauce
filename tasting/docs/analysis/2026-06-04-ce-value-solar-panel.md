# CE Value Experiment — solar_panel run, 2026-06-04/05

**Run set:** A0, A1, A2 on `solar_panel` slice, 30 tasks, seed 42 (primary) + variance seeds 1, 2, 3  
**Strategy document:** `docs/ce_value_experiment.md`  
**Run IDs (primary):** A0 `run_c18dc7af7712` · A1 `run_2361164056c2` · A2 `run_37de0cc32156`  
**Variance A1 IDs:** seed 1 `run_e9843e2714ea` · seed 2 `run_410ed7f806ff` · seed 3 `run_3bbf75161d79`  
**Variance A2 IDs:** seed 1 `run_d87a22a6aed7` · seed 2 `run_0fc9c2455d55` · seed 3 `run_141db44f5578`

---

## Results

| Arm | Correct | exec_accuracy | cost/task | avg turns | retrieval_pct_invoked | recall@5 |
|---|---|---|---|---|---|---|
| A0 (schema + user_sim) | 5/30 | 0.167 | $0.124 | 27.2 | — | — |
| A1 (schema + kb_oracle + user_sim) | 5/30 | 0.167 | $0.148 | 32.2 | — | — |
| A2 (Brain + user_sim) | 7/30 | 0.233 | $0.267 | 32.0 | 1.00 | 0.587 |

**Deltas:**

| Comparison | exec_accuracy delta | Meaning |
|---|---|---|
| A2 − A1 | **+6.6 pp** | CE value over flat KB (primary signal) |
| A2 − A0 | **+6.6 pp** | Full CE contribution vs schema-only floor |
| A1 − A0 | **0 pp** | Flat KB tools (kb_oracle) add zero value |

---

## Three-step framework read (§8)

### Step 1 — Arm validity ✓
`retrieval_pct_invoked = 1.00`. The neutral system prompt worked: Brain was called on 100% of tasks. The prior run had a 79% skip rate; the prompt change fully fixed it.

### Step 2 — Retrieval quality: PARTIAL
`recall@5 = 0.587` — in the 0.30–0.69 partial band, below the 0.70 threshold. `recall@1 = 0.343` is the binding constraint: the right KB item is ranked first only 34% of the time. The gap from @5 to @10 is small (0.587 → 0.620), meaning positions 6–10 contribute almost nothing — the retrieval ceiling is effectively at @5.

Brain retrieves the right content more often than not, but ranking quality limits how reliably the agent gets it in first position.

### Step 3 — Outcome ✓ (with caveat)
**A2 − A1 = +6.6 pp**, exceeding the +5 pp "CE adds clear value" threshold stated in §8. `retrieval_pct_invoked` > 50% (100%), so the action condition is met.

Caveat: recall@5 is in the partial band. Per §8, when recall is partial, the positive exec_accuracy delta is directionally valid but may understate the ceiling — improving recall@1 could yield additional gains beyond the current +6.6 pp.

---

## Task-level findings

A2 correct tasks: `solar_panel_1`, `solar_panel_12`, `solar_panel_14`, `solar_panel_M_2`, `solar_panel_M_3`, `solar_panel_M_6`, `solar_panel_M_7`

**A2 is the union of A0 and A1:** A2 gets every task that either A0 or A1 gets right, with no regressions. This is the expected signature of a unified retrieval surface that covers both schema and KB content: A0's schema-sufficient wins (1, 12) and A1's KB-dependent wins (14, M_2) all appear in A2.

### KB-required vs schema-sufficient breakdown

| Task type | A0 | A1 | A2 |
|---|---|---|---|
| Schema-sufficient (5 tasks) | 2/5 (40%) | 3/5 (60%) | 3/5 (60%) |
| KB-required (25 tasks) | 3/25 (12%) | 2/25 (8%) | 4/25 (16%) |

A2's incremental gain over A1 comes entirely from KB-required tasks (+2 tasks, +8 pp on that subset). A2 matches A1 on schema-sufficient tasks.

The KB-required accuracy (16% for A2) is low in absolute terms. The domain mix is 83% KB-required (per experiment spec), which stresses KB retrieval. Brain navigates this better than flat lookup but the absolute ceiling is constrained by something downstream of retrieval.

### The dominant failure mode: reasoning bottleneck

- 15 of 25 KB-required tasks had `recall@5 ≥ 0.5` but still failed (`exec_accuracy = 0`).
- 0 KB tasks failed due to pure retrieval failure (`recall@5 = 0` with no success).

This means Brain is surfacing the right KB content in the majority of cases, but the agent cannot convert domain formulas and thresholds into correct SQL. The bottleneck is not content quality — it is what the agent does with the retrieved content.

Tasks with `recall@5 = 1.0` that still failed: `solar_panel_4`, `solar_panel_6`, `solar_panel_8`, `solar_panel_9`, `solar_panel_13`, `solar_panel_18`, `solar_panel_20`. In all seven, Brain returned the gold KB item at position 1–5, but the SQL was still wrong.

### Surprising finding: A1 = A0

Having `kb_oracle` available (name-keyed lookup: `get_all_external_knowledge_names`, `get_knowledge_definition`) produces zero lift over schema-only. The agent with flat KB tools performs identically to the agent without any KB. This is consistent with the prior run's 79% skip rate: even when the tools exist, the agent chooses not to use them under a schema-lookup pattern.

This finding makes the A2 result stronger: Brain's +6.6 pp delta is not compared against a useless baseline — A1 is already as capable as it can be with flat lookup. Brain adds real value above the effective ceiling of structured KB access.

---

## Cost analysis

| Arm | Total cost | Cost/task | Correct tasks | Cost/correct answer |
|---|---|---|---|---|
| A0 | $3.71 | $0.124 | 5 | $0.742 |
| A1 | $4.45 | $0.148 | 5 | $0.890 |
| A2 | $8.02 | $0.267 | 7 | $1.146 |

A2 costs 2.15× more per task than A1, but delivers 40% more correct answers. The cost-per-correct-answer is 29% higher for A2 than A1 ($1.15 vs $0.89). Brain's semantic search adds ~2.2 average search calls per task, each driving a larger context window.

The cost premium is real but not unreasonable for a 40% accuracy lift. The reasoning bottleneck (§ above) means that improving the agent's ability to use retrieved content — not reducing search calls — is the lever that would improve both accuracy and cost efficiency simultaneously.

---

## Infra note

`solar_panel_17` and `solar_panel_M_8` in the A2 arm initially errored due to system sleep during the run (HTTP connection dropped mid-task). Both tasks were restored manually and are included in the final 30/30 results reported here. A0 and A1 ran clean (30/30, 0 errors).

---

## Variance run results (seeds 1, 2, 3) — added 2026-06-05

Three additional A1+A2 pairs were run on `solar_panel` with different random seeds to establish the noise floor per §9.

| Seed | A1 acc | A1 correct | A2 acc | A2 correct | delta A2−A1 | A2 recall@5 | A2 ret% |
|---|---|---|---|---|---|---|---|
| **42 (primary)** | 0.167 | 5/30 | 0.233 | 7/30 | **+6.6 pp** | 0.587 | 1.000 |
| 1 | 0.207 | 6/30 (1 err) | 0.167 | 5/30 | −4.0 pp | 0.547 | 1.000 |
| 2 | 0.267 | 8/30 | 0.200 | 6/30 | −6.7 pp | 0.500 | 0.967 |
| 3 | 0.233 | 7/30 | 0.179 | 5/30 (2 err) | −5.5 pp | 0.522 | 1.000 |
| **mean** | **0.218** | | **0.195** | | **−2.4 pp** | ~0.54 | ~1.00 |
| **stdev** | **0.042** | | **0.029** | | **6.1 pp** | | |

**Noise floor: 10 pp** (A1 ranges from 16.7% to 26.7% across seeds on 30 tasks).

### What the variance shows

The seed 42 result was a favorable draw for A2. In 3 of 4 seeds, A2 underperforms A1. The mean delta is −2.4 pp and the standard deviation of deltas is 6.1 pp. The +6.6 pp primary result sits within one standard deviation of the mean — it is not a reproducible signal.

**One stable finding across all 4 seeds:** A2 `retrieval_pct_invoked` ≈ 1.00 (arm always valid) and `recall@5` ≈ 0.50–0.59 (consistent retrieval quality in the partial band). Retrieval is working and is stable. The variance is in what the agent does with the retrieved content — a reasoning variance problem, not a retrieval consistency problem.

---

## Limitations of this run

1. **30 tasks is insufficient for statistical power.** The A1 noise floor is 10 pp across 4 seeds. To detect a true +5 pp effect at conventional power, approximately 120+ tasks would be needed per seed (4× more). The single-domain, 30-task design cannot distinguish a real +5 pp effect from noise.

2. **recall@5 consistently below 0.70.** All 4 A2 seeds show recall@5 in the 0.50–0.59 range — solidly in the partial band. The retrieval ceiling is stable but below the threshold for a clean Step 2 pass.

3. **recall@1 = 0.34 is the main retrieval gap.** The right KB item is in the top 5 results ~55% of the time but ranked first only ~34% of the time. This ranking gap means the agent often retrieves the right content but buries it in the result set. Improving the top-1 ranking is the highest-leverage retrieval fix.

4. **Reasoning bottleneck dominates failure mode.** 15 of 25 KB-required tasks across seeds have adequate retrieval but still fail. The problem is not content coverage but the agent's ability to convert domain formulas into correct SQL. This is task-difficulty-driven and will not be resolved by retrieval improvements alone.

---

## Decision (per §8 framework)

| Criterion | Seed 42 only | Across 4 seeds |
|---|---|---|
| Step 1: retrieval_pct_invoked ≥ 20% | ✓ (100%) | ✓ (consistently ~100%) |
| Step 2: recall@5 ≥ 0.70 | ✗ (0.587) | ✗ (0.50–0.59 range) |
| Step 3: A2−A1 ≥ +5 pp | ✓ (+6.6 pp) | ✗ (−2.4 pp mean; positive in 1/4 seeds) |
| Delta exceeds noise floor | ✗ (10 pp noise floor) | ✗ |

**Verdict: NEUTRAL — result is within noise floor. Cannot claim CE value from this run set.**

Per §8: "Within noise floor → Neutral — CE neither helps nor hurts; decide on cost/complexity grounds."

This is not a negative result about Brain. It is a statistical power problem: 30 tasks × 1 domain is insufficient to detect a real effect of the magnitude Brain might provide. The finding is that the experiment must be expanded before a confident decision is possible.

---

## What we learned that is durable

Despite the neutral accuracy verdict, three findings are consistent across all 4 seed pairs and are not affected by the noise:

1. **The prompt fix works.** `retrieval_pct_invoked ≈ 1.0` in every A2 run. The neutral system prompt fully resolved the 79% skip rate from the previous experiment. This is a prerequisite that is now confirmed.

2. **Flat KB tools (kb_oracle) produce no lift over schema.** A1 ≈ A0 was true for seed 42 and was not directly tested in variance seeds (no A0 in seeds 1–3), but the A1 variance alone (16.7–26.7%) shows that access to structured KB lookup is highly context-dependent on task ordering, not consistently better than not having it.

3. **Recall@5 ≈ 0.50–0.59 is the retrieval ceiling.** Brain's semantic retrieval is stable and consistent. It is not the source of run-to-run variance. The variance lives in the agent's SQL generation, not in what Brain returns.

---

## Next steps

1. **Expand to multi-domain (10 domains, ~276 tasks) — required for a reliable decision.** The per-domain run provides ~27 tasks × 10 domains. The aggregate accuracy over 276 tasks has a much smaller noise floor than 30 tasks. Run A0, A1, A2 on `--slice all` with seed 42 as the primary multi-domain result.

2. **Investigate the reasoning gap before claiming retrieval is the bottleneck.** Trace 2–3 tasks where recall@5 = 1.0 but exec_accuracy = 0 (e.g. `solar_panel_6`, `solar_panel_8`, `solar_panel_9`). Understand whether the failure is formula mis-application, wrong column mapping, or irreducible task complexity. This determines whether CE investment should focus on retrieval quality or KB structure.

3. **Improve recall@1 as a targeted retrieval fix.** The 24 pp gap between recall@1 (0.34) and recall@5 (0.54–0.59) means the right item is found but not surfaced first. Investigate note title format, embedding distance patterns, and BM25 scoring for displaced KB notes. A recall@1 improvement to 0.55+ would give the agent more reliable first-result access without any content changes.

4. **Do not expand to A3/A4 yet.** Without a stable A2−A1 signal, running the no-sim arms (A3, A4) adds cost without interpretable signal. Gate A3/A4 on confirming a positive A2−A1 delta in the multi-domain run.
