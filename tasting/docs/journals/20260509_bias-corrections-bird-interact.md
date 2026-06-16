# BIRD-Interact bias corrections — solar_panel run analysis (2026-05-09)

Starting point: `run_2026-05-08_192855_ce3ce932` — 30 tasks, brain-agentic-solar-panel cell.

---

## Run analysis — anomalies and observations

### Result summary

| Metric | Value | Expected |
|---|---|---|
| Overall exec accuracy | 13.3% | ~29% (ICLR 2026 paper best) |
| solar_panel (BI tasks) | 20.0% | Moderate |
| solar_panel_M (DM tasks) | **0.0%** | Should be easier than BI per paper |
| Generation failures | 14 | — |
| Retrieval failures | 7 | — |
| hops_to_all_kb | -1.0 (all) | Should be ≥1 when gold retrieved |
| gold_seen_within_first_N_calls | 0.0 (all) | Should reflect actual hop count |
| Difficulty shown in Table 1 | "unknown" for all 30 tasks | Should show easy/medium/hard |

### Anomaly 1 — BI/DM performance inversion

The paper (Table 2) shows DM tasks score *higher* than BI tasks for most models (e.g. GPT-4o: 30.0% BI, 47.0% DM). We got 20% BI and 0% DM — the opposite. This is a structural implementation gap, not a model quality gap.

Root cause: DM tasks (CREATE TABLE, CREATE VIEW, INSERT) require trial-and-error execution (`execute` action) and schema discovery (`get_schema`). We only exposed Brain KB search — the agent had no way to inspect the database structure or test its DDL. Without `execute`, the agent has to guess column types and constraints blind.

### Anomaly 2 — generation failure dominates over retrieval failure

14 generation failures (gold retrieved but answer wrong) vs 7 retrieval failures. This says the retrieval layer is working reasonably well for BI tasks, but the agent is generating wrong SQL even when it has the right KB nodes in context. Likely cause: ambiguity injection. Every BIRD-Interact task has injected vague terms (e.g. "downtime" instead of "System Unavailability") that cannot be resolved without asking the user simulator. Agent guesses the wrong interpretation.

### Anomaly 3 — hops_to_all_kb always -1.0

The evaluator (`kb_coverage.py`) walks trace events and counts how many tool calls before all gold nodes appeared. It correctly uses `ev.retrieved_ids` per event. But the runner (`claude_agent_sdk.py`) only populated `retrieved_ids` on the aggregate `RunnerResult`, not on individual `TraceEvent` objects for `tool_result` events. So the evaluator never saw per-event IDs and fell back to -1.0 for every task — even `solar_panel_20` which had `gold_seen=1.0` and `recall_at_5=1.0`.

### Anomaly 4 — all tasks show "unknown" difficulty

`_read_difficulty_map()` in the reporter unconditionally returned `{}`. The orchestrator never wrote task metadata to disk — difficulty/category/difficulty_tier stayed in Python memory and were discarded. Every task mapped to "unknown" in Table 1. Meant we couldn't see the BI vs DM split or easy/medium/hard tier breakdown.

---

## Paper comparison — where we diverge from BIRD-Interact protocol

Comparing against [BIRD-Interact ICLR 2026 paper](../research/2510.05318v3.md):

### Gap 1 — No user simulator (biggest bias source)

The paper's a-Interact mode defines a function-driven user simulator. Tasks have pre-injected ambiguities (`user_query_ambiguity`, `knowledge_ambiguity`) that can only be resolved by asking the user. The simulator routes agent questions through a 2-stage router: `AMB` (matches annotated ambiguity), `LOC` (reasonable but unannotated), `UNA` (inappropriate). Without this, agents must hallucinate ambiguity resolution.

Our `ontology_rag` system prompt said *"Never ask the user for schema information or column names."* This actively prohibited the one mechanism the benchmark is designed to test.

### Gap 2 — We expose 2 of 9 paper actions

Paper's a-Interact action space (Table 9): `execute`, `get_schema`, `get_all_column_meanings`, `get_column_meaning`, `get_all_external_knowledge_names`, `get_knowledge_definition`, `get_all_knowledge_definitions`, `ask`, `submit`.

We exposed: `search_notes` (≈ `get_all_external_knowledge_names`), `get_note` (≈ `get_knowledge_definition`), `follow_links` (no paper equivalent).

Missing: `execute`, `get_schema`, `get_column_meanings`, `ask`.

### Gap 3 — Single sub-task evaluation only

Each BIRD-Interact task has two sub-tasks: a priority question (with injected ambiguity) and a follow-up (conditional on priority passing). The paper's SR metric covers both. We only score the priority sub-task. This means our SR metric is incomparable to the paper's reported values.

### Gap 4 — Our scores are not paper-comparable

Because of gaps 1–3, our 13.3% is systematically biased downward and cannot be compared to the paper's a-Interact scores (best: 29.17% by GPT-5). Any comparison would be misleading.

---

## What we changed and why

### Phase 1A — `bird_interact.py`: expose `difficulty_tier` and ambiguity fields

**File:** `tasting/harness/datasets/bird_interact.py`

`_to_task()` mapped the raw `high_level: bool` to `"high_level"/"standard"` but dropped `difficulty_tier` ("easy"/"medium"/"hard") and the ambiguity annotation fields (`user_query_ambiguity`, `knowledge_ambiguity`). These were needed for:
- Reporter stratification (1B)
- User simulator (Phase 3)

Added `difficulty_tier`, `user_query_ambiguity`, `knowledge_ambiguity` to the context dict. Updated `tags` to include `category` and `difficulty_tier` so downstream consumers can group tasks correctly.

### Phase 1B — `orchestrator.py` + `markdown_leaderboard.py`: tasks_meta and Table 1b

**Files:** `tasting/harness/orchestrator.py`, `tasting/harness/reporters/markdown_leaderboard.py`

The reporter's `_read_difficulty_map()` returned `{}` because the orchestrator never persisted task metadata. Fixed in two steps:

1. Orchestrator now writes `tasks_meta.jsonl` alongside `verdicts.jsonl` — one JSON line per task with `task_id`, `category`, `difficulty_tier`, `difficulty`, `db_id`.
2. Reporter reads `tasks_meta.jsonl` via new `_read_task_meta()`. Table 1 difficulty now resolves correctly. New **Table 1b** stratifies by `category × difficulty_tier` so every future run shows the BI vs DM split explicitly.

### Phase 1C — `claude_agent_sdk.py`: fix per-event `retrieved_ids`

**File:** `tasting/harness/runners/claude_agent_sdk.py`

One-line fix in the `tool_result` handler. Previously:
```python
events.append(TraceEvent(ts=ts, kind="tool_result", tool=tool_name, output=raw_content))
retrieved_ids.extend(_extract_ids(raw_content, id_field))
```
The `TraceEvent` was created without `retrieved_ids`. The `kb_coverage` evaluator walks trace events in order — since `ev.retrieved_ids` was always `None`, `hops_to_all_kb` was always -1.0.

Fixed by extracting IDs first, passing them to both the aggregate list and the `TraceEvent`:
```python
event_ids = _extract_ids(raw_content, id_field)
retrieved_ids.extend(event_ids)
events.append(TraceEvent(..., retrieved_ids=event_ids if event_ids else None))
```

### Phase 2A — new system prompt `bird_interact_agentic.md`

**File:** `tasting/harness/system_prompts/bird_interact_agentic.md` (new)

`ontology_rag` was incompatible with BIRD-Interact. The new prompt:
- Explicitly allows `ask_user` calls for domain ambiguities (vague terms, missing KB nodes)
- Maintains the KB-search-first discipline (look up terms before asking)
- Does not ask for column names or schema (those come from `get_schema`)
- Respects turn budget (one `ask_user` per ambiguity, no loops)

### Phase 3A — user simulator shim

**File:** `tasting/baselines/user_sim/shim.py` (new)

MCP stdio server exposing one tool: `ask_user(question)`. Implements the paper's function-driven simulator:
- Reads per-task ambiguity JSON from `TASTING_USERSIM_TASK_FILE` (written by orchestrator)
- Routes the agent's question via Haiku (`claude-haiku-4-5-20251001`) to: `AMB:<id>` (return pre-written clarification), `LOC:<fragment>` (localised answer), `UNA` (refusal)
- `TASTING_USERSIM_MOCK=1` returns all clarifications at once — the "idealized" upper-bound baseline (no Haiku cost, useful for upper-bound measurement)

Cost: ~$0.01–0.03/task in live mode.

### Phase 3B — orchestrator: per-task ambiguity file

**File:** `tasting/harness/orchestrator.py`

Before each task run, orchestrator writes a JSON file containing the task's `user_query_ambiguity`, `knowledge_ambiguity`, and `amb_user_query` to a temp directory. Path is injected as `task_vars["TASTING_USERSIM_TASK_FILE"]`, which the user_sim sidecar reads at startup. File is deleted after the task; temp dir deleted after the run.

### Phase 4A — DB exec shim

**File:** `tasting/baselines/db_exec/shim.py` (new)

MCP stdio server matching the paper's DB action space:
- `execute_sql(sql)` — runs SQL under a SAVEPOINT so the agent can trial-and-error DDL without polluting evaluation state
- `get_schema(table?)` — returns `CREATE TABLE` DDL from `information_schema`
- `get_column_meanings(table?)` — returns column names/types/descriptions

Reads `TASTING_DB_DSN` (inherited from env) and `TASTING_DB_NAME` (injected per-task as `{selected_database}`).

Why this fixes 0% on DM tasks: without `execute_sql` and `get_schema`, the agent had no way to discover column types, test its DDL syntax, or iterate. DM tasks require trial-and-error — the paper's agents average many `execute` calls per task.

### Phase 2B + 3C + 4B — cell YAML update

**File:** `tasting/cells/bird-interact/brain-agentic-solar-panel.yaml`

Three changes:
1. `system_prompt_template: ontology_rag` → `bird_interact_agentic`
2. Added `user_sim` sidecar (stdio, env: `TASTING_USERSIM_TASK_FILE`)
3. Added `db_exec` sidecar (stdio, env: `TASTING_DB_NAME={selected_database}`)

Both sidecars inherit `os.environ` (including `TASTING_DB_DSN`, `ANTHROPIC_API_KEY`, `TASTING_USERSIM_MOCK`) and only need per-task vars explicitly.

### Runner extension — sidecar support

**File:** `tasting/harness/runners/claude_agent_sdk.py`

`_build_mcp_servers()` now iterates `engine_cfg.get("sidecars")` and adds each as a direct (non-proxied) stdio MCP server. Sidecars start from `{**os.environ}` and override with resolved per-task env values. The canonical proxy is only used for the main engine (Brain HTTP) — sidecars are purpose-built shims we control.

### Schema extension — `sidecars` in cell schema

**File:** `tasting/harness/schemas/cell.schema.v2.json`

Added `sidecars` as an optional array in `engine` (alongside `tools`, `setup`, `teardown`). Each sidecar has `id` and `mcp: {transport: stdio, command: [...], env: {...}}`. Only stdio is supported (sidecars are local shims; HTTP sidecars would require auth configuration which isn't needed here).

---

## What's still not done (Phase 5)

Follow-up sub-task chaining (SR2 metric) was not implemented. The task: after a priority task scores correct, run the follow-up sub-task by injecting the priority Q&A as conversation history, then score SR2 separately.

Left out because:
1. It requires the runner to support `run_with_history()` — prepending a completed exchange to the agent's initial context
2. It requires the orchestrator to chain two task runs per task
3. It only fires when SR1 passes — with 13.3% SR1 we'd only see 4 follow-up attempts from the first run anyway
4. It's additive — no existing metrics change, it just adds SR2 to the report

Implement this once the Phase 1–4 run shows meaningful SR1 improvement.

---

## Pre-flight before next run

```bash
# 1. Validate the cell (schema + MCP probe on Brain)
tasting validate tasting/cells/bird-interact/brain-agentic-solar-panel.yaml

# 2. Confirm DB is up
cd tasting/scripts/bird-interact-db && make wait

# 3. Check env
echo $FINCH_BRAIN_URL $BRAIN_PROJECT_ID $BRAIN_TOKEN $FINCH_TENANT
echo $TASTING_DB_DSN
echo $ANTHROPIC_API_KEY

# 4. Smoke test (5 tasks, mock user sim, no Haiku cost)
TASTING_USERSIM_MOCK=1 tasting run \
  --cell bird-interact/brain-agentic-solar-panel \
  --slice "selected_database in (solar_panel, solar_panel_M)" \
  --limit 5

# 5. Check traces for ask_user / execute_sql / get_schema tool calls
# If present → sidecars are wired. Then run official:
tasting run --cell bird-interact/brain-agentic-solar-panel --official
```

Expected improvements from these changes:
- Table 1 difficulty: was "unknown" for all 30 — now shows category × tier breakdown
- `hops_to_all_kb`: was always -1.0 — now computes correctly
- BI tasks (solar_panel): 5–10pp improvement from ambiguity resolution via user sim
- DM tasks (solar_panel_M): 0% → meaningful non-zero from schema discovery + execute
