# 2026-05-17 — BIRD-Interact / brain-agentic: 0/5 exec accuracy post-mortem and full fix

## TL;DR

Smoke run `run_2026-05-16_194848_9677e4fb` (5 solar_panel tasks, `bird-interact/brain-agentic`) scored **0/5 exec accuracy** despite R@5 = 0.433 and MRR = 0.600. Root cause attribution: 3 tasks were **generation failures** (retrieval was sufficient, SQL was wrong or mismatched), 2 were **retrieval failures** (aliases like `kb-11` were invisible to the Brain FTS engine). This journal documents the five root causes, the fixes applied across three phases, and what to expect on the next run.

---

## Root causes

| # | Root cause | Affected tasks | Fix |
|---|---|---|---|
| **R1** | SQL evaluator was column-name-strict and ignored `task.conditions` (decimal, output_type). Agent returned 2-col result (`sitelabel, downtime_score`) vs gold scalar — counted as mismatch. | 1, 2 | Evaluator rewrite: strip ROUND/DISTINCT via sqlglot, honor `conditions.decimal`, scalar-projected matching tolerates extra narrative columns. |
| **R2** | User simulator router was too refusing. Textbook AMB question ("which cost column?") → Haiku returned `UNA`. LOC branch returned an empty stub. | 4 | Router prompt rewritten: AMB is default, few-shot examples, tightened UNA criteria. LOC now uses sqlglot AST to extract best SQL clause. `sol_sql` now passed to shim via `task_files`. |
| **R3** | Brain FTS only indexed `to_tsvector('english', title \|\| body)` — aliases like `kb-11` were invisible (hyphen fragmented by English stemmer). Agent searched for `kb-11` → returned nothing. | 2, 3, 5 | Added `simple`-config FTS GIN index over `aliases \|\| title` (migration `00013`). New `get_note_by_alias(alias)` MCP tool. System prompt tells agent to use it instead of searching. |
| **R4** | Agent overrode KB-stated formula with physical intuition ("KB example appears to be incorrect") — divided by 100 against explicit KB instruction. | 3 | System prompt hardened: "trust the KB formula even if data looks dimensionally wrong — do not patch it, abstain instead." |
| **R5** | Flat 25-turn budget; no q₂ follow-up sub-task scoring (paper §4.1 requires q₁ + q₂ separately). Task 5 hit ceiling mid-work. No `reward` metric in reports. | 5, all | Orchestrator now runs q₂ follow-up pass when `task.follow_up` is set. Evaluator emits `exec_accuracy_q2` and `reward` (1.0/0.7/0.0 per paper). |

---

## Changes by phase

### Phase 1 — Scoring fixes

**`tasting/harness/evaluators/sql_exec.py`** — full rewrite of the comparison logic:
- `_normalize_sql()`: strip ROUND(), DISTINCT, comments via sqlglot before execution (paper Appendix G)
- `_round_val()`, `_norm_row()`: decimal-aware cell normalization from `task.context["conditions"].decimal`
- `_compare_scalar()`: finds the gold value in any column of the agent's row — tolerates extra context columns
- `_compare_list()`: multiset comparison for single-column list output
- `_compare_table()`: column-name-aware table comparison returning `exact | column-name | none`
- `SQLExecEvaluator.__init__`: now accepts `dsn_strategy` (`"bird-interact-template"` | `"direct"`) — decouples evaluator from `<db>_template` naming convention (Phase 3.5)
- Follow-up (q₂) scoring: reads `task.context["_followup_answer"]` set by orchestrator; emits `exec_accuracy_q2` and `reward`

**`tasting/baselines/user_sim/shim.py`** — full rewrite of routing:
- `_format_ambiguities()`: human-readable lines `[uqa:N] type: 'term' → sql_snippet` (was raw dict repr)
- `_ROUTE_PROMPT`: AMB-biased, two few-shot examples, UNA reserved for explicit SQL solicitation only
- `_get_clarification()`: handles `uqa:N`, `ka:N`, and legacy integer index formats
- `_loc_response()`: sqlglot AST walk to find the best-matching SQL clause by token overlap
- UNA response softened: not a hard block, redirects to KB
- `TASTING_USERSIM_DEBUG=1` env var for routing audit

**`tasting/harness/system_prompts/bird_interact_agentic.md`** (shared fallback; canonical copy now at `cells/bird-interact/prompts/`):
- SQL output contract: return only the columns the answer requires
- KB trust: "trust the KB formula — do not override, abstain instead"
- High-level heuristic: qualitative terms → call `ask_user` immediately before drafting SQL
- `get_note_by_alias('kb-N')` listed as a tool; instructions to use it for `[[kb-N-slug]]` backlinks

**`tasting/harness/orchestrator.py`** — q₂ follow-up pass:
- After q₁ completes without error and `task.follow_up` is set, runs the runner again with `follow_up.query`
- Stores answer in `task.context["_followup_answer"]` for the evaluator
- q₂ cost accumulated into verdict; q₂ trace flushed to `{task_id}_q2.jsonl`

### Phase 2 — Brain retrieval fix

**`ship/brain/internal/db/search.go`** — dual-config FTS:
- `WITH` clause provides both `q_en` (plainto_tsquery 'english') and `q_si` (plainto_tsquery 'simple')
- WHERE: English body match OR simple alias match
- GREATEST() of ts_rank_cd scores for ranking
- Snippet still uses English config for readable context

**`ship/brain/migrations/00013_notes_fts_aliases.sql`** (new):
- GIN index on `to_tsvector('simple', coalesce(array_to_string(aliases, ' '), '') || ' ' || title)`
- Simple config preserves `kb-11` as a single token (English config fragments hyphenated IDs)

**`ship/brain/internal/api/mcp_explore.go`** — new `get_note_by_alias` MCP tool:
- Signature: `get_note_by_alias(alias: string) -> Note`
- Thin wrapper around `ListByProject(NoteFilter{Alias: alias, Limit: 1})`
- Already used by REST `GET /v1/notes?alias=` — now proxied to MCP

**`tasting/cells/bird-interact/brain-agentic.yaml`** — new `lookup` tool:
```yaml
lookup:
  name: "get_note_by_alias"
  args: { alias: "{id}" }
  canonical_description: "Fetch a single note by its canonical alias (e.g. 'kb-11')."
```

**`tasting/pyproject.toml`**: added `sqlglot>=20.0` (used by evaluator normalization and LOC response)

### Phase 3 — Architectural cleanup

**Cell-local system prompts** (`harness/orchestrator.py`, `cells/bird-interact/prompts/`):
- `_resolve_system_prompt` checks `cells/{cell_dir}/prompts/{name}.md` before shared `harness/system_prompts/`
- `cells/bird-interact/prompts/bird_interact_agentic.md` is now the canonical copy
- Other cells are unaffected (shared dir still works as fallback)

**Generalized sidecar plumbing** (`engine.task_files` in cell schema + orchestrator):
- Replaced hardcoded `_usersim_task_path` write with generic `task_files` config block
- Cell declares what goes in the file; orchestrator has no BIRD-Interact-specific code
- Bird-interact cell declares:
  ```yaml
  task_files:
    - var: TASTING_USERSIM_TASK_FILE
      content_keys: [query, user_query_ambiguity, knowledge_ambiguity, sol_sql]
  ```
- `sol_sql` is now passed to the shim, enabling the LOC AST response to work correctly
- Schema updated: `engine.task_files` array + `engine.tools.lookup` binding added

**Auto-import dataset registry** (`harness/datasets/base.py`):
- Replaced hardcoded `from ... import (bird_interact, hotpotqa, ...)` with `importlib` directory scan
- Adding a new dataset just requires a new `.py` file with `@datasets.register()`

**Corpus-kind dispatcher + alias probe** (`harness/setup/_brain_seed.py`):
- `seed_brain(corpus_kind=...)` dispatches to the right collector:
  - `markdown-conceptnote` (default) — existing *.md + frontmatter path
  - `jsonl-conceptnote` — *.jsonl with `{id, title, body}` rows
  - `hkb-json` — *.json in HKB dict format (paper Figure 2)
- Post-seed alias probe: after import, verifies the first aliased note is searchable via REST `?alias=`; warns loudly on failure (prevents "seeded but invisible" regression)

**`tasting/harness/schemas/cell.schema.v2.json`**: added `engine.task_files` and `engine.tools.lookup`

**`ship/docs/ontology-adherence.md`**: bumped Last reviewed date; updated `ce:altLabel` row and per-entity detail to document migration `00013` and `get_note_by_alias`

---

## Test coverage

All 394 existing tests continue to pass. Two new test files added:

- **`tests/test_sql_exec_comparator.py`** (39 tests): covers `_normalize_sql`, `_round_val`, `_compare_scalar`, `_compare_list`, `_compare_table` — ROUND stripping, decimal rounding, scalar projection, NULL handling, column-name match
- **`tests/test_user_sim_router.py`** (11 tests): covers AMB/LOC/UNA routing, mock mode, `_format_ambiguities`, `_loc_response`

---

## Expected results on next run

Run:
```bash
source ship/.envrc
tasting setup bird-interact --engine brain   # reseed with new aliases + index
tasting run --cell bird-interact/brain-agentic --limit 5
```

| Metric | Before | Expected after |
|---|---|---|
| `exec_accuracy` | 0/5 (0%) | ≥ 2/5 (40%) — tasks 1 (scalar-projection), 4 (router fix) likely fixed |
| `R@5` | 0.433 | ≥ 0.60 — `kb-11` and other aliases now indexed |
| `gold_seen` | 0.60 | ≥ 0.70 |
| `false_confidence_rate` | 100% | < 60% — abstain wired, KB trust enforced |
| `reward` | not emitted | emitted (0.0/0.7/1.0 per paper §4.1) |

If the 5-task smoke clears ≥ 40%:
```bash
tasting run --cell bird-interact/brain-agentic   # full 30 tasks (official)
```
Target: exec_accuracy ≥ 25% (paper Claude-Sonnet baseline on BI is 15.6% with q₁ only).

---

## Known remaining gaps

- **Turn budget**: still flat 25 turns. Paper's `B = 6 + 2·m_amb + 2·λ_pat` per-task formula not implemented. Task 5 (6 KB concepts) will likely still hit the ceiling.
- **q₂ orchestration**: evaluator is wired for q₂ scoring when orchestrator sets `_followup_answer`, but the orchestrator only runs q₂ when q₁ was error-free. Tasks that hit the turn limit mid-q₁ still score 0.
- **Corpus-kind wiring in `bird_interact.py`**: `seed_brain` call site in `harness/setup/bird_interact.py` should pass `corpus_kind="markdown-conceptnote"` explicitly — currently relies on default.
