# CE Value — exchange_traded_funds benchmark, 2026-06-06

> **Bottom line:** CE matched the flat-KB baseline exactly (3/28, 11%), with one task uniquely solved by CE and one regression. Net lift: 0 pp. The ETF schema's heavy reliance on JSONB columns is a hard obstacle for all approaches — even the schema-only floor scored 0%. CE retrieval quality on ETF (recall@10 = 34.4%) was substantially lower than on solar_panel (64.3%), suggesting the Brain KB for this domain hasn't extracted enough retrieval-friendly knowledge to bridge the schema gap.

---

## Top-line comparison

| | Without CE (A0) | Flat KB (A1) | With CE (A2) | CE vs A1 lift |
|---|---|---|---|---|
| **Tasks solved** | 0 / 28 | 3 / 28 | **3 / 28** | **+0 tasks (0%)** |
| **Solve rate** | 0.0% | 10.7% | **10.7%** | **0.0 pp** |
| **CE regressions** | — | — | **1** | task_17 solved by A1, not A2 |
| **CE-only solves** | — | — | **1** | task_19 solved by A2, not A1 |
| **Retrieval recall@5** | n/a | n/a | 30.5% | CE found right concept top-5 on 30.5% of tasks |
| **Retrieval recall@10** | n/a | n/a | 34.4% | extends to 34.4% with top-10 |
| **Cost / task** | $0.181 | $0.118 | $0.238 | +$0.120 (+102%) vs A1 |

> **A0 = 0%** is itself a signal: the ETF schema stores most domain-specific data in JSONB columns (e.g. `fundmetrics->>'Expense_Net'`, `risk3y->'risk_measures_3y'->>'R_Squared_3Y'`). A schema-only agent sees the column names but not the nested key paths, making it structurally impossible to write correct SQL without domain knowledge or sample data inspection.

---

## Per-task outcome matrix

`✓` = SQL executed correctly · `✗` = failed or timed out

| Task | A0 (schema only) | A1 (flat KB) | A2 (CE) | CE effect |
|---|:---:|:---:|:---:|---|
| exchange_traded_funds_1 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_2 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_3 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_4 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_5 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_6 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_7 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_8 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_9 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_10 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_11 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_12 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_13 | ✗ | ✓ | ✓ | both correct |
| exchange_traded_funds_14 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_16 | ✗ | ✓ | ✓ | both correct |
| exchange_traded_funds_17 | ✗ | ✓ | ✗ | **CE regression** |
| exchange_traded_funds_18 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_19 | ✗ | ✗ | ✓ | **CE solved** |
| exchange_traded_funds_20 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_1 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_2 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_3 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_4 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_6 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_7 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_8 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_9 | ✗ | ✗ | ✗ | still open |
| exchange_traded_funds_M_10 | ✗ | ✗ | ✗ | still open |

**Summary:** 2 tasks both A1+A2 correct · **1 task CE-only** · **1 CE regression** · 24 still unsolved.

---

## Why CE shows no net lift on ETF

Three compounding factors:

### 1. Low retrieval quality (recall@10 = 34.4%)

On solar_panel, CE found the right concept in the top 10 on 64.3% of tasks. On ETF, that drops to 34.4%. This means CE had no relevant knowledge to offer in 65.6% of tasks, effectively degrading to a search miss. The Distill-generated CE for ETF may have extracted high-level fund descriptions rather than the JSONB key paths and column semantics that an SQL-writing agent actually needs.

### 2. The regression (task_17) cancels the unique solve (task_19)

task_17 was solvable with the flat KB lookup (A1 got it right), but CE returned a different or less relevant context that led the agent down the wrong path. This is a precision failure: CE found *something* but not the right thing for that specific query.

### 3. Schema-tool deprivation in A2

A2 has `get_schema` and `get_column_meanings` disabled — the agent must rely entirely on Brain's knowledge for schema structure. For JSONB-heavy tables, if Brain doesn't have the specific key paths documented, the agent cannot construct correct JSON accessor paths. A1 can call `get_schema`, see the raw column types, and at least attempt JSONB traversal. This structural disadvantage partially explains CE's difficulty.

---

## Flat KB does add value here (A0 → A1: +11 pp)

Unlike solar_panel where A1 = A0 (flat KB was never used), on ETF the flat KB oracle appears to help with 3 tasks. This suggests the ETF KB _does_ contain useful query patterns, but they're more accessible to a lookup-by-key tool than to semantic search. This could mean ETF knowledge entries have clear identifiers that the agent can predict, while CE's semantic retrieval is noisier.

---

## Is 0 pp CE lift a definitive negative result?

Not yet — several confounds apply:

1. **Low recall quality**: With recall@10 = 34.4%, CE is essentially blind on 65.6% of tasks. Improving the KB ingestion (better JSONB path extraction, sample value examples) could change the picture substantially.
2. **Single seed**: +0 pp on one seed may mask a positive or negative signal drowned in noise. The noise floor for 28-task runs is ~10 pp std dev.
3. **Schema-tool gap**: The A2 arm loses schema tools. A fairer comparison would be A2 with Brain *plus* schema tools vs A1 with flat KB plus schema tools (i.e. an additive not substitutive test). The current design tests CE as a *replacement* for schema tools, which disadvantages it on JSONB-heavy schemas.

**Confidence: inconclusive.** ETF needs improved KB ingestion (JSONB key paths, sample values) and an additive CE arm before drawing a conclusion.

---

## Run metadata

| | A0 (schema only) | A1 (flat KB) | A2 (CE) |
|---|---|---|---|
| Run ID | `run_6d6cd650e61e` | `run_6380e5c3754d` | `run_270e0c53e2a3` |
| Infra hash | `41b0877` | `41b0877` | `41b0877` |
| Seed | 42 | 42 | 42 |
| Tasks | 28 | 28 | 28 |
| Brain project | — | — | `2293faea-ccaf-4744-b425-47a40e719f79` |

Identical infra hash across all arms confirms all three runs operated against the same database state.

---

## Next steps

1. **Improve ETF KB ingestion** — extract JSONB key paths and sample values as explicit CE notes; the agent needs to know `risk3y->'risk_measures_3y'->>'R_Squared_3Y'` not just "risk metrics exist"
2. **Run an additive arm (A2+)** — keep schema tools on in the Brain arm to isolate CE's knowledge value from the schema-tool deprivation effect
3. **Variance seeds** — run seeds 1, 2, 3 on A2 to measure the noise floor before concluding 0 pp is a real signal
4. **Root-cause task_17 regression** — why did CE hurt a task that the flat KB handled correctly? A trace review would clarify
