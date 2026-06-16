# 2026-05-25 — Interactive CLI: `tasting new`, `history`, `watch`, `ui`

**Branch:** `feat/tasting-refinement-and-scope-reduction`
**Scope:** New `harness/cli_interactive/` package; additive-only changes to three existing files

---

## Motivation

Tasting's only UX path was "edit a v4 cell YAML by hand → `tasting validate` → `tasting run`". The cell schema is intentionally strict (config_hash gates comparability; score-determinism requires the cell to be the source of truth), but for anyone who isn't already familiar with the schema it is a barrier. The goal was a best-in-class CLI wizard that removes the barrier **without touching the scoring path** — the wizard is a YAML generator, not a parallel run path.

Three additional surfaces were missing:

- **Session history** — no way to list what you've run or re-run with the same config.
- **Live monitoring** — `tasting run` prints nothing until completion; no way to watch a long eval in flight.
- **Web UI launch** — the service + React UI already exist but there was no one-liner to boot and open them.

---

## Design decisions

### 1. Wizard generates a real v4 cell YAML, then calls `cmd_run`

The core invariant is that `cmd_run` is the only path that touches scoring logic. The wizard assembles a `WizardState` dataclass, converts it to a v4 cell dict (starting from `BenchSetup.cell_template()` to guarantee benchmark-specific defaults are inherited), writes it to `cells/<bench>/_user/<slug>.yaml`, calls `cmd_validate`, then calls `cmd_run`. Determinism test: `verdicts.jsonl` from a wizard-generated cell must be byte-identical to one from an equivalent hand-written cell.

### 2. `WizardProfile` extension point on `BenchSetup`

Per-benchmark knowledge (available slices, MCP candidates, optional evaluators, required env vars) lives in a `wizard_profile() -> WizardProfile` method on each `BenchSetup` subclass. The wizard steps only consume `WizardProfile` — they never import concrete setup subclasses. A lint test enforces this:

```
tests/test_wizard_no_engine_imports.py
```

Adding a new benchmark = ship a `BenchSetup` subclass with a `wizard_profile()` override. Zero wizard code changes required.

### 3. `questionary` for interactive prompts; non-TTY fallback via flags

`questionary` (prompt_toolkit-based) was chosen over `InquirerPy` (less maintained) and `Textual` (overkill for a linear wizard). All wizard steps that call `prompts.select` / `prompts.checkbox` first call `_check_tty()`. In a non-TTY context (CI, piped stdin) the error message lists the corresponding flags:

```
tasting new --bench <id> --mode <mode> --slice <expr> --mcp-preset <name> --prompt <id> --slug <slug>
```

### 4. Ctrl-C saves a resumable draft

`wizard/runner.py` wraps the entire step pipeline in `try/except KeyboardInterrupt`. On interrupt, `draft.save_draft(state)` writes `~/.config/tasting/drafts/<slug>.json` and prints `tasting new --resume <slug>`. The draft records which steps completed, so re-entry skips them.

### 5. `tasting watch` = Textual TUI consuming the existing service SSE

The service already has `GET /v1/runs/{id}/events?cursor=<offset>` (cursor-based JSON pagination, not true SSE). The `watch/sse_client.py` async iterator wraps it with bounded queue (maxsize=1024, drop-oldest on overflow) and exponential backoff reconnect (cap 5s). The Textual app polls `/v1/runs?status=running` every 2s and spawns one stream task per active run.

Stalled detection: `now - last_event_ts > stall_threshold_s` (default 60s), matching pesto's heartbeat-delta pattern.

### 6. Interactive extras are a separate optional dependency group

All `cli_interactive/` imports are lazy (inside the handler functions). If `questionary` is missing, a clear install hint is shown and the command exits 1. This keeps the base `tasting` install completely unaffected.

```toml
interactive = ["questionary>=2.0", "rich>=13.7", "textual>=0.60", "httpx>=0.27"]
```

---

## Files changed

### Modified (additive only)

| File | Change |
|---|---|
| `harness/cli.py` | Added `register_subcommands(sub)` call (try/except ImportError) after `p_serve`; added `elif hasattr(args, "func"): sys.exit(args.func(args))` dispatch branch; added `→ tasting watch {run_id}` hint after run start in `cmd_run` |
| `harness/setup/base.py` | Added `MCPCandidate`, `SliceOption`, `PromptTemplate`, `WizardProfile` TypedDicts; added `BenchSetup.wizard_profile()` default method |
| `harness/setup/bird_interact.py` | Override `wizard_profile()`: 3 MCP candidates (grep, bash, brain/http), 2 slices (solar_panel, all), bird_interact-prefixed prompt templates |
| `harness/setup/tau2.py` | Override `wizard_profile()`: 2 MCP candidates (bash, brain/http), required_env `[TASTING_TAU2_REPO, ANTHROPIC_API_KEY]` |
| `harness/setup/text_to_sql_collibra.py` | Override `wizard_profile()`: 3 MCP candidates (collibra, redshift, brain/http), required_env `[TASTING_COLLIBRA_URL]` |
| `pyproject.toml` | Added `[project.optional-dependencies] interactive = [...]` |

### Created

```
harness/cli_interactive/
  __init__.py
  _register.py           # argparse subparsers for new/history/watch/ui; lazy dispatch
  prompts.py             # questionary wrappers; _check_tty() → NonInteractiveError
  io.py                  # _open_editor(), print_header/step/ok/warn/error helpers
  ui_launcher.py         # cmd_ui: port check → spawn serve → poll /v1/health → browser
  wizard/
    __init__.py
    profile.py           # load_profile(bench_id) via registry; list_bench_ids()
    draft.py             # WizardState dataclass; save_draft/load_draft at ~/.config/tasting/drafts/
    writer.py            # build_cell_dict(state): starts from cell_template(), fills engine block
                         # write_cell_yaml(state): writes v4 YAML, calls cmd_validate
    runner.py            # run_wizard(args): orchestrates 7 steps; Ctrl-C → save draft
    steps/
      __init__.py
      bench_select.py    # Step 1: questionary.select over setups.keys()
      dataslice.py       # Step 2: mode + slice; inline dataset probe + ingest offer
      evaluators.py      # Step 3: checkbox over optional_evaluators; non-interactive flag path
      tools_mcp.py       # Step 4: MCP candidate list + "Register new"; live tools/list probe
      prompt_step.py     # Step 5: prompt template list + $EDITOR customise path
      preflight.py       # Step 6: env var check; BenchSetup.prereqs(); dataset probe; inline setup
      review.py          # Step 7: yaml.safe_dump preview; questionary.confirm
  history/
    __init__.py
    store.py             # JsonlStore at ~/.config/tasting/history.jsonl; corrupt-line tolerant
    commands.py          # cmd_history: table / --rerun / --edit; snapshot fallback for deleted cells
  watch/
    __init__.py
    sse_client.py        # async cursor-resuming stream; bounded queue; reconnect backoff
    panes.py             # ActiveTable / RecentTable widgets (Textual DataTable subclasses)
    app.py               # WatchApp(textual.app.App); 2s poll + per-run SSE; stall detection

tests/
  test_wizard_profile.py          # Every BenchSetup returns valid WizardProfile; evals match default_evaluators()
  test_wizard_no_engine_imports.py # AST lint: wizard/steps/*.py must not import concrete bench setup modules
```

---

## Known limitations and follow-up work

### Cell dict assembly in `wizard/writer.py`

`build_cell_dict` starts from `BenchSetup.cell_template(mode)` which returns schema v4 for all three concrete setups but schema v3 for the base-class fallback. Any new `BenchSetup` subclass that doesn't override `cell_template()` will generate a v3 cell (which will fail `cmd_validate`). **Fix:** Override the base `cell_template()` to emit v4, or add a v3→v4 upgrade path in `writer.py`.

The evaluator merge logic in `build_cell_dict` is intentionally conservative: it replaces with `state.evaluators` (defaults) and appends extras as `+name`. The existing `+column-f1` pattern in canonical cells is not reproduced here — if a benchmark's default evaluators already include additive prefixes (e.g. from the manifest), the writer drops them. **Fix:** read the manifest's `default_evaluators` via `dataset_loader` instead of calling `setup.default_evaluators()` directly.

### `_do_run` run_id capture is brittle

`runner.py:_do_run` discovers the run_id by scanning `RUNS_DIR` for the most-recently-modified subdirectory after `cmd_run` returns. This works in practice but is racy if another run completes concurrently. **Better approach:** `cmd_run` should return the run_id, or accept a pre-allocated `run_id` argument (the `--run-id` flag already exists). Wire `WizardState` to generate a slug-based run_id, pass it via `ns.run_id`, and record it directly.

### History doesn't update status after run completes

`HistoryStore.append` records `status: "started"`. There's no code path that updates it to `succeeded` or `failed` when `cmd_run` returns. **Fix:** in `runner.py:_do_run`, after `cmd_run` returns, call `HistoryStore().update_status(run_id, "succeeded" if rc == 0 else "failed")`.

### `tasting watch` requires `tasting serve` to be running

If the service is down, `watch/app.py` silently shows empty tables. Add a startup check: attempt `GET /v1/health` before mounting; if it fails, print `Service not running — start with: tasting ui` and exit.

### `wizard/steps/tools_mcp.py` — MCP probe skip on import failure

If `tasting.harness.engines.mcp_stdio` or `mcp_http` are not importable (missing `agent-sdk` extra), `_probe_mcp` will raise an `ImportError` that surfaces as an unhandled exception rather than a wizard-friendly error. **Fix:** wrap the import in try/except and skip the probe with a warning if the engine module is missing.

### `tasting watch` `DataTable.update_cell` API

Textual's `DataTable.update_cell(row_key, column_key, value)` signature varies by Textual version. The current code calls `active.update_cell(rid, "Run ID", ...)` which may fail on older Textual with a `KeyError`. **Fix:** use `get_row(rid)` + `update_row` or just clear and re-add rows.

### `cells/<bench>/_user/` not gitignored

Wizard-generated cells land in `cells/<bench>/_user/`. These are personal/ephemeral cells that shouldn't be committed. Add to `.gitignore`:
```
cells/*/	_user/
```

---

## How to test end-to-end

```bash
# Install interactive extras
pip install -e '.[interactive,service]'

# Run the wizard (interactive)
tasting new

# Non-interactive (CI-friendly)
tasting new --bench bird-interact --mode retrieval-only \
  --slice "selected_database=solar_panel" --mcp-preset grep \
  --prompt bird_interact_agentic --slug smoke-grep --limit 3 --dry-run

# Expected: file at cells/bird-interact/_user/smoke-grep.yaml
# Validate it
tasting validate bird-interact/_user/smoke-grep

# Check history
tasting history

# Open web UI
tasting ui

# Run tests
pytest tests/test_wizard_profile.py tests/test_wizard_no_engine_imports.py -v
```

---

## Score-determinism gate

To prove the wizard is a YAML generator and not a parallel scoring path, diff `verdicts.jsonl` from a wizard-generated cell against an equivalent hand-written canonical cell over the same slice:

```bash
# Run canonical cell
tasting run --cell bird-interact/grep-retrieval-only \
  --slice "selected_database=solar_panel" --limit 5
cp runs/<run_a>/verdicts.jsonl /tmp/canonical.jsonl

# Generate equivalent cell via wizard (non-interactive)
tasting new --bench bird-interact --mode retrieval-only \
  --slice "selected_database=solar_panel" --mcp-preset grep \
  --prompt bird_interact_agentic --slug parity-test --limit 5
tasting run --cell bird-interact/_user/parity-test \
  --slice "selected_database=solar_panel" --limit 5
cp runs/<run_b>/verdicts.jsonl /tmp/wizard.jsonl

# Must be byte-identical (ignoring run_id / timestamps)
python3 -c "
import json
a = [json.loads(l) for l in open('/tmp/canonical.jsonl')]
b = [json.loads(l) for l in open('/tmp/wizard.jsonl')]
fields = ['task_id', 'exec_accuracy', 'recall', 'mrr']
for ra, rb in zip(a, b):
    for f in fields:
        assert ra.get(f) == rb.get(f), f'{f}: {ra.get(f)} != {rb.get(f)}'
print('parity ok')
"
```
