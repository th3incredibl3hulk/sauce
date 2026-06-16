# Schema v3 migration — best-in-class platform overhaul

**Date:** 2026-05-18
**Branch:** `feat/collibra-connector`
**Scope:** All `cells/**/*.yaml`, all `harness/` modules, new abstractions

---

## Motivation

Schema v2 had accumulated friction that made each new benchmark harder than
the last:

- `cell.mode` (`agentic | retrieval-only`) was functionally identical to
  "runner present?", yet was required in every cell.
- `cell.scenario` was vestigial — zero hits anywhere in `harness/`, `service/`, or `ui/`.
- `cell.corpus` was a dict `{source, kind, project}` but only `source` was ever
  used by the orchestrator; `kind` and `project` existed mainly to satisfy
  schema fields.
- `engine.tools` forced cells to re-declare every MCP tool (name, args,
  canonical_description) — duplicating information the engine's own `tools/list`
  already carries.
- `interaction.budget_policy` was nested inside a separate `interaction:` block
  with no clear motivation for the nesting.
- `_import_all_setups()` in `cli.py` was a manual allowlist — adding a new
  benchmark required editing it.
- The budget-policy class lived inside `harness/datasets/bird_interact.py`, not
  in a discoverable registry.
- There was no `TaskType` abstraction — family-level defaults (evaluators,
  reporters, budget policy) were inlined in every cell YAML.
- `dataset_loader.py` didn't exist — manifests couldn't be discovered without
  importing a Python `Dataset` class.

---

## What shipped

### New abstractions (all green-tested)

| Module | What it does |
|---|---|
| `harness/budget_policies/` | Auto-discovered BudgetPolicy registry. `bird_interact_a_interact` moved here from `datasets/bird_interact.py`. |
| `harness/task_types/` | TaskType registry — `bird_interact`, `tau2`, `text_to_sql`, `qa`. Each carries `default_evaluators`, `default_reporters`, `default_budget_policy`. |
| `harness/cell_loader.py` | Default-merge pipeline: `TaskType defaults → manifest.default_overrides → cell YAML → CLI flags`. |
| `harness/dataset_loader.py` | Glob-walks `datasets/*@*/manifest.json`, LRU-cached. `load_manifest()`, `task_type_for()`, `default_overrides_for()`. |
| `harness/migrate.py` | Idempotent v2→v3 cell migrator. CLI: `tasting migrate --in cells/ --out cells/ [--dry-run] [--diff]`. |
| `harness/schemas/cell.schema.v3.json` | The new canonical cell schema. |
| `harness/schemas/dataset_manifest.schema.v2.json` | Dataset manifest schema (schema_version: 2, adds required task_type). |

### Schema v3 — what changed

**Removed:**
- `cell.scenario` — vestigial, 0 usages
- `cell.mode` — derived rule: runner present → agentic; absent → retrieval-only
- `cell.corpus.kind`, `cell.corpus.project` — `corpus:` is now a plain path string or null
- `cell.engine.tools` — the entire tool-binding block
- `cell.interaction` — flattened into `cell.budget_policy` + `cell.budget_overrides`
- `runner.max_turns_rationale`

**Added:**
- `cell.task_type` (required) — must be in the task_types registry
- `cell.engine.retrieval` — `{id_field, per_tool, exclude_from_scoring}`
- `cell.engine.canonical_descriptions` — optional `{tool_name: text}` overrides
- `cell.evaluators` supports `"+sql-exec"` / `"-recall@k"` additive/subtractive form

**v3 minimal skeleton:**

```yaml
schema_version: 3

cell:
  id: text-to-sql-collibra/collibra-agentic
  task_type: text-to-sql
  dataset: text-to-sql-collibra@0.1.0
  engine:
    id: collibra
    mcp: { transport: stdio, command: [...], env: {...} }
    retrieval: { id_field: id }
  runner:
    model: claude-sonnet-4-6
    max_turns: 35
    max_budget_usd: 2.00
    system_prompt_template: text_to_sql_collibra_agentic
```

Mode is now derived: `runner:` present → agentic; absent → retrieval-only.
No `evaluators:` needed if the task_type defaults are correct.

### Cells migrated

All 30 non-sweep cells migrated to v3:
- `cells/bird-interact/` (4 cells)
- `cells/tau2/` (10 cells)
- `cells/text-to-sql-collibra/` (5 cells, excl. mtm-baseline.yaml sweep)
- `cells/hotpotqa/`, `cells/wixqa/` (3 cells)
- `cells/tau-bench-banking/` (1 cell)
- `cells/example.yaml`

### Manifests upgraded

All 5 `datasets/*@*/manifest.json` files upgraded from ad-hoc JSON to
schema_version: 2 with required `task_type` field:
- `bird-interact@1.0.0` → `task_type: bird-interact`
- `text-to-sql-collibra@0.1.0` → `task_type: text-to-sql`
- `tau2-mock@17e07b1` → `task_type: tau2`
- `tau-bench-banking@1.0.0` → `task_type: tau2`
- `solar-panel-md@1.0.0` → `task_type: bird-interact`

### Auto-discovery

`_import_all_setups()` in `cli.py` now glob-discovers `harness/setup/*.py`
instead of maintaining a hardcoded list. Adding a new benchmark requires
only a new `.py` file that calls `setups.register()` at module bottom — no
edits to `cli.py`.

### `exclude_from_scoring`

New `engine.retrieval.exclude_from_scoring` list. Tool results for excluded
tools (e.g. `bash`, `execute_sql`) no longer feed into `retrieved_ids`,
preventing them from inflating or distorting recall@k / precision@k.

```yaml
engine:
  retrieval:
    id_field: aliases.0
    exclude_from_scoring: [bash, execute_sql]
```

### `BenchSetup.cell_template()` upgraded

All three setup classes (`bird_interact`, `tau2`, `text_to_sql_collibra`) now
emit schema v3 cells from `cell_template()`. `mode:` is gone; `corpus:` is a
flat string; `task_type:` is present; `budget_policy` is injected at cell root
for BIRD-Interact agentic cells.

---

## Backwards compatibility

The harness is fully backwards-compatible with v2 cells: the orchestrator,
runner, and `build_cell_variables()` all detect the schema version and handle
both shapes. v2 cells continue to work without migration.

Migration is opt-in via `tasting migrate`. Run it once, verify with
`--dry-run --diff`, then commit.

---

## Tests added / modified

| File | What it covers |
|---|---|
| `tests/test_migration_parity.py` (73 tests) | All non-service v3 cells have required fields, no dropped fields, flat corpus |
| `tests/test_dataset_registry.py` (37 tests) | Every manifest validates against schema, task_type in registry, prefix fallback, cache-clear |
| `tests/test_schemas.py` (extended) | v3 schema golden tests, all v3 cells validate, schema routing for v1/v2/v3 |
| `tests/test_task_type_defaults.py` (existing) | TaskType default_evaluators non-empty |

Total: 588 tests passing.

---

## Known gaps / follow-ups

- `canonical_description` strings still live in cell YAML (`engine.canonical_descriptions`) or
  as v2 `engine.tools.<slot>.canonical_description`. Moving them into the MCP shims' own
  `tools/list` responses would close the loop — tracked as a future PR.
- `_service/` cells are not migrated (they use dynamic dataset IDs like `tau2` without
  `@version` pins, which fails the v3 pattern constraint). They're excluded from v3
  validation. A follow-up should either give them valid dataset pins or remove them.
