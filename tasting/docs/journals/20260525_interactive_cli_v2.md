# 2026-05-25 — Interactive CLI v2: schema v5, faceted selection, unified MCP model

**Branch:** `feat/tasting-refinement-and-scope-reduction`
**Scope:** Continuation of `20260525_interactive_cli.md`. Deeper UX fix and schema cleanup.

---

## Motivation

The Phase 1 interactive CLI shipped but revealed four structural problems when run against a real terminal:

1. **Bird-interact was silently scoped to `solar_panel` database.** The slice `selected_database=solar_panel` was hard-baked into `harness/setup/bird_interact.py:cell_template()` and `env_exports()`, and propagated into every canonical cell YAML. A user running `tasting new` against bird-interact had no way to select any other of the 11 databases.

2. **The wizard separated "engine" from "tools" as if they were different concepts.** Architecturally, engines _are_ MCP servers. The `engine:` + `engine.sidecars:` schema split caused the wizard to treat the primary server as a special case and never expose sidecars to the user. A user wanting Collibra + Redshift + Brain in one run had to hand-write a cell YAML.

3. **`questionary.checkbox` was called with `default=<list>`.** The `default` parameter in questionary 2.x is `Optional[str]` — a single focused item, not a pre-check list. Pre-checking items requires `Choice(checked=True)` objects. This caused a `ValueError` crash at Step 2 every time the wizard entered a faceted benchmark.

4. **No onboarding path.** A new contributor had no single command that showed them benchmark status and walked them through setup.

Additionally: no users exist on the platform yet, making this a zero-cost moment to clean up all the accumulated schema versions, orphan directories, and dead CLI commands.

---

## Architecture decisions

### Schema v5 — flatten `engine` + `sidecars` into `mcp_servers[]`

**Decision:** replace:
```yaml
engine:
  id: brain
  mcp: {transport: http, url: ...}
  sidecars:
  - id: user_sim
    mcp: {transport: stdio, command: [...]}
```
with:
```yaml
mcp_servers:
- id: brain
  role: primary
  mcp: {transport: http, url: ...}
- id: user_sim
  role: sidecar
  mcp: {transport: stdio, command: [...]}
```

**Why:** `engine` implied the primary server was architecturally special. In practice, the orchestrator dispatches based on `mcp.transport` — the role is a runtime routing hint, not a structural distinction. A flat list makes multi-server composition natural and removes the asymmetry between primary and sidecars.

**Backward compat:** `harness/cell_loader.py:_normalize_v5_to_v4()` converts v5 cells to v4 layout before any runtime processing. No downstream code needed to change. Since no external users exist, `schema_version 3` and `4` schema files were deleted.

### Faceted task selection

**Decision:** add `Dataset.facets() -> dict[str, list[str]]` to the base class. Each dataset scans its tasks.jsonl at load time and returns available filter dimensions (e.g., `{"selected_database": ["solar_panel", "cybermarket_pattern", ...], "category": ["SELECT", "DML", ...]}`).

**Why:** the wizard previously required `BenchSetup.wizard_profile()["slices"]` — a hand-curated list of slice expressions written at dev time. This couldn't reflect actual data (what databases are actually in the ingested dataset) and couldn't compose multiple filters. Facets are derived from real task data.

**Slice expression:** `harness/core/slice.py:build_slice(facets: dict[str, list[str]]) -> str | None` converts wizard selections to the existing slice expression format understood by `Dataset.load_tasks()`:
- Single value: `selected_database=solar_panel`
- Multiple values: `selected_database in (solar_panel, cybermarket_pattern)`
- Multiple facets: comma-separated AND

### questionary pre-check fix

**Decision:** switch from `choices=[{"name": v, "value": v}]` + `default=all_values` to `choices=[Choice(title=v, value=v, checked=True)]` with no `default=` kwarg.

**Why:** `questionary.checkbox(default=)` is `Optional[str]` — it sets the initially focused item. Pre-checking items on open requires `Choice(checked=True)`. Passing a list as `default` causes questionary 2.x to validate `default not in choices` using `Choice.__eq__`, which returns `NotImplemented` for string comparison, causing a `ValueError`.

**Applied in:** `dataslice.py` (all facet values pre-selected), `mcp_servers.py` (removed stale `default=[...]` — pre-check was already correct via `"checked": c.get("default", False)`), `setup_wizard.py` (removed `default=[]`).

### `tasting setup` becomes interactive when called with no arg on TTY

**Decision:** `cmd_setup(args)` checks `args.bench is None and sys.stdin.isatty()` and delegates to `harness/cli_interactive/setup_wizard.py:run_setup_wizard()`. The non-interactive path (bench arg provided, or no TTY) is unchanged.

**Why:** allows new contributors to run `tasting setup` and discover available benchmarks with their prereq status before writing any YAML.

### Deadcode removal

No external users exist. Cost of removing dead code is zero; cost of keeping it grows with every new contributor. Removed in this PR:
- `cells/text-to-sql/` (orphan directory — no registered bench named `text-to-sql`)
- `cells/text-to-sql-collibra/collibra-mtm-sweep.yaml` (schema_version 1 sweep format, dead runner)
- `harness/schemas/cell.schema.json`, `v2.json`, `v3.json`, `v4.json` — only v5 schema remains
- `import-historical` CLI command and its handler (was for backfilling legacy external run results)
- `_KB_ID_RE` / `kb-{N}` in `baselines/grep/shim.py` — the Wave 13 alias contract is superseded by `source_document.body.id`; grep shim now uses file stem as ID for markdown corpora
- `harness/cli_interactive/watch/panes.py` — Textual widget classes that were defined but never imported

---

## Files changed

### New files

| File | Purpose |
|---|---|
| `harness/schemas/cell.schema.v5.json` | JSON Schema for v5 cell format (`mcp_servers[]` instead of `engine:`) |
| `harness/_paths.py` | Canonical `REPO_ROOT`, `TASTING_DIR`, `DATASETS_DIR` constants — replaces per-file `Path(__file__).resolve().parents[N]` |
| `harness/core/slice.py` | `build_slice(facets)` → slice expression string |
| `harness/cli_interactive/setup_wizard.py` | Interactive `tasting setup` (no args + TTY path) |
| `harness/cli_interactive/wizard/steps/mcp_servers.py` | Replaces `tools_mcp.py`; multi-select MCP picker with pre-check via candidate `default` flag |
| `tests/test_schema_v5_migration.py` | 11 tests for `_normalize_v5_to_v4` |
| `tests/test_setup_wizard_no_tty.py` | 5 tests for TTY guard in `cmd_setup` |

### Modified files

**Schema and loader**
- `harness/cell_loader.py` — added `_normalize_v5_to_v4()` at the top of `load_cell()`
- `harness/cli.py` — `_validate_schema` selects v4/v5 schema by version; `_validate_mcp` handles `mcp_servers[]`; `cmd_setup` gains TTY branch; added `list-benches`, `list-cells`, `status` subcommands; removed `import-historical`
- `harness/schemas/cell.schema.v5.json` — new (see above)

**Dataset contract**
- `harness/datasets/base.py` — added `facets() -> dict[str, list[str]]` (default `{}`), `count_tasks(slice_expr)` (default iterates `load_tasks`)
- `harness/datasets/bird_interact.py` — implements `facets()`: scans tasks.jsonl for `selected_database`, `category`, `difficulty_tier`, `output_type`
- `harness/datasets/tau2.py` — implements `facets()`: discovers available domains from `DATASETS_DIR` glob
- `harness/datasets/text_to_sql_collibra.py` — implements `facets()`: scans tasks.jsonl for tags and context fields

**Bench setup**
- `harness/setup/base.py` — fixed `schema_version: 3 → 4` in base `cell_template()`; added `brain_mcp_candidate(extra_required_env=[])` staticmethod (centralizes Brain MCP definition that was duplicated 3×); `MCPCandidate` TypedDict gains `default: bool` and `roles: list[str]`; `wizard_profile()` default returns well-formed profile
- `harness/setup/bird_interact.py` — removed `selected_database=solar_panel` from `env_exports()` and `cell_template()`; updated `wizard_profile()` to use `brain_mcp_candidate()`, added `default`/`roles` to all candidates, fixed `retrieval_id_field: aliases.0 → source_document.body.id`
- `harness/setup/tau2.py` — fixed `parents[4] → parents[3]` off-by-one; updated `wizard_profile()` to use `brain_mcp_candidate()`, added `default`/`roles`
- `harness/setup/text_to_sql_collibra.py` — updated `wizard_profile()`: Collibra `default=True`, Redshift `default=False, roles=["sidecar"]`; Brain via `brain_mcp_candidate()`

**Wizard**
- `harness/cli_interactive/wizard/draft.py` — `WizardState` gains `facets: dict`, `mcp_selections: list`, `run_id: str`
- `harness/cli_interactive/wizard/steps/dataslice.py` — rewritten: faceted multi-select via `Choice(checked=True)`, live task count, fallback to profile slices
- `harness/cli_interactive/wizard/steps/bench_select.py` — removed hardcoded `"[text-to-sql] Bring your own"` synthetic choice; registry is authoritative
- `harness/cli_interactive/wizard/steps/mcp_servers.py` — new; multi-select with `"checked": c.get("default", False)`, primary picker, live probe
- `harness/cli_interactive/wizard/writer.py` — emits schema_version 5; builds `mcp_servers[]` from `state.mcp_selections`; builds slice from `state.facets` via `build_slice`
- `harness/cli_interactive/wizard/runner.py` — pre-allocates `run_id` via `uuid4().hex[:12]`; passes via `ns.run_id` (removes racy mtime scan of `RUNS_DIR`); appends `mode` to history record; uses `mcp_servers_step`

**History / watch**
- `harness/orchestrator.py` — calls `HistoryStore().update_status(run_id, status, primary_metric)` on run completion (history rows were stuck at `"started"`)
- `harness/cli_interactive/history/commands.py` — fixed stale `config_snapshot.yaml` fallback → reads `runs/<run_id>/config.json` via `tempfile.NamedTemporaryFile`
- `harness/cli_interactive/watch/app.py` — fixed event name `task_complete → verdict_appended`; replaced `update_cell()` with `clear()+add_row()` to avoid Textual API drift

**Tests**
- `tests/test_wizard_profile.py` — added `test_wizard_profile_mcp_candidates_have_required_fields` and `test_bench_setup_facets_returns_dict`
- `tests/test_migration_parity.py` — updated `test_migration_covers_all_cells` to check for v5 (was v3)
- `tests/test_negative_paths.py` — replaced deleted-schema test with `test_cell_v5_schema_rejects_missing_mcp_servers`
- `tests/test_grep_shim.py` — updated markdown-mode assertions after removing `kb-{N}` prefix (IDs are now file stems)
- `tests/test_schemas.py` — removed v2/v3 schema tests (files deleted)
- `tests/test_cli_smoke.py` — removed `test_import_historical_missing_dir`

**Cell YAMLs** (all migrated to v5)
- `cells/bird-interact/grep-retrieval-only.yaml`
- `cells/bird-interact/brain-agentic.yaml` — also: `retrieval.id_field: aliases.0 → source_document.body.id`
- `cells/bird-interact/bash-agentic.yaml`
- `cells/bird-interact/bash-agentic-solar-md.yaml`
- `cells/bird-interact/brain-retrieval-only.yaml` — also: `retrieval.id_field` fix
- `cells/tau2-banking-knowledge/grep-retrieval-only.yaml`
- `cells/tau2-banking-knowledge/bash-agentic.yaml`
- `cells/tau2-banking-knowledge/brain-agentic.yaml`
- `cells/text-to-sql-collibra/collibra-agentic.yaml`
- `cells/text-to-sql-collibra/collibra-with-brain-agentic.yaml`
- `cells/text-to-sql-collibra/collibra-with-skill-agentic.yaml`
- `cells/text-to-sql-collibra/redshift-agentic.yaml`

**Deleted**
- `cells/text-to-sql/grep-retrieval-only.yaml` and `cells/text-to-sql/` dir
- `cells/text-to-sql-collibra/collibra-mtm-sweep.yaml`
- `harness/schemas/cell.schema.json`, `cell.schema.v2.json`, `cell.schema.v3.json`, `cell.schema.v4.json`
- `harness/cli_interactive/watch/panes.py`

---

## Test coverage after this change

```
# Core new tests (all pass):
pytest tests/test_schema_v5_migration.py     # 11 tests — _normalize_v5_to_v4 branches
pytest tests/test_setup_wizard_no_tty.py     # 5 tests  — TTY guard in cmd_setup
pytest tests/test_wizard_profile.py          # 4 tests  — profiles + mcp_candidates + facets
pytest tests/test_wizard_no_engine_imports.py # 1 test  — steps don't import bench modules
pytest tests/test_grep_shim.py               # 11 tests — grep shim including updated md mode
pytest tests/test_migration_parity.py        # 1 test   — all cells at v5
pytest tests/test_negative_paths.py          # 7 tests  — v5 schema rejects missing mcp_servers
```

Pre-existing failures (unrelated to this work, present before this change):
- `test_bm25_shim.py` — `rank_bm25` not installed
- `test_task_type_defaults.py` — `"qa"` task type not registered (unimplemented feature)
- `test_validate_gates.py::test_fails_when_evaluator_rejects_corpus_kind` — `_validate_evaluator_compat` skips v4+ cells because `corpus.kind` was a v2-only field; test is testing dead v2 behavior
- `test_dataset_registry.py` — manifest schema drift (pre-existing)

---

## How to test end-to-end

```bash
# Install interactive extras
pip install -e '.[interactive,service]'

# Full wizard flow
tasting new
# Expected: Step 2 shows faceted database checkbox with ALL bird-interact databases
# pre-checked; Step 4 shows MCP servers with defaults pre-checked

# Non-interactive (CI)
tasting new --bench bird-interact --mode retrieval-only \
  --slice "selected_database=solar_panel" --mcp-preset grep \
  --prompt bird_interact_agentic --slug smoke-grep --limit 3 --dry-run

# Setup onboarding
tasting setup                          # interactive (on TTY)
tasting setup bird-interact            # non-interactive (as before)
echo '' | tasting setup                # non-TTY → exits 2 with hint

# Discoverability
tasting list-benches
tasting list-cells
tasting status

# History and watch
tasting history                        # shows rows with status (not stuck at "started")
tasting watch <run_id>                 # progress counter increments per task

# Schema migration smoke
grep schema_version cells/**/*.yaml   # should all be 5
tasting validate cells/bird-interact/grep-retrieval-only.yaml  # passes v5 schema
```

---

## Known limitations and follow-up work

### Facets require dataset to be ingested

`Dataset.facets()` in `bird_interact.py` and `text_to_sql_collibra.py` scans the tasks.jsonl at call time. If the dataset hasn't been ingested, `facets()` returns `{}` and the wizard silently falls back to `_run_slice_fallback` using the profile's `slices` list. This is graceful but silent. **Fix:** add a warning in `_run_faceted_or_slice` when `facet_options` is empty: `"Dataset not yet ingested — showing default slices. Run tasting setup <bench> first."`.

### `tau2.facets()` returns only registered domains

`tau2.py:facets()` globs `DATASETS_DIR` for directories matching `tau2-*@*`. If no tau2 dataset is ingested, `facets()` returns `{}`. **Fix:** same as above — warn and fall back gracefully.

### `cells/<bench>/_user/` gitignore

Wizard-generated cells land in `cells/<bench>/_user/`. Added to `.gitignore` in this PR. Any cells already committed to `_user/` by mistake would need to be removed with `git rm --cached`.

### MCP probe on Step 4 can be slow

`_probe_single()` in `mcp_servers.py` launches the shim process synchronously per selected server. For users with slow startup (Brain HTTP endpoint down, Collibra latency), this blocks the wizard for several seconds. **Fix:** run probes in parallel via `concurrent.futures.ThreadPoolExecutor` and show a spinner.

### `tasting watch` requires `tasting serve` running

If the service is down, `watch/app.py` shows empty tables with no error message. **Fix:** add a `GET /v1/health` check before mounting the Textual app; exit with a helpful message if it fails.

### Writer `build_cell_dict` — `+evaluator` additive prefix not preserved

`wizard/writer.py:build_cell_dict` sets `evaluators` to `state.evaluators` (the defaults list). The existing `+column-f1` additive-prefix pattern in canonical cells is not preserved by the wizard. Any bench whose `default_evaluators()` returns `["+recall@k", ...]` would work fine; but if a bench returns base names, the `+` prefix would be missing. **Fix:** read the manifest's `default_evaluators` via `dataset_loader` rather than calling `setup.default_evaluators()` directly and add the `+` prefix logic from the canonical cells.

### History `mode` field missing for wizard-runs before this change

History rows appended by Phase 1 wizard (`runner.py` before this fix) have no `mode` key. `history/commands.py` reads `mode` from the row and displays it. Old rows will show blank mode. **Fix:** `HistoryStore.migrate_missing_mode()` — a one-time scan that reads the `config.json` for each run and backfills `mode`.

### ~~`dataslice.py` imports `questionary.Choice` directly~~ (fixed in this PR)

`from questionary import Choice` is now inside `_run_faceted` with a `try/except ImportError` guard matching the pattern used by the rest of `cli_interactive/`.
