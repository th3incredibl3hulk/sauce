# Collibra connector — design & implementation (2026-05-14)

First end-to-end integration of a live external data catalog (Collibra) into the tasting
harness. This session covers: why we built this, what we shipped, and the exact next
steps to get the first real eval numbers.

---

## Why

The existing benchmarks (BIRD-Interact, τ²-bench) test agents against static corpora or
fixed APIs. The goal here is different: measure whether **governed metadata from a live
Collibra instance actually helps an agent write better SQL**.

Three concrete hypotheses to test:

1. **Collibra lift**: `collibra-agentic` > `bash-agentic` on `exec_accuracy` — i.e.,
   reading governed table/column descriptions from Collibra produces more correct SQL
   than writing from general knowledge.

2. **Skill lift**: `collibra-with-skill-agentic` > `collibra-agentic` — i.e., the
   analyst workflow skill (distilled from solved notebooks) further improves accuracy
   by teaching the agent how *this company's* data is organized.

3. **Navigation value**: `recall@k > 0` on Collibra cells — i.e., the agent actually
   visits the assets that matter (Tables, Columns, Business Terms) before writing SQL.
   Zero recall means the agent writes SQL from hallucination, not from catalog context.

Secondary motivation: this is groundwork for the Brain+Collibra composition (hypothesis 4:
storing analyst skills in Brain and retrieving them semantically outperforms a static
system prompt). That's the next scenario once baselines exist.

---

## What was shipped

### New files

| Path | What |
|---|---|
| `tasting/baselines/collibra/_client.py` | Collibra REST client — OAuth/Basic, cursor pagination, 429-retry, in-process LRU caches. Ported verbatim from `ask-your-data-v0.1/src/tools/collibra/client.py`, stripped of Settings dependency. |
| `tasting/baselines/collibra/shim.py` | MCP stdio shim subclassing `BaselineShim`. Exposes 10 navigation tools. Optional `execute_sql` tool (11th) gated on `TASTING_COLLIBRA_DB_DSN`. |
| `tasting/harness/datasets/text_to_sql_collibra.py` | Dataset adapter. Reads `tasks.jsonl`. Gold = Collibra asset UUIDs. `resolve_reference` = identity. 30% holdout by SHA256. Self-registers as `text-to-sql-collibra@0.1.0`. |
| `tasting/harness/setup/text_to_sql_collibra.py` | `BenchSetup`. `prereqs` checks env vars + tasks.jsonl presence. `bring_up` fires OAuth ping. `seed_engine("brain")` raises `NotImplementedError` with pointer to design doc. |
| `tasting/harness/system_prompts/text_to_sql_collibra_bash.md` | Control system prompt — no catalog, general knowledge only. |
| `tasting/harness/system_prompts/text_to_sql_collibra_agentic.md` | Navigation strategy ported from `collibra-navigator` skill: Tier 1→Tier 2, OOTB type IDs cheat sheet, direction rules, pre-SQL checklist. |
| `tasting/harness/system_prompts/text_to_sql_collibra_with_skill.md` | Same as agentic + "Company Analyst Workflow" section (currently a hand-authored stub; see next steps). |
| `tasting/cells/text-to-sql-collibra/bash-agentic.yaml` | Control cell. |
| `tasting/cells/text-to-sql-collibra/collibra-agentic.yaml` | Collibra cell — search_assets / get_asset canonical binding, `id_field: "id"`. |
| `tasting/cells/text-to-sql-collibra/collibra-with-skill-agentic.yaml` | Collibra + skill cell. |
| `tasting/datasets/text-to-sql-collibra@0.1.0/tasks.jsonl` | 5 seed tasks. UUIDs are `REPLACE_WITH_*` placeholders — not usable until replaced with real asset UUIDs from the live instance. |
| `tasting/datasets/text-to-sql-collibra@0.1.0/manifest.json` | Dataset manifest. `reference_id_space: collibra-asset-uuid`. |
| `tasting/tests/test_text_to_sql_collibra.py` | 8 unit tests — all passing on first run. |
| `tasting/docs/text_to_sql_collibra_eval.md` | Full eval walkthrough (env setup → validate → run → results). |
| `tasting/docs/collibra_integration.md` | Design note: v1 drift risk, frozen-snapshot manifest upgrade path, Brain+Collibra composition options (A: composite shim vs B: Brain as skill store), Dockerized fixture sketch, distillation script plan. |

### Files edited

- `tasting/harness/datasets/base.py` — added `text_to_sql_collibra` to `_import_all_datasets`
- `tasting/harness/env_registry.py` — registered 8 `TASTING_COLLIBRA_*` vars (`URL`, `AUTH_METHOD`, `CLIENT_ID`, `CLIENT_SECRET`, `USERNAME`, `PASSWORD`, `DB_DSN`, `DATASET_DIR`)

### Design decisions made

- **Live instance, no fixture** — simplest v1. Drift risk documented in `collibra_integration.md`
  with a concrete upgrade path (frozen-snapshot manifest).
- **UUID gold (identity resolve_reference)** — one stable id-space, no per-engine translation.
  Follows Brain `aliases.0` precedent but even simpler: asset UUIDs are the canonical IDs.
- **10 navigation tools, no higher-level sugar** — navigation strategy stays in the system
  prompt, not the tools. Matches the tasting philosophy: engines expose raw tools, agents
  reason with them.
- **execute_sql is opt-in** — gated on `TASTING_COLLIBRA_DB_DSN`. Cells that don't need
  interactive SQL just don't set it. The 11th tool appears only when the DSN is set.
- **Brain+Collibra deferred** — composite MCP shim design is documented but not built.
  Correct order: get baseline numbers first, then justify the composition engineering.

---

## Source repo: ask-your-data-v0.1

The Collibra connector was NOT written from scratch. It was adapted from:

```
~/Desktop/ask-your-data-harvester/ask-your-data-v0.1/
  src/tools/collibra/client.py   → tasting/baselines/collibra/_client.py
  src/tools/collibra/tools.py    → collapsed into shim.py call_tool() dispatch
  .claude/skills/collibra-navigator/SKILL.md  → system prompt
  .claude/skills/collibra-operating-model/    → OOTB type IDs in system prompt
```

That repo also contains a full set of **test cases** against a real Collibra instance —
the test cases are the primary input for building the eval dataset (see next steps).

---

## Next steps

The harness is ready. The blocker is the dataset: `tasks.jsonl` has placeholder UUIDs
that can't run until they're replaced with real ones.

### Immediate: dataset population via the ask-your-data-v0.1 test cases

The plan (to be executed by a separate Claude Code instance reviewing ask-your-data-v0.1):

1. **Read the test cases** in `ask-your-data-v0.1/` — these are QA pairs tested against
   a live Collibra instance. Each test case has: a natural language question + expected
   result (SQL or answer) + the assets that were navigated to answer it.

2. **Extract task records** in the `tasting` format:
   ```json
   {
     "schema_version": 1,
     "task_id": "ttsc-NNN",
     "dataset_id": "text-to-sql-collibra@0.1.0",
     "kind": "text-to-sql",
     "query": "<NL question>",
     "context": {"difficulty": "easy|medium|hard"},
     "gold": {
       "sql": ["<gold SQL>"],
       "references": ["<collibra-asset-uuid-1>", "<collibra-asset-uuid-2>"]
     }
   }
   ```
   `gold.references` = UUIDs of the Collibra assets that were actually visited to answer
   the question (Tables, Columns, Business Terms, KPIs, Notebooks consulted).

3. **Write to** `tasting/datasets/text-to-sql-collibra@0.1.0/tasks.jsonl`, replacing the
   5 seed tasks.

4. **Verify format**: run `python3 -m pytest tasting/tests/test_text_to_sql_collibra.py -v`
   after populating — tests will catch malformed UUID format or missing required fields.

### After dataset is populated

```bash
# 1. Export Collibra creds
export TASTING_COLLIBRA_URL=https://<tenant>.collibra.com
export TASTING_COLLIBRA_AUTH_METHOD=oauth
export TASTING_COLLIBRA_CLIENT_ID=...
export TASTING_COLLIBRA_CLIENT_SECRET=...
export ANTHROPIC_API_KEY=sk-ant-...

# 2. Verify connectivity
tasting setup text-to-sql-collibra

# 3. Validate cells
tasting validate tasting/cells/text-to-sql-collibra/bash-agentic.yaml
tasting validate tasting/cells/text-to-sql-collibra/collibra-agentic.yaml
tasting validate tasting/cells/text-to-sql-collibra/collibra-with-skill-agentic.yaml

# 4. Smoke run (5 tasks, ~$4 total)
tasting run-sweep \
  --cells text-to-sql-collibra/bash-agentic,\
text-to-sql-collibra/collibra-agentic,\
text-to-sql-collibra/collibra-with-skill-agentic \
  --limit 5
```

### After first numbers

- **If recall@k = 0 on Collibra cells**: gold UUIDs don't match. Debug with the
  troubleshooting section in `docs/text_to_sql_collibra_eval.md` §9.
- **If exec_accuracy is flat across cells**: the tasks may be too easy (model can write
  correct SQL from general knowledge). Increase difficulty or add tasks that require
  specific column-level semantics only visible in Collibra attributes.
- **If collibra-agentic >> bash-agentic**: hypothesis 1 confirmed. Move to skill lift
  measurement — populate the analyst workflow section in `text_to_sql_collibra_with_skill.md`.

### Longer-term: analyst skill from notebooks

The "Company Analyst Workflow" section in `text_to_sql_collibra_with_skill.md` is currently
a hand-authored stub. To generate it from real company knowledge:

1. Find solved Data Notebooks in Collibra (`search_assets(type_ids=["00000000-0000-0000-0000-000000031116"])`)
2. Read their descriptions and linked source tables
3. Run the distillation script (to be written, see `collibra_integration.md` §5)
4. Commit the updated system prompt and run `collibra-with-skill-agentic` vs `collibra-agentic`

### Even longer-term: Brain+Collibra composition

See `docs/collibra_integration.md` §3. Only worthwhile once single-engine baselines exist.
The design is Option A (composite MCP shim) — one YAML, union tool list. Estimated: 1-2
days of shim engineering once the data and numbers justify it.
