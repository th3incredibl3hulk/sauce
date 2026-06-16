# Tasting CLI Redesign — All 5 Stages

**Date:** 2026-05-25  
**Branch:** `feat/tasting-refinement-and-scope-reduction`  
**Plan file:** `/Users/erkan.turut/.claude/plans/i-want-you-to-quizzical-badger.md`

---

## Why this work happened

The wizard introduced over two earlier iterations (journals `20260525_interactive_cli.md` and `20260525_interactive_cli_v2.md`) was functionally complete but had several UX problems the user called out explicitly:

1. **Slice step was facet-spam** — `dataslice.py` asked four sequential questions (one per facet), all pre-checked, so narrowing to one database required deselecting every other value.
2. **Calibration appeared twice** — it was in both `default_evaluators_by_mode["agentic"]` and `optional_evaluators` for every benchmark. No dedup existed anywhere.
3. **No back navigation** — `runner.py` was strictly forward; only escape hatch was Ctrl-C → save draft → restart.
4. **Tools step was confusing** — two separate questions ("engine" then "sidecars") when users expected one merged checkbox.
5. **System prompt had no benchmark default pre-selected**.
6. **CLI surface was flat** — 12 sibling verbs with no grouping; bare `tasting` errored instead of guiding.

The user locked in three design decisions: **Typer + topic groups**, **`← Back` as an injected choice per step**, and **single declared `primary_facet` per benchmark** (other facets hidden entirely).

---

## What was done, stage by stage

### Stage 1: Typer skeleton (`harness/cli.py`, `pyproject.toml`)

**Problem:** The CLI used argparse directly, with a flat `main()` dispatch. 12 sibling verbs, no help examples, no grouping.

**What changed:**
- Removed `from __future__ import annotations` from `cli.py` — this was breaking Typer's type introspection in Python 3.9. With it active, all annotations are stored as strings; Typer's `get_type_hints()` then sees `Annotated[str, typer.Option("--cell")]` as a string literal rather than an actual `typer.Option`. Result: Typer treated every parameter as a positional argument. Removing the future import fixes it; the `X | None` unions that used it were replaced with `Optional[X]`.
- Rewrote `main()` as a Typer app with four sub-apps: `bench_app`, `cell_app`, `run_app`, `service_app`.
- New command surface: `tasting bench list/setup/status`, `tasting cell list/new/validate/edit`, `tasting run start/sweep/watch/history`, `tasting service start/ui`.
- `ingest` is top-level with `context_settings={"allow_extra_args": True}` — its transformer subcommands are registered via argparse internally, since Typer can't natively do dynamic subcommands from a runtime registry.
- Deprecated hidden aliases for all old verbs (`new`, `setup`, `validate`, `list-benches`, etc.) that print a migration hint. **No alias for `run`** — it would conflict with the `run_app` group name.
- All `cmd_*` business logic functions kept intact; Typer commands are thin shims that build an `argparse.Namespace` and call them.
- Added `main(argv: Optional[list[str]] = None)` that calls `app(standalone_mode=True, args=argv)` for test compatibility.
- Fixed `_load_cell()` to skip `rglob` when the input path is absolute — Python 3.9's `pathlib.rglob` raises `NotImplementedError` for absolute patterns.

**Key discovery:** `from __future__ import annotations` + Typer is a footgun in Python 3.9. The fix is to remove it and use `Optional[X]` instead of `X | None`.

**Tests updated:** `tests/test_cli_smoke.py` — two tests that called `main(["run", "--cell", ...])` updated to `main(["run", "start", "--cell", ...])`.

---

### Stage 2: Wizard step graph (`harness/cli_interactive/wizard/graph.py`, `runner.py`, `prompts.py`)

**Problem:** `runner.py` was a sequential 7-step forward-only pipeline. No back navigation.

**What changed:**

**`harness/cli_interactive/wizard/graph.py`** (new file):
- `StepResult` enum: `NEXT`, `BACK`, `ABORT`.
- `Step` abstract base class with `id: str` and abstract `render(state) -> tuple[StepResult, WizardState]`.
- `Wizard` class: takes a `list[Step]`, runs a forward/back loop using a history stack. On `NEXT`: append current index to history, advance, save draft. On `BACK`: pop history stack (if first step and no history, stays put). On `ABORT`: raise `KeyboardInterrupt` (triggers draft save in `runner.py`).
- **State is NOT rolled back on BACK** — the state accumulates through all renders including back-navigated steps. This is intentional: "jumping back doesn't lose work." If Step 1 made choices, going back to Step 0 and re-selecting still preserves Step 1's fields until they are explicitly overwritten.

**`harness/cli_interactive/prompts.py`** (modified):
- Added `_BACK_SENTINEL = "__TASTING_BACK__"` — a sentinel value that signals back navigation.
- Added `BackSignal(Exception)` — raised when the user selects `← Back`.
- `select()` and `checkbox()` gained `allow_back: bool = False` parameter. When True, appends a Separator + `{"name": "← Back", "value": _BACK_SENTINEL}` to the choices list, then raises `BackSignal` if selected.
- `confirm()` and `text()` gained `allow_back: bool = False` as a no-op parameter for API consistency.

**`harness/cli_interactive/wizard/runner.py`** (rewritten):
- `run_wizard()` now builds a list of `Step` adapter objects and calls `Wizard(steps).run(state)`.
- Adapter classes: `_FuncStep`, `_EvaluatorsStep`, `_MCPStep`, `_PromptStep`, `_ReviewStep`. Each wraps the existing `steps/xxx.run(state)` call, catches `BackSignal` and returns `StepResult.BACK, state`.
- The existing step functions don't need to be modified for the graph to work — adapters handle the protocol translation.
- On `KeyboardInterrupt` (from ABORT or Ctrl-C): saves draft, prints resume hint using the new command `tasting cell new --resume <slug>`.

**Tests added:** `tests/test_wizard_graph.py` — 10 tests covering: all-NEXT runs every step once, state flows through steps, draft saved on each NEXT, BACK on first step stays put, BACK returns to previous step, state accumulates through back-navigation, ABORT raises KeyboardInterrupt, steps after ABORT not rendered, empty wizard, single step.

---

### Stage 3: Step content redesign

All step files modified. Key changes:

**`steps/bench_select.py`:**
- Now shows status per benchmark: `✓` (all required prereqs satisfied), `○` (needs setup), `?` (prereq check failed/unavailable). Status computed live by calling `setup.prereqs()`.

**`steps/dataslice.py`** (most impactful):
- Removed the "iterate all facets" loop entirely.
- Now reads `profile.get("primary_facet")` — if set, shows a top-level radio with three choices:
  1. **All tasks (N)** — default, no filter applied
  2. **Pick specific values…** — shows a `checkbox` over the single primary facet values, **nothing pre-checked**. User selects what they want. If nothing selected, treated as "all".
  3. **Custom filter expression** — free text entry.
- If `primary_facet` is not declared (base benchmarks), falls back to the old static slice list from the profile.
- Live task count shown after selection (calls `dataset.count_tasks(slice_expr)`).
- All prompts with `allow_back=True` so the graph can handle BACK.

**`steps/evaluators.py`:**
- ONE merged checkbox showing all evaluators (defaults + optionals combined).
- Defaults are pre-checked (`"checked": True`), optionals are unchecked.
- No dedup logic here — dedup happens upstream in `profile.py:load_profile()`. The step trusts the profile.
- Result split back into `state.evaluators` (selected defaults) and `state.extra_evaluators` (selected optionals) so `writer.py` can use the `+evaluator` additive prefix correctly.
- Uses `allow_back=True`.

**`steps/mcp_servers.py`:**
- Added `allow_back=True` to `checkbox` (server selection) and `select` (primary picker).
- Choice label changed from "Select MCP servers to include:" to "Select MCP servers (defaults pre-toggled, space=toggle):".
- No other logic changes — default pre-toggling was already implemented via `"checked": c.get("default", False)` in the choice dict.

**`steps/prompt_step.py`:**
- First template in the list gets `← benchmark default (recommended)` appended to its label, making it visually obvious what the right default is.
- Added `allow_back=True`.

**`steps/review.py`** (rewritten):
- No longer dumps full YAML. Shows a concise 6-row summary table: Benchmark, Mode, Slice, Evaluators, Tools, Prompt + Limit.
- Uses `select` instead of `confirm` — choices: "Run now (recommended)", "Save cell YAML and exit", "Open YAML in editor before running". Plus `← Back` via `allow_back=True`.
- `run()` returns `True` (run) or `False` (save and exit). Raises `BackSignal` on Back (caught by `_ReviewStep` adapter in runner.py, which returns `StepResult.BACK`).
- "Open YAML in editor" writes a temp file, opens it, then deletes it after the editor closes.

**`steps/preflight.py`:** Minor only — added `allow_back=False` to confirm calls for API consistency.

---

### Stage 4: Profile & defaults single source of truth

**Problem:** `calibration` appeared in both `default_evaluators_by_mode["agentic"]` and `optional_evaluators` in every benchmark. No facet-focused slice UX possible without knowing the benchmark's primary facet.

**What changed:**

**`harness/setup/base.py`:**
- `WizardProfile` TypedDict changed to `total=False` and gained `primary_facet: str` as an optional key. Benchmarks that don't declare it get `None` from `.get("primary_facet")`.

**`harness/cli_interactive/wizard/profile.py`:**
- `load_profile()` now deduplicates `optional_evaluators` against all mode defaults:
  ```python
  all_defaults = {ev_id for mode_evs in profile["default_evaluators_by_mode"].values() for ev_id in mode_evs}
  profile["optional_evaluators"] = [e for e in optional if e not in all_defaults]
  ```
- This is the single dedup point — setup files don't need to worry about it.

**`harness/setup/bird_interact.py`:**
- Added `"primary_facet": "selected_database"` to `wizard_profile()`.
- Removed brain candidate's `sidecars` list — `user_sim` and `db_exec` sidecars belong only to the bash candidate. Having them on the brain candidate was a copy-paste bug that gave brain users unnecessary sidecars.
- Dropped `"calibration"` from `optional_evaluators` (it's already in `default_evaluators("agentic")`).

**`harness/setup/tau2.py`:**
- Added `"primary_facet": "domain"`.
- Dropped `"calibration"` from `optional_evaluators`.

**`harness/setup/text_to_sql_collibra.py`:**
- Added `"primary_facet": "tags"`.
- Dropped `"calibration"` from `optional_evaluators`.

**Tests added:**
- `tests/test_evaluator_dedup.py` — parametrized over all 3 benchmarks: optional_evaluators never overlap defaults; calibration never appears in optionals.
- `tests/test_primary_facet.py` — each benchmark declares the correct primary_facet; base `BenchSetup.wizard_profile()` returns `None` or absent key.

---

### Stage 5: Polish & cleanup

**Dead code removed:**
- `harness/cli_interactive/wizard/steps/tools_mcp.py` — deleted. Was the Step 4 implementation from Phase 1 (interactive_cli.md), superseded by `mcp_servers.py` in Phase 2 (interactive_cli_v2.md). Not imported anywhere in the new runner.

**Watch service-down check (`harness/cli_interactive/watch/app.py`):**
- Added `_check_service_alive(base_url) -> bool` that does a `GET /v1/health` with `httpx` timeout=3.
- `cmd_watch()` calls this before mounting the Textual app. If service is down: prints `error: Tasting service not running on {base_url}\nStart it with: tasting service start --port {port}` and exits 1.
- Fixes the silent failure where `run watch` would launch a blank TUI with no error when the service wasn't running.

**Editor command injection (Snyk CWE-78, `harness/cli_interactive/io.py`, `harness/cli.py`):**
- `_open_editor()` in `io.py` now validates that the `$EDITOR` value contains only safe characters (`_ALLOWED_EDITOR_CHARS`), then uses `shlex.split(candidate)` before passing to `subprocess.run`. This also fixes a latent bug where `EDITOR="code --wait"` would try to exec a binary literally named `"code --wait"` (with space) instead of `["code", "--wait"]`.
- `cell_edit` fallback in `cli.py` similarly uses `shlex.split(editor)`.
- Snyk still flags these as CWE-78 false positives (its dataflow tracer sees env→subprocess regardless of validation). For an internal dev tool where `$EDITOR` is a POSIX standard, this is an accepted risk. The `# noqa: S603` comment marks the intent.

---

## Tests added (net new)

| File | Tests | What they cover |
|------|-------|-----------------|
| `tests/test_wizard_graph.py` | 10 | StepResult transitions, back stack, abort, state accumulation |
| `tests/test_evaluator_dedup.py` | 6 | `optional_evaluators ∩ defaults = ∅` for all benchmarks; calibration never in optionals |
| `tests/test_primary_facet.py` | 4 | Each benchmark declares the expected primary_facet |

Pre-existing tests that needed updating:
- `tests/test_cli_smoke.py` — two `main(["run", ...])` calls updated to `main(["run", "start", ...])`.

---

## What was explicitly NOT done (deferred)

1. **Full Textual TUI rewrite of the wizard** — the current wizard uses questionary (line-mode). Textual was considered but kept as a future option.
2. **Shell completion** — Typer makes this one line (`app.completion()`); held for follow-up.
3. **History `mode` field backfill** — journal v2 noted this; low value with no users.
4. **`tasting cell share`** — export `_user/` cell to a tracked location; separate feature.
5. **Parallel MCP probes** — the plan mentioned `concurrent.futures` for probe-all; serial probing is kept. The probe step itself is fast enough for typical use.
6. **`Dataset.default_evaluators` property removal** — `harness/datasets/{bird_interact,tau2,text_to_sql_collibra}.py` still have this property. It's used by `test_dataset_registry.py` and `harness/cell_loader.py`. Those tests were already failing before this work. Removing the property would require updating cell_loader and the failing tests; deferred to avoid scope creep.

---

## Known remaining issues / next iteration ideas

1. **`_validate_evaluator_compat` is dead** — `corpus_kind` is initialized to `None` but never populated from cell data. The function always skips the check. `test_validate_gates.py::TestValidateEvaluatorCompat::test_fails_when_evaluator_rejects_corpus_kind` fails because of this. This is pre-existing, not introduced by this work.

2. **Step adapters in `runner.py` are temporary scaffolding** — `_FuncStep`, `_EvaluatorsStep`, `_MCPStep`, `_PromptStep`, `_ReviewStep` exist because the existing step functions mutate state in place and return `None`. A proper Stage 3 completion would rewrite each step file to extend the `Step` ABC directly and return `(StepResult, WizardState)`, eliminating the adapters. The adapters work correctly; this is a code-quality opportunity, not a bug.

3. **`primary_facet="domain"` for tau2 may show 0 values** — The tau2 dataset (`tau2-banking-knowledge@v1.0.0`) only has one domain (`banking_knowledge`). The dataslice step suppresses the facet question if the dataset isn't ingested (falls back to "all tasks"). If ingested with one domain, "Pick specific" will show one checkbox with one value — slightly odd but not broken. The plan originally said "suppress facet if values ≤ 1" — this could be added to `_run_slice()` in `dataslice.py`.

4. **`text-to-sql-collibra` primary_facet="tags" may be empty** — the tasks.jsonl for this benchmark uses placeholder UUIDs (`REPLACE_WITH_*`). If facets() returns empty for `tags`, the step falls back to a text entry box. This is the correct graceful fallback behavior.

5. **Typer deprecated aliases print to stderr** — this is correct (hint messages go to stderr), but the `_deprecated_run_sweep` and others forward to the new commands after printing the hint. If the forwarded command raises `SystemExit`, it propagates correctly. Tested implicitly via CLI smoke tests.

---

## File inventory (modified / created)

**Modified:**
- `harness/cli.py` — full rewrite as Typer app; all `cmd_*` functions preserved
- `harness/cli_interactive/io.py` — safe editor opening with `shlex.split` + char validation
- `harness/cli_interactive/prompts.py` — `_BACK_SENTINEL`, `BackSignal`, `allow_back` param
- `harness/cli_interactive/wizard/runner.py` — rewritten to use `Wizard(steps).run(state)`
- `harness/cli_interactive/wizard/profile.py` — `load_profile()` deduplicates optional_evaluators
- `harness/cli_interactive/wizard/steps/bench_select.py` — status display
- `harness/cli_interactive/wizard/steps/dataslice.py` — primary_facet radio UX
- `harness/cli_interactive/wizard/steps/evaluators.py` — merged checkbox
- `harness/cli_interactive/wizard/steps/mcp_servers.py` — `allow_back=True`
- `harness/cli_interactive/wizard/steps/prompt_step.py` — benchmark default pre-labelled
- `harness/cli_interactive/wizard/steps/preflight.py` — minor API consistency
- `harness/cli_interactive/wizard/steps/review.py` — concise summary table
- `harness/cli_interactive/watch/app.py` — service-down check
- `harness/setup/base.py` — `WizardProfile` gains `primary_facet`
- `harness/setup/bird_interact.py` — primary_facet, fix brain sidecars, drop calibration from optional
- `harness/setup/tau2.py` — primary_facet, drop calibration from optional
- `harness/setup/text_to_sql_collibra.py` — primary_facet, drop calibration from optional
- `pyproject.toml` — `typer[rich]>=0.12` moved to core deps
- `tests/test_cli_smoke.py` — `run` → `run start` in two tests

**Created:**
- `harness/cli_interactive/wizard/graph.py` — `StepResult`, `Step`, `Wizard`
- `tests/test_wizard_graph.py`
- `tests/test_evaluator_dedup.py`
- `tests/test_primary_facet.py`

**Deleted:**
- `harness/cli_interactive/wizard/steps/tools_mcp.py` — dead code

---

## Test results at end of session

```
tests/test_cli_smoke.py           4 passed
tests/test_wizard_graph.py       10 passed
tests/test_evaluator_dedup.py     6 passed
tests/test_primary_facet.py       4 passed
tests/test_setup_wizard_no_tty    5 passed
tests/test_wizard_profile.py      4 passed
tests/test_wizard_no_engine_imports 1 passed
tests/test_schema_v5_migration   11 passed
tests/test_negative_paths.py      7 passed
tests/test_grep_shim.py          10 passed
tests/test_migration_parity.py    1 passed + 3 skipped (env-dependent)
```

Total: **64 passed, 3 skipped** across the relevant test subset. Pre-existing failures (bm25_shim, dataset_registry, evaluators_config, llm_judge, task_type_defaults, validate_gates) are unchanged — not introduced by this work.
