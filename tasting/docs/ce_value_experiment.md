# Context Engine Value Experiment — Design, Trust, and Decision Framework

**Purpose:** Establish a reliable, reproducible method for measuring whether adding a Context Engine (Brain) improves text-to-SQL success rate and token cost on the BIRD-Interact benchmark, so decisions about CE investment can be made on evidence rather than intuition.

---

## 1. The question we are answering

> Does attaching Brain — which provides *unified semantic retrieval* over domain KB, schema, and column meanings — improve task success rate and reduce token cost, compared to an agent using the benchmark's own specialised lookup tools?

Secondary question:

> Is CE value preserved without a user disambiguation channel — i.e., does Brain's retrieval alone carry meaningful signal?

---

## 2. Why the previous run was not enough

The 10-domain, 276-task run (2026-06-03, `run_a1ab764a98bd`–`run_5f288bc33531`) produced a 29% success rate with Brain, but **could not be used to claim CE value** for three reasons:

| Problem | Effect |
|---|---|
| No baseline run | 29% has no comparison point |
| Agent skipped retrieval 79% of the time | CE had no chance to help — the prompt mandated `ask_user` first |
| Schema tools made the agent self-sufficient for simple domains | `reverse_logistics` (60% accuracy) needed no KB; this masked what the CE adds |

---

## 3. What Brain actually contains

This is the foundation of the ablation design. Brain stores three content layers per domain, ingested from the benchmark corpus files:

| Layer | Source corpus file | What is stored | Example (solar_panel) |
|---|---|---|---|
| Domain KB | `<db>_kb.jsonl` | Concept notes with formulas, metrics, thresholds; original benchmark integer ID in body JSON | `id:4` System Unavailability = mttrh / (mtbfh + mttrh) |
| Schema (DDL) | `<db>_schema.txt` | Exact `CREATE TABLE` DDL — column names, SQL types, nullability, FK references | `plants` table DDL: SiteKey VARCHAR, Latitude NUMERIC, capacity_kw NUMERIC |
| Column meanings | `<db>_column_meaning_base.json` | pg_catalog descriptions, semantic column annotations, JSONB nested paths | `elec_perf_snapshot.efficiency.soil_loss_pct` — % lost to soiling |

All three layers are retrieved by the same `search_context` tool — semantic hybrid search (vector + BM25) over note title + body.

**Practical consequence for the ablation:** Brain contains the **same factual content** as the structured tools (`get_schema`, `get_column_meanings`, `get_knowledge_definition`). This experiment does not compare "CE with extra knowledge" vs "baseline without it". It compares **unified semantic retrieval over [DDL + column meanings + KB]** vs **three separate structured lookup tools**, one per content type. The question is whether a single semantic search surface beats purpose-built structured access to the same information.

**Task composition for the 10 experiment domains:**

| Domain | Tasks | KB-required | Schema-sufficient |
|---|---|---|---|
| solar_panel | 30 | 25 (83%) | 5 |
| reverse_logistics | 28 | 25 (89%) | 3 |
| fake_account | 30 | 27 (90%) | 3 |
| mental_health | 26 | 26 (100%) | 0 |
| robot_fault_prediction | 17 | 17 (100%) | 0 |
| insider_trading | 30 | 24 (80%) | 6 |
| households | 29 | 29 (100%) | 0 |
| crypto_exchange | 30 | 30 (100%) | 0 |
| cold_chain_pharma_compliance | 28 | 28 (100%) | 0 |
| exchange_traded_funds | 28 | 28 (100%) | 0 |

KB-required = task has `external_knowledge` annotation in the ground truth (`data/gt/bird_interact_full_gt_kg_testcases_08022.jsonl`). This domain mix is 93% KB-required overall — it heavily stresses KB retrieval.

---

## 4. Ablation design

### 4.1 The control principle

Hold everything constant; vary the knowledge-access mechanism only. Task set, random seed, database state, vendored evaluator, model, system prompt, and runner are identical across arms.

### 4.2 Tool surface per arm

Brain contains the same content as the structured db_exec schema tools and kb_oracle. Giving Brain arms access to `get_schema` and `get_column_meanings` on top of Brain creates a retrieval redundancy that conflates the tool mechanism with the content. The cleanest design removes db_exec schema-inspection tools from Brain arms, so Brain is the *sole* retrieval surface and `execute_sql`/`submit_sql` are the only execution tools.

| Tool | Source | A0 (floor) | A1 (noop+sim) | A2 (Brain+sim) | A2b (contingency) | A3 (Brain) | A4 (noop) |
|---|---|:---:|:---:|:---:|:---:|:---:|:---:|
| `execute_sql` | db_exec | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `submit_sql` | db_exec | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `get_schema` | db_exec | ✓ | ✓ | — | ✓ | — | ✓ |
| `get_column_meanings` | db_exec | ✓ | ✓ | — | — | — | ✓ |
| `get_all_column_meanings` | db_exec | ✓ | ✓ | — | — | — | ✓ |
| `get_column_meaning` | db_exec | ✓ | ✓ | — | — | — | ✓ |
| `ask_user` | user_sim | ✓ | ✓ | ✓ | ✓ | — | — |
| `get_all_external_knowledge_names` | kb_oracle | — | ✓ | — | — | — | ✓ |
| `get_knowledge_definition` | kb_oracle | — | ✓ | — | — | — | ✓ |
| `get_all_knowledge_definitions` | kb_oracle | — | ✓ | — | — | — | ✓ |
| `search_context` | Brain | — | — | ✓ | ✓ | ✓ | — |
| `describe_ontology` | Brain | — | — | ✓ | ✓ | ✓ | — |
| `get_context_bundle` | Brain | — | — | ✓ | ✓ | ✓ | — |
| `follow_links` | Brain | — | — | ✓ | ✓ | ✓ | — |

A2 and A3 do not have `get_schema` or any column meaning tools. Brain is their sole knowledge source. **A2b is a contingency arm** — only run when A2 < A0. It adds `get_schema` back to isolate whether the failure is in Brain's DDL coverage or in KB retrieval quality. (If A2b ≈ A2 < A0, the problem is DDL coverage; if A2b ≈ A0, Brain's DDL notes are insufficient but kb_oracle's structured access is fine.)

**What Brain's schema notes contain vs what db_exec provides:**

Brain ingests the raw `schema.txt` DDL file as notes, so both surfaces provide the same underlying schema information. The difference is access mechanism, not content.

| Information | Brain `search_context` | db_exec `get_schema` |
|---|---|---|
| Column names | ✓ (from ingested DDL text) | ✓ (exact DDL) |
| SQL types (`VARCHAR`, `NUMERIC`) | ✓ (from ingested DDL text) | ✓ (exact DDL) |
| Nullability and constraints | ✓ | ✓ |
| FK relationships | ✓ | ✓ |
| Sample values | ✓ (from column meanings notes) | ✓ |
| JSONB nested paths | ✓ (from column meanings notes) | ✗ |
| Semantic column descriptions | ✓ (from column meanings notes) | ✗ |

The agent in A2/A3 must retrieve schema information via `search_context` rather than a direct `get_schema` call. If a query does not match the right DDL note, the agent may lack schema information that A1 gets deterministically. This is a real experimental risk — not a theoretical precision concern.

### 4.3 What each arm isolates

| Arm | Information sources | What is isolated |
|---|---|---|
| **A0** | db_exec schema only + user_sim | Floor: structured DDL + user clarification, no KB |
| **A1** | db_exec schema + kb_oracle (name lookup) + user_sim | Flat specialised tools — the strongest classical baseline |
| **A2** | Brain (semantic: schema + domain KB) + user_sim | **CE value — PRIMARY** |
| **A3** | Brain (semantic: schema + domain KB) | CE value without any user channel |
| **A4** | db_exec schema + kb_oracle — no sim | Specialised tools without user, control for A3 |

**Decisive deltas:**

- `A2 − A1` = unified semantic retrieval (Brain) vs specialised tools (db_exec + kb_oracle), user sim constant
- `A3 − A4` = same but without the user channel — strongest isolating signal
- `A1 − A0` = value of having any KB at all
- `A2 − A0` = full CE contribution vs schema-only floor

### 4.4 What "removing get_schema from Brain arms" means in practice

The `--disable-tool` flag keeps `infra_state_hash` stable (no infra changes). Run A2 and A3 as:

```bash
# A2
tasting run --engine engines/brain.engine.yaml \
  --disable-tool get_schema \
  --disable-tool get_column_meanings \
  --disable-tool get_column_meaning \
  --disable-tool get_all_column_meanings \
  --system-prompt benchmarks/bird-interact@1.0.0/system_prompt_neutral.txt \
  --slice solar_panel --seed 42

# A1
tasting run --engine engines/noop.engine.yaml \
  --system-prompt benchmarks/bird-interact@1.0.0/system_prompt_neutral.txt \
  --slice solar_panel --seed 42
```

The script `scripts/run_ce_arms.sh` applies these flags automatically.

```bash
# A2b — contingency only, run when A2 < A0
tasting run --engine engines/brain.engine.yaml \
  --disable-tool get_column_meanings \
  --disable-tool get_column_meaning \
  --disable-tool get_all_column_meanings \
  --system-prompt benchmarks/bird-interact@1.0.0/system_prompt_neutral.txt \
  --slice solar_panel --seed 42
# A2b differs from A2 by having get_schema re-enabled. Compare A2b vs A2 to isolate
# whether the failure is in schema retrieval coverage or KB concept retrieval.
```

---

## 5. What changed from the previous experiment regarding retrieval skip rate

The **only change is the system prompt.** The tool name (`search_context`), tool description (from Brain's MCP server), and engine yaml are identical to the prior run. No tools were added, removed, renamed, or re-described.

`system_prompt.txt` (old): *"Before searching the KB or writing any SQL, call `ask_user` for every domain term."*
→ `ask_user` was mandatory first. The agent learned `ask_user → get_schema → execute_sql` resolves most tasks. `search_context` was never exercised — 79% skip rate in the 2026-06-03 run.

`system_prompt_neutral.txt` (new): *"At the start of each sub-task, explore the database schema and the knowledge base. Do not skip KB exploration even if the question seems straightforward."*
→ KB exploration is an unconditional initial step, not a fallback.

This is a prompt instruction change only. Whether the agent actually calls `search_context` more frequently is not guaranteed — it is verified empirically by `retrieval_pct_invoked` after each run. If `retrieval_pct_invoked` in A2 remains near zero, the prompt change did not work, and no conclusion about CE value is possible from that run.

---

## 6. Recall measurement

`retrieval_recall@k` is a diagnostic metric that answers: *when the agent called `search_context`, did Brain return the right KB items?* It is separate from `exec_accuracy` (did the SQL pass?) and `retrieval_pct_invoked` (was the tool called at all?).

**How it works:** `knowledge_ids_returned` is populated for each `search_context` call via jmespath on the tool response. The path declared in each `brain.engine_<db>.yaml` is `results[*].source_document.body.id`. Brain stores the original benchmark integer ID (e.g. `4`) inside the note's body JSON, so this resolves to the bare integer that the gold `external_knowledge` field also uses. The evaluator does a straight string comparison (`"4" in {"4"}`).

`retrieval_recall@k` is computed for k ∈ {1, 5, 10} against the gold `external_knowledge` integers per task. Tasks without an `external_knowledge` annotation return `None` (metric undefined). Aggregate is the mean over tasks with non-null values.

Note: A1 (noop/kb_oracle arm) does not have a retrieval tool with ID tracking — `get_knowledge_definition` is a name-keyed lookup, not a ranked retrieval. `retrieval_recall@k` is undefined for A1 and will show as N/A in diffs.

**Hard precondition — `source_document` field:** `source_document.body` in Brain's search response is only populated when the note body is valid JSON (Go code: `if json.Valid(raw)`). KB notes ingested from `<db>_kb.jsonl` have JSON bodies with an `id` field — those contribute to recall@k. Schema/column-meaning notes are plain text and do not populate `source_document.body.id`, which is correct: recall@k is only meaningful for KB concept notes with gold `external_knowledge` annotations.

**Per-domain pre-run verification checklist:**

Run these checks for every domain included in the experiment, before any Brain arm. Failures must be fixed before running — silent failures produce recall@k = 0 with no error.

```bash
# For each domain (replace <pid> with the UUID from brain.engine_<db>.yaml):

# 1. Verify KB note count matches gold (Brain must have ingested all KB entries)
#    Expected: equals wc -l data/kb/<db>/<db>_kb.jsonl
curl -s "http://localhost:5200/v1/projects/<pid>/notes?limit=1" | jq '.total'

# 2. Verify source_document.body.id resolves to integers for KB notes
#    (use a search term that appears in the domain KB, e.g. a known concept name)
curl -s "http://localhost:5200/v1/projects/<pid>/search?q=<kb_term>&limit=3" \
  | jq '[.results[].source_document.body.id] | map(select(. != null))'
#    Must return at least one integer. Empty array = KB notes not ingested or JSON body missing.

# 3. Verify DDL notes are present (Brain must have ingested schema.txt)
curl -s "http://localhost:5200/v1/projects/<pid>/search?q=CREATE+TABLE&limit=1" \
  | jq '.results[0].title'
#    Must return a table name. null = schema.txt not ingested.
```

**Domain coverage table** (fill in before full factorial run):

| Domain | Engine YAML | Brain project UUID | Expected KB notes | DDL notes present | ID path verified |
|---|---|---|---|---|---|
| solar_panel | `brain.engine_solar_panel.yaml` | `d4c9d591-89e5-4c1e-b685-a71d8d4ef808` | 49 | [ ] | [ ] |
| reverse_logistics | `brain.engine_reverse_logistics.yaml` | `d308b51f-40e7-4ee0-a3d8-ae8a79c0a30e` | 29 | [ ] | [ ] |
| fake_account | `brain.engine_fake_account.yaml` | `b5d16e15-725b-45ab-b3a9-17b7c5fd43cd` | 87 | [ ] | [ ] |
| mental_health | `brain.engine_mental_health.yaml` | `5e156a69-16c6-4513-bddb-3b2700987fa8` | 95 | [ ] | [ ] |
| robot_fault_prediction | `brain.engine_robot_fault_prediction.yaml` | `16ac19d1-4d0b-4c70-8ff7-0d7c16cb4b4d` | 64 | [ ] | [ ] |
| insider_trading | `brain.engine_insider_trading.yaml` | `e52c544f-6bd3-4a81-a656-a2afbe959a8d` | 74 | [ ] | [ ] |
| households | `brain.engine_households.yaml` | `fb9bc8aa-70e7-41ef-b283-2bdaea34f8a9` | 45 | [ ] | [ ] |
| crypto_exchange | `brain.engine_crypto_exchange.yaml` | `a3c6e507-5492-49cc-9443-cdee39f079d8` | 52 | [ ] | [ ] |
| cold_chain_pharma_compliance | `brain.engine_cold_chain_pharma_compliance.yaml` | `5dc54f92-5c0d-4157-9341-9074d5722bdc` | 59 | [ ] | [ ] |
| exchange_traded_funds | `brain.engine_exchange_traded_funds.yaml` | `7a38ce99-f447-4d69-89fd-0212e05c0ab1` | 88 | [ ] | [ ] |

This table is the pre-run gate for any multi-domain run. Each domain must be verified before being included. A domain with 0 KB notes in Brain will appear as "Brain provides no retrieval value" — that is a data problem, not a CE finding.

---

## 7. Trust and reproducibility

### 7.1 `infra_state_hash`

Every run records a SHA-256 hash of the Docker Compose file, seed script, and all dataset files. Two runs with matching hash ran against byte-identical databases. `tasting run diff A1 A2` flags any mismatch. A mismatch invalidates the comparison.

### 7.2 Vendored evaluator

`benchmarks/bird-interact@1.0.0/eval/vendor/` at `eval_commit 451fe2c`. Never re-implemented. `exec_accuracy` is the vendor's own grading.

### 7.3 Variance labeling

| Label | Meaning |
|---|---|
| `[det]` | Deterministic: same inputs → same score |
| `[sto]` | Stochastic: involves an LLM call; varies between runs |

`exec_accuracy`, `cost_usd/task`, `turn_count`, `retrieval_invocations`, `retrieval_recall@k` are all stochastic (LLM decides tool order and content). Variance is bounded by repeat runs on the primary A1/A2 pair (§9).

### 7.4 Arm validity guard (`retrieval_pct_invoked`)

`retrieval_pct_invoked` is a **validity check on the arm, not a signal about CE quality**. It answers: "did the agent actually use `search_context` in this run?" If the answer is no (< 20%), the A2 arm is not measuring CE value — it is measuring what happens when an agent with CE available ignores it. The exec_accuracy delta in that case is attributable to the prompt or agent behavior, not to Brain's retrieval quality. Discard the arm result and fix the prompt before concluding anything about CE.

`retrieval_pct_invoked` > 20% means the arm is valid for analysis. It does **not** mean CE is helping — the agent could be calling `search_context` and getting irrelevant results every time.

### 7.5 Retrieval quality (`recall@k`)

`recall@k` is the **primary CE quality signal**. It answers: "when the agent called `search_context`, did Brain surface the gold KB item in the top-k results?" This is the metric that directly measures Brain's retrieval effectiveness, independent of what the agent does with the results.

`recall@k` and `retrieval_pct_invoked` measure different things and neither implies the other:

| `retrieval_pct_invoked` | `recall@5` | What it means |
|---|---|---|
| High | High | CE is used and retrieves the right content — bottleneck is agent reasoning |
| High | Low | CE is used but retrieves wrong content — bottleneck is Brain embedding/content |
| Low | N/A | Arm invalid — agent didn't use CE; fix prompt, discard result |

**The evidence chain for a CE value claim requires all three to hold:**
1. `retrieval_pct_invoked` > 20% — arm is valid
2. `recall@5` ≥ 0.70 — Brain retrieves the right content
3. `exec_accuracy(A2)` > `exec_accuracy(A1)` — better retrieval produces better SQL

A positive exec_accuracy delta without high recall@k is suspicious (coincidence or schema retrieval effect, not KB retrieval). High recall@k without an exec_accuracy delta means the retrieval is working but the agent cannot use the content to produce correct SQL — a reasoning or KB structure problem, not a CE retrieval problem.

### 7.6 Retrieval timing (known interpretive gap)

`retrieval_pct_invoked` tracks whether retrieval happened per task, not when. The neutral prompt mandates KB exploration at the start of each sub-task, but the agent may call `search_context` only after a SQL error (reactive fallback). If A2 shows high `retrieval_pct_invoked` but also high `turn_count` relative to A1, Brain is being used reactively — a different and weaker finding than "Brain helps with upfront orientation."

---

## 8. Decision framework

### Reading `tasting run diff A1 A2`

```
Metric                         [var]      A1          A2        delta
─────────────────────────────────────────────────────────────────────
exec_accuracy                  [sto]   0.XXX       0.XXX      +X.XXX  ▲  ← CE outcome
cost_usd_per_task              [sto]   0.XXX       0.XXX      -X.XXX  ▲
turn_count                     [sto]   XX.XX       XX.XX      -X.XX   ▲
retrieval_pct_invoked          [sto]   0.XXX       0.XXX         ← arm validity guard (§7.4)
retrieval_recall@5             [sto]   N/A         0.XXX         ← CE quality signal (§7.5)
retrieval_recall@1             [sto]   N/A         0.XXX
retrieval_invocations          [sto]   X.XXX       X.XXX
```

Note: `retrieval_recall@k` is N/A for A1 — kb_oracle is name-keyed lookup, not ranked retrieval.

### Three-step read order

Read the diff in this order. Do not skip to exec_accuracy before completing steps 1 and 2.

**Step 1 — Arm validity (`retrieval_pct_invoked`):**
- < 20%: Arm is invalid. The agent ignored Brain. Discard this run's A2 result and fix the prompt.
- ≥ 20%: Arm is valid. Proceed to step 2.

**Step 2 — Retrieval quality (`recall@5`):**

| recall@5 | Meaning | Next action |
|---|---|---|
| ≥ 0.70 | Brain finds the right KB content | Proceed to step 3 — the retrieval chain is working |
| 0.30 – 0.69 | Partial — some domains retrieving well, others not | Check per-domain recall@k before interpreting exec_accuracy |
| < 0.30 | Brain retrieves wrong content | exec_accuracy delta is not attributable to CE knowledge quality; diagnose Brain embedding/content first |

**Step 3 — Outcome (`exec_accuracy` delta, A2 − A1):**

Only interpret the exec_accuracy delta after steps 1 and 2 pass. Then apply the pattern table and effect size thresholds below.

### Pattern table

| Pattern | Interpretation |
|---|---|
| Step 1 ✓, Step 2 ✓ (recall@5 ≥ 0.70), A2 >> A1 | **CE demonstrates clear value.** Brain retrieves the right content and that content improves SQL. |
| Step 1 ✓, Step 2 ✓ (recall@5 ≥ 0.70), A2 ≈ A1 | CE retrieves the right content but accuracy is unchanged. Bottleneck is agent reasoning over the retrieved content — a prompt or KB structure problem, not retrieval quality. |
| Step 1 ✓, Step 2 ✗ (recall@5 < 0.30) | CE is invoked but retrieves wrong items. Brain's embedding quality or note content is the bottleneck. Improve content/embeddings before re-running. |
| Step 1 ✗ (retrieval_pct_invoked < 20%) | **Arm invalid.** Discard — no conclusion about CE possible. |
| A2 < A0 (regardless of steps 1–2) | Brain's retrieval-based schema access is insufficient — agent fails tasks A0 handles with direct `get_schema`. Run A2b before drawing conclusions. |
| A2 < A1 but > A0, Step 2 ✓ | Brain's KB retrieval is weaker than flat lookup for this domain set. Investigate per-domain recall@k. |
| A3 >> A4 | Strongest CE signal — Brain beats flat KB without any user channel. Not attributable to disambiguation. |
| A1 >> A0 | KB lookup (any method) adds value over schema-only. If small, the task mix is too schema-sufficient to stress-test KB retrieval. |

### Confidence and effect size thresholds

A delta is **actionable** (justifies a CE investment decision) when:
1. It exceeds the noise floor from repeat runs (§9), AND
2. `retrieval_pct_invoked` in A2 is > 50%

| Delta A2−A1 | Condition | Decision |
|---|---|---|
| ≥ +5 pp exec_accuracy, exceeds noise floor | `retrieval_pct_invoked` > 50% | CE adds clear value — invest in integration |
| +2–5 pp, consistent across seeds | `retrieval_pct_invoked` > 50% | Directional signal — expand to more domains before deciding |
| Within noise floor | — | Neutral — CE neither helps nor hurts; decide on cost/complexity grounds |
| Negative, consistent | `retrieval_pct_invoked` > 50% | CE weaker than flat lookup for this domain mix — investigate recall@k |

A result is **inconclusive** when `retrieval_pct_invoked` < 20%.

### Per-domain breakdown (required for every multi-domain run)

Aggregate A2−A1 can mask opposing domain-level signals (e.g. Brain helps formula-heavy domains but hurts schema-sufficient ones). After every multi-domain run, produce a per-domain exec_accuracy table before drawing conclusions:

```bash
# Extract per-domain accuracy from verdict JSONs
python3 -c "
import json, glob
from collections import defaultdict
run_id = 'YOUR_RUN_ID'
verdicts = glob.glob(f'.tasting/runs/{run_id}/verdicts/*.json')
by_domain = defaultdict(list)
for v in verdicts:
    d = json.load(open(v))
    db = d['task_id'].split('_')[0]  # instance_id prefix is the domain
    by_domain[db].append(d.get('benchmark_scores', {}).get('exec_accuracy', 0))
for db, scores in sorted(by_domain.items()):
    print(f'{db}: {sum(scores)/len(scores):.3f} ({len(scores)} tasks)')
"
```

If domains split between KB-required (≥ 80% tasks have `external_knowledge`) and schema-sufficient, interpret the delta within each class separately. The 10 experiment domains are 93% KB-required overall — any schema-sufficient domain showing poor A2 accuracy is signal about schema retrieval quality specifically.

---

## 9. Variance strategy

The claude-sdk runner has no temperature knob. Variance is controlled by:

1. One full-set run per arm (`--slice all`, `--seed 42`) — primary result
2. Three repeat runs of A1 and A2 on 2–3 domain subset with seeds 1, 2, 3 — establish noise floor
3. Conclude CE value only when A2−A1 exceeds noise floor

---

## 10. Running the experiment

### Engine file requirement

`scripts/run_ce_arms.sh` uses `engines/brain.engine.yaml` (env-var-based, generic). Before any Brain arm:

```bash
export BRAIN_PROJECT_MCP_URL="http://127.0.0.1:5200/mcp/explore/<project-uuid>"
export BRAIN_BEARER_TOKEN="..."
export X_FINCH_TENANT="..."
```

For `--slice solar_panel`: set `BRAIN_PROJECT_MCP_URL` to the solar_panel project UUID.  
For `--slice all` (10 domains): set `BRAIN_PROJECT_MCP_URL` to a single Brain project that has all 10 domains ingested. Alternatively, run each domain slice separately with its domain-specific engine file (`brain.engine_<db>.yaml`).

### Quick smoke test

```bash
export BRAIN_PROJECT_MCP_URL="http://127.0.0.1:5200/mcp/explore/d4c9d591-89e5-4c1e-b685-a71d8d4ef808"
./scripts/run_ce_arms.sh --slice solar_panel --tasks 5 --arms A1,A2
# Check: retrieval_pct_invoked > 0 in A2
# Check: infra_state_hash matches between A1 and A2
```

### Full primary comparison

```bash
./scripts/run_ce_arms.sh --slice all --seed 42 --arms A0,A1,A2
```

### Full factorial

```bash
./scripts/run_ce_arms.sh --slice all --seed 42
```

### Variance repeats

```bash
for seed in 1 2 3; do
  ./scripts/run_ce_arms.sh --slice solar_panel --seed $seed --arms A1,A2
done
```

---

## 11. Known limitations

| Limitation | Impact | Mitigation |
|---|---|---|
| Brain's schema access is retrieval-based, not direct | Agent must issue a matching search query to get DDL. A poor query returns no schema → SQL fails. A0/A1 never have this failure mode. | `A2 < A0` is the diagnostic signal; run A2b (Brain + get_schema) to isolate retrieval vs content gaps. |
| No temperature pinning on claude-sdk runner | Run-to-run variance uncontrolled. | Repeat runs on primary A1/A2 pair to establish noise floor (§9). |
| Full-KB regime deviates from paper's masked difficulty | Not comparable to paper leaderboard scores. | Documented and intentional. Arms are internally consistent. |
| Brain project content must be verified per domain | Domains with missing Brain content silently score 0% recall. | Per-domain checklist in §6 required before any multi-domain run. |
| Prompt change is unproven until measured | `retrieval_pct_invoked` could still be low with the new prompt. | Check `retrieval_pct_invoked` immediately after the first A2 smoke test before proceeding. |
| `--slice all` uses a single Brain project URL | Multi-domain run assumes one project has all 10 domains ingested; per-domain engine files exist as named alternatives. | Either ingest all domains into one project, or run per-domain slices separately. |

---

## 12. File map

| File | Role |
|---|---|
| `engines/brain.engine.yaml` | Generic Brain engine (env-var URL); used by `run_ce_arms.sh` |
| `engines/brain.engine_<db>.yaml` | Per-domain Brain engine with hardcoded project UUID; for targeted single-domain dev runs |
| `engines/noop.engine.yaml` | No-CE baseline; triggers kb_oracle attachment |
| `benchmarks/bird-interact@1.0.0/system_prompt_neutral.txt` | Shared neutral prompt — no ordering bias |
| `benchmarks/bird-interact@1.0.0/infra/kb_oracle/shim.py` | Serves full, unmasked KB for noop arms |
| `benchmarks/bird-interact@1.0.0/infra/user_sim/shim.py` | Function-driven user sim; `--disable-tool ask_user` to suppress |
| `core/tasting_evaluators.py` | `retrieval_invocations()` — trust gate metric |
| `core/reporter.py` | Aggregates `retrieval_pct_invoked` |
| `scripts/run_ce_arms.sh` | Launches A0–A4 with correct disable-tool flags per arm |

---

## 13. Brain-side prerequisites (P0)

**P0.1 — `source_document` field in search responses.** The `results[*].source_document.body` is populated only when the note body is valid JSON (`json.Valid` check in `ship/brain/internal/db/search.go`). Verify this is live before any Brain arm run using the per-domain checklist in §6.

**P0.2 — Full content ingested per domain.** Each Brain project must be seeded with all three corpus files for its domain:
- `<db>_kb.jsonl` → concept notes with integer IDs in body JSON (required for recall@k)
- `<db>_schema.txt` → DDL notes (required for A2/A3 schema access)
- `<db>_column_meaning_base.json` → column meaning notes (required for A2/A3 semantic column lookup)

Use the domain coverage table in §6 to verify note counts before running. A domain with partial ingestion will silently underperform.
