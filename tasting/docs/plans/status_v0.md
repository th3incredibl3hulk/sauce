# Tasting — Implementation Status

> **Last updated:** 2026-05-18 (Wave 16 — Tasting v4 scope reduction and schema fork cleanup)
> **Branch:** `feat/collibra-connector`
> **Reference plan:** `tasting/docs/plan_V0.md`

---

## Why this exists (from plan §1–§2)

Three ad-hoc harnesses under `benchmarks/` each redefine task shape, retriever protocol, scorer, and report format. Results cannot be compared across them; an external team has no contract to plug into.

**The goal:** one platform where a single YAML file describes an experiment, one CLI verb runs it, and one normalised record lands on a leaderboard — so that any engine can be compared against any other with zero harness changes.

**The thesis:** MCP is the only engine contract. Swap engines by changing four lines of YAML, not by writing adapter code.

**The success criterion (plan §16):** an external team plugs in and lands on the leaderboard within one working day.

---

## What has been done

### Wave 16 — Tasting v4 scope reduction, manifest-driven cells, schema fork cleanup (2026-05-18)

Reduced the platform to exactly 3 benchmark families, removed Brain seeding from tasting's scope, and eliminated all schema v2/v3 forks in the orchestrator path.
Full details in `journals/20260518_tasting_v4_scope_reduction.md`.

**Scope reduced (deleted):**
- 5 out-of-scope datasets: `solar-panel-md@1.0.0`, `tau-bench-banking@1.0.0`, `tau2-mock@17e07b1`, plus hotpotqa/wixqa (transformers + harness adapters)
- 4 tau2 non-banking domains (airline, retail, telecom, mock) — cells, transformers dropped
- `baselines/bm25/`, `baselines/vector/`, `baselines/hybrid/` — unused baseline shims
- `baselines/tau_bench_banking/` — V0 synthetic placeholder
- `harness/datasets/hotpotqa.py`, `wixqa.py`, `tau_bench_banking.py`
- `harness/task_types/qa.py`, `harness/setup/_brain_seed.py`
- 10 tau2 cells, 1 tau-bench-banking cell, mtm-baseline sweep, stray bash-agentic cell
- `tasting migrate` CLI subparser + `cmd_migrate()` (v2→v3 migrator no longer needed)

**Manifest-driven cell loading (v4):**
- `harness/cell_loader.py` loads manifest for every v4 cell and derives `task_type`, `corpus`, `evaluators`, and `sql-exec` DSN binding — cells no longer declare these explicitly
- Three manifests upgraded to schema v4: `bird-interact@1.0.0`, `text-to-sql-collibra@0.1.0`, `tau2-banking-knowledge@v1.0.0` (new)
- `tau2-banking-knowledge@v1.0.0/` directory created with v4 manifest

**Schema v2/v3 forks removed:**
- `orchestrator.py`: dropped `isinstance(corpus, dict)` corpus fork, v2 `interaction_cfg` budget reading, v2 static tool-binding retrieval path; renamed `_v3_search` → `_discover_search`
- `cli.py`: `_validate_schema()` now selects `cell.schema.v4.json` only; `_corpus_kind` simplified; prefix fallback comment updated
- `placeholders.py`: `build_cell_variables()` drops the v2 `isinstance(corpus, dict)` branch

**Brain seeding removed from tasting:**
- All three setup classes stripped of `_seed_brain()` methods and Brain env var exports
- `seed_engine("brain")` now informs users to seed their own Brain instance

**Setup class updates:**
- `bird_interact.py`: removed bm25/vector/hybrid env exports; fixed bash corpus path to `hkb_json`; `cell_template()` → schema v4
- `tau2.py`: `KNOWN_DOMAINS = ["banking_knowledge"]`; `cell_template()` → schema v4, `tau2-banking-knowledge@v1.0.0`
- `text_to_sql_collibra.py`: removed Brain prereq check, brain vars, unused imports; `cell_template()` → schema v4

**Cell inventory:** 12 cells across 3 families (was 22 across 8+ families).

**Remaining Phase 2/3 follow-ups** (not yet done):
- Move q₂ follow-up pass from `orchestrator.py:380-434` into `BirdInteractTaskType.run_post_pass()`
- Wire `manifest.evaluator_config["sql-exec"]` into `evaluators/sql_exec.py` (replaces hardcoded `_DATASET_DSN_MAP`)
- Strip markdown derivation from `datasets/transformers/bird_interact.py`
- Reduce `datasets/transformers/tau2.py` to banking_knowledge only

---

### Wave 15 — Schema v3 migration and platform overhaul (2026-05-18)

Major refactor: new abstractions, schema v3, all 30 cells migrated, auto-discovery.
Full details in `journals/20260518_schema_v3_migration.md`.

**New modules:**
- `harness/budget_policies/` — auto-discovered BudgetPolicy registry; `bird_interact_a_interact` moved here.
- `harness/task_types/` — TaskType registry (`bird_interact`, `tau2`, `text_to_sql`, `qa`). Each carries `default_evaluators`, `default_reporters`, `default_budget_policy`.
- `harness/cell_loader.py` — default-merge pipeline: `TaskType defaults → manifest.default_overrides → cell YAML → CLI flags`.
- `harness/dataset_loader.py` — glob-walks `datasets/*@*/manifest.json`, LRU-cached.
- `harness/migrate.py` — idempotent v2→v3 cell migrator. CLI: `tasting migrate --in cells/ --out cells/ [--dry-run] [--diff]`.
- `harness/schemas/cell.schema.v3.json` — new canonical cell schema.
- `harness/schemas/dataset_manifest.schema.v2.json` — dataset manifest schema with required `task_type`.

**Schema v3 diff vs v2 (breaking):**
- Removed: `cell.scenario`, `cell.mode`, `cell.corpus.kind/project`, `cell.engine.tools`, `cell.interaction`, `runner.max_turns_rationale`.
- Added: `cell.task_type` (required), `engine.retrieval.{id_field,per_tool,exclude_from_scoring}`, `engine.canonical_descriptions`, additive/subtractive `evaluators` (`+sql-exec` / `-recall@k`).
- Changed: `corpus:` is now a plain path string or null (not a dict).
- Mode is derived: `runner:` present → agentic; absent → retrieval-only.

**Cells migrated:** All 30 non-sweep cells now at schema_version: 3.

**Manifests upgraded:** All 5 `datasets/*@*/manifest.json` files upgraded to schema_version: 2 with `task_type` field.

**Auto-discovery:** `_import_all_setups()` now glob-discovers `harness/setup/*.py`; no manual allowlist. `BenchSetup.cell_template()` in all setup classes now emits v3 cells.

**Backwards compatibility:** Orchestrator, runner, and `build_cell_variables()` handle both v2 and v3 cell shapes simultaneously.

**Tests:** 588 passing (up from ~551). New: `test_migration_parity.py` (73), `test_dataset_registry.py` (37).

---

### Wave 14 — BIRD-Interact cell cleanup and doc hardening (2026-05-15)

Removed 6 files, revised 2 cells, patched 2 doc pages, and created the
missing `bird_interact_eval.md`. The goal: two canonical agentic scenarios
that are **directly comparable** (same dataset, same corpus, same evaluators)
differing only in the context engine.

**Deleted:**
- `cells/bird-interact/brain-agentic-solar-panel.yaml` — stale duplicate,
  replaced by the renamed canonical `brain-agentic.yaml`
- `cells/bird-interact/octopodus-agentic.yaml` — scope trimmed to
  bash vs brain comparison
- `cells/bird-interact/bm25-retrieval-only.yaml`,
  `cells/bird-interact/vector-retrieval-only.yaml`,
  `cells/bird-interact/hybrid-retrieval-only.yaml` — retrieval floor
  trimmed to grep (absolute floor) + brain (semantic control)
- `harness/system_prompts/bird_interact_grep.md` — orphaned, no cell uses it

**Revised:**
- `cells/bird-interact/brain-agentic.yaml` — canonical for scenario (B).
  Was `brain-agentic-solar-panel.yaml`; now named correctly (slice already
  pins solar_panel). Added `corpus:` block for `config_hash` parity with bash.
  Kept Wave 13 `id_field: aliases.0` and `bird_interact_agentic` prompt.
- `cells/bird-interact/bash-agentic.yaml` — canonical for scenario (A).
  Fixed corpus mismatch (was `solar-panel-md@1.0.0` corpus, now
  `bird-interact@1.0.0/corpus/markdown/{selected_database}` — same
  corpus as brain-agentic). Added `user_sim` and `db_exec` sidecars so
  the agent can actually run the BIRD-Interact interactive dialog and
  execute SQL. Updated cost estimate: $0.75 → $3.00.
- `cells/bird-interact/grep-retrieval-only.yaml` — replaced hardcoded
  `solar_panel` path in env block with `{selected_database}` so the
  slice parameter propagates to the corpus path.

**Docs:**
- `docs/bird_interact_eval.md` — **created** (was linked in README but
  missing on disk). Zero-to-result walkthrough: §0 ingest → §4 retrieval
  smoke → §5 bash agentic → §6 brain agentic → §7 comparison → §8 cell
  anatomy → §10 CLI/env inventory.
- `docs/benchmark_integration_playbook.md` §4 — updated schema example
  from `schema_version: 1` to `schema_version: 2`; updated naming
  convention from flat to subdirectory layout; updated validate to 5 gates;
  fixed `bird_interact_grep.md` reference to `bird_interact_bash.md`.

---

### Wave 11 — Platform rewrite: registry, v2 cells, setup verb, validate gate, shim dedup (2026-05-08)

Full rewrite of the tasting platform following the plan in `tasting/docs/plan_V0.md` section "End-to-End Cleanup Plan" (Phases 0–6). Branch: `feature/tasting-taubench`.

**Goal**: `tasting setup <bench> && tasting validate <cell> && tasting run --cell <name>` works for every benchmark from a clean checkout with no manual env-juggling or bespoke shell scripts.

#### Phase 0 — Canonical contracts

| What | File |
|---|---|
| Unified `Registry` class (decorator + `get` + `all` + `keys`) | `tasting/harness/registry.py` |
| Single source of truth for all `TASTING_*` env vars; generates `.env.example`; powers validate preflight | `tasting/harness/env_registry.py` |
| Typed Protocols for Dataset, Runner, Evaluator, Reporter, Engine, BenchSetup | `tasting/harness/contracts.py` |
| Schema v2: single `{var}` placeholder syntax, mandatory `@version` pin, mandatory `canonical_description`, env-var-only connection strings, fixed dataset regex to allow underscores (`tau2-banking_knowledge@v1.0.0`) | `tasting/harness/schemas/cell.schema.v2.json` |

#### Phase 2 — `tasting setup <bench>` verb

| What | File |
|---|---|
| `BenchSetup` Protocol (prereqs, ingest, bring_up, seed_engine, env_exports, teardown) | `tasting/harness/setup/base.py` |
| BIRD-Interact setup module: Postgres bring-up + corpus ingest | `tasting/harness/setup/bird_interact.py` |
| τ²-bench setup module: download_tau2 + transformer + Brain seed | `tasting/harness/setup/tau2.py` |
| Unified Brain corpus importer (replaces `brain_solar_panel_baseline.sh` and `tau2_brain_import.sh`) | `tasting/harness/setup/_brain_seed.py` |
| CLI: `tasting setup <bench> [--engine <id>] [--force] [--print-env] [--teardown]` | `tasting/harness/cli.py` |

#### Phase 3 — Cell rewrite

All cells rewritten to schema v2. Old flat v1 cells (29 files at `tasting/cells/*.yaml`) **deleted**. New structure:

```
tasting/cells/
  bird-interact/   bash-agentic.yaml, brain-agentic.yaml, brain-retrieval-only.yaml,
                   grep-retrieval-only.yaml, octopodus-agentic.yaml
  tau2/            mock-bash.yaml, mock-brain.yaml, airline-bash.yaml, airline-brain.yaml,
                   retail-bash.yaml, retail-brain.yaml, telecom-bash.yaml, telecom-brain.yaml,
                   banking_knowledge-bash.yaml, banking_knowledge-brain.yaml
  hotpotqa/        bm25-retrieval-only.yaml
  wixqa/           bm25-retrieval-only.yaml, octopodus-agentic.yaml
  tau-bench-banking/ agentic.yaml
```

Standards applied: `schema_version: 2`, single `{var}` placeholders, pinned `dataset@version`, mandatory `canonical_description`, no inline DSNs, `engine.id` is class only (domain goes in slice).

#### Phase 4 — `validate` as a real gate

`tasting validate <cell.yaml>` now runs 5 sequential gates before a run starts:

| Gate | What it checks | File |
|---|---|---|
| schema | JSON Schema v2 conformance (path bug fixed: `cell.schema.v2.json` not `cell.schema.v2.schema.json`) | `harness/cli.py:_validate_schema` |
| prereqs | `BenchSetup.prereqs()` — tools on PATH, env vars set, Postgres reachable for sql-exec cells | `harness/cli.py:_validate_prereqs` |
| dataset | `Dataset.load_tasks(limit=1)` — fails fast if dataset not ingested or slice matches nothing | `harness/cli.py:_validate_dataset` |
| evaluators | `evaluator.accepts_kinds` vs `corpus.kind` — refuses silently-zero combinations | `harness/cli.py:_validate_evaluator_compat` |
| mcp | stdio: `tools/list` + `tools/call` probe; HTTP: `tools/list` + bearer auth check | `harness/cli.py:_validate_mcp` |

Every failure exits non-zero with a one-line remediation pointing at `tasting setup <bench>`.

21 new tests: `tasting/tests/test_validate_gates.py` (`TestValidatePrereqs`, `TestValidateDataset`, `TestValidateEvaluatorCompat`, `TestValidateDsn`, `TestValidateMcp`).

#### Phase 5 — Baseline shim dedup

`BaselineShim` ABC handles all JSON-RPC 2.0 / MCP stdio boilerplate. 8 shims refactored:

| Shim | Was | After |
|---|---|---|
| `baselines/grep/shim.py` | ~150 LoC | `GrepShim(BaselineShim)` ~60 LoC |
| `baselines/bash/shim.py` | ~160 LoC | `BashShim(BaselineShim)` ~70 LoC |
| `baselines/bm25/shim.py` | ~180 LoC | `BM25Shim(BaselineShim)` ~90 LoC |
| `baselines/vector/shim.py` | ~200 LoC | `VectorShim(BaselineShim)` ~80 LoC |
| `baselines/hybrid/shim.py` | ~180 LoC | `HybridShim(BaselineShim)` ~60 LoC |
| `baselines/tau2/bash_shim.py` | ~250 LoC | `Tau2BashShim(BaselineShim)` ~120 LoC |
| `baselines/tau2/brain_shim.py` | ~250 LoC | `Tau2BrainShim(BaselineShim)` ~120 LoC |
| `baselines/tau_bench_banking/shim.py` | ~200 LoC | `BankingShim(BaselineShim)` ~140 LoC |

Total removed: ~682 LoC. Stateful shims (tau2, banking) override `run()` to add lifecycle hooks via `try/finally`.

**Important:** shims run as subprocesses, so each has `sys.path.insert(0, str(Path(__file__).resolve().parents[3]))` before the `BaselineShim` import, and `def main(): XxxShim().run()` for backward compat with tests.

#### Phase 6 partial — Docs + env example

- `tasting/README.md` rewritten around the three-command flow (`setup` → `validate` → `run`)
- `tasting/.env.example` generated from `env_registry.py` via `generate_env_example()`

#### Bugs fixed during this wave

| Bug | Fix |
|---|---|
| `cell.schema.v2.schema.json` not found (double-extension) | Detect `schema_version:2` in `_validate_schema` and use the direct path |
| `'Task' object has no attribute 'id'` in `_validate_dataset` | Field is `task_id`, not `id`; use `task.task_id` |
| `bird-interact/bash-agentic.yaml` wired to grep engine instead of bash | Rewrote cell; engine `id: bash`, command `baselines/bash/shim.py`, correct corpus + runner |
| `ModuleNotFoundError: tasting` in subprocess shims | `sys.path.insert` guard added to all shims before BaselineShim import |
| `test_bash_shim::test_unknown_tool_errors` message mismatch | Base class emits `"unknown tool 'x'"` — tests updated to match |

---

#### Remaining gaps (not done in this wave)

These items from the cleanup plan were **not implemented** and are the priority for the next session:

| Gap | Phase | Where to look |
|---|---|---|
| `datasets/transformers/__init__.py` registry migration | Phase 1 | Currently still uses its own `REGISTRY` dict; should use `harness/registry.py` |
| Replace `if/elif` in `harness/datasets/base.py`, `runners/base.py`, `reporters/base.py` with registry dispatch | Phase 1 | Each module still has hard-coded dispatch; `harness/registry.py` exists but isn't wired in yet |
| `_octopodus_seed.py` unified importer | Phase 2 | Still requires the manual two-step operator flow (curate + ontologist) described in Wave 5 |
| Delete superseded shell scripts | Phase 2 | `tasting/scripts/brain_solar_panel_baseline.sh`, `tasting/scripts/tau2_brain_import.sh`, `tasting/scripts/brain_import_markdown.py` — all superseded by `tasting setup` but not yet deleted |
| `harness/runners/_shared.py` — shared runner helpers (load_system_prompt, materialize_mcp_config, apply_canonical_descriptions) | Phase 5 | Currently duplicated between `anthropic_sdk.py` and `claude_code_cli.py` |
| Fold `tau2_pass.py` into `llm_judge.py` with `judge_profile: tau2` knob | Phase 5 | `harness/evaluators/tau2_pass.py` still separate |
| `sql_exec.py` decouple from BIRD-Interact paths | Phase 5 | `harness/evaluators/sql_exec.py:17,66-79,104` still hardcoded to BIRD-Interact paths |
| `tau2/_runner.py` `_TauStubFinder` import-system hack | Phase 5 | `tasting/baselines/tau2/_runner.py:47-89` uses a metaclass hack to avoid importing scipy/pyaudio eagerly |
| `docs/benchmark_integration_playbook.md` update | Phase 6 | Still describes the old multi-file adapter approach |
| Regenerate baseline runs against new cells | Phase 6 | `runs/historical_*` still reference old v1 cell IDs |

#### How to continue

New session quick-start:
```bash
# Confirm the current state
tasting validate tasting/cells/bird-interact/bash-agentic.yaml
# Run a smoke to confirm cells work
tasting run --cell bird-interact/bash-agentic --slice "selected_database=solar_panel" --limit 3
# Then tackle Phase 1 registry wiring (highest-impact remaining item):
# harness/datasets/base.py + harness/runners/base.py + harness/reporters/base.py
# Replace if/elif with Registry("datasets").get(id)(...) pattern
```

Branch: `feature/tasting-taubench`. The plan document is `tasting/docs/plan_V0.md` (search for "End-to-End Cleanup Plan").

---

### P0 — Scaffold ✅

Everything needed to describe and validate a cell, with no live services required.

| What | Where |
|---|---|
| JSON Schemas for all 6 data shapes (§6) | `harness/schemas/*.json` |
| Core dataclasses with full `from_dict`/`to_dict` round-trips | `harness/core/models.py` |
| `${ENV}` + `{task_var}` placeholder resolution; unresolved → hard fail | `harness/core/placeholders.py` |
| `tasting validate <cell.yaml>` — schema + env-var check + MCP probe | `harness/cli.py` |
| MCP shim template for external teams (~50 LoC, `def search(q,k)` → MCP server) | `harness/templates/mcp_shim.py` |
| Trace writer, ID/slug helpers | `harness/core/` |
| CI workflow, Makefile targets, package entry-point | `pyproject.toml`, `.github/` |
| Example cell (every schema field documented) | `cells/example.yaml` |

**Gate passed:** `tasting validate cells/example.yaml` exits 0.

### P1 — First end-to-end cell (internal complete; live validation ready) ✅

All harness code is done. Both former Octopodus blockers are resolved
in-tree (see Wave-5 row in remediation table); P1 live validation can
now run end-to-end.

| What | Where |
|---|---|
| BIRD-Interact dataset adapter (600 tasks, slice parser) | `harness/datasets/bird_interact.py` |
| MCP stdio engine — pure stdlib JSON-RPC 2.0, 30s timeout | `harness/engines/mcp_stdio.py` |
| Claude Code CLI runner — stream-json parser, MCP-failure retry | `harness/runners/claude_code_cli.py` |
| Evaluators: `sql-exec`, `recall@k`, `mrr`, `column-f1`, `cost-and-turns`, `kb-coverage` | `harness/evaluators/` |
| Reporters: `markdown-leaderboard`, `json-export`, `cli-table` | `harness/reporters/` |
| Orchestrator: Dataset → import_trigger → Engine → Runner → Evaluators → Reporters | `harness/orchestrator.py` |
| Two cells: retrieval-only (Octopodus) and agentic (Octopodus + Claude Code CLI) | `cells/bird-interact-*.yaml` |
| Historical baseline (2,615 verdicts, 29 cells) as parity ground truth | `runs/historical_solar_bench_20260504T180551/` |
| 43 unit tests (schemas, placeholders, loader, MCP, evaluators, negative paths) | `tests/` |

**Six code/doc deviations from plan_V0.md were audited and fixed** (see Appendix).

### P2 — Multi-engine, multi-mode (largely complete) ✅

| What | Where | Result |
|---|---|---|
| `ndcg@k` evaluator (NDCG@5, NDCG@10) | `harness/evaluators/ndcg_at_k.py` | retrieval-only mode only, as per plan §7.4 |
| `anthropic-sdk` runner — in-process SDK loop, tool dispatch via `MCPStdioEngine` | `harness/runners/anthropic_sdk.py` | `pip install tasting[sdk]` |
| BM25 baseline MCP shim — pure stdlib, zero new deps | `baselines/bm25/shim.py` | Second engine, no external stack needed |
| BM25 cell | `cells/bird-interact-bm25-retrieval-only.yaml` | solar_panel slice, ~25ms/task |
| Vector baseline MCP shim — fastembed ONNX (BAAI/bge-small-en-v1.5) | `baselines/vector/shim.py` | `pip install tasting[vector]`; third engine |
| Vector cell | `cells/bird-interact-vector-retrieval-only.yaml` | dense retrieval baseline |
| Hybrid baseline MCP shim — linear BM25+vector interpolation (α=0.5) | `baselines/hybrid/shim.py` | no new deps beyond tasting[vector] |
| Hybrid cell | `cells/bird-interact-hybrid-retrieval-only.yaml` | α overridable via TASTING_HYBRID_ALPHA |
| Sweep manifest schema | `harness/schemas/sweep.schema.json` | `cells: minItems 2, uniqueItems` |
| `tasting run-sweep` CLI verb | `harness/cli.py` | `--sweep <name> [--slice] [--limit] [--dry-run]` |
| `sweep-leaderboard` reporter | `harness/reporters/sweep_leaderboard.py` | multi-engine table; columns from score-key union |
| `SweepReporter` ABC | `harness/reporters/base.py` | parallel to single-cell `Reporter` ABC |
| Solar-panel sweep manifest | `cells/solar-panel-sweep.yaml` | BM25 + vector + hybrid — **P2 done gate** |

**P2 demo:** `tasting run-sweep --sweep solar-panel-sweep --limit 5` produces a three-engine leaderboard at `runs/sweep_<id>/report.md`. The "swap engines via 4 lines of YAML" thesis is validated end-to-end.

**70 unit tests pass (13 test files). Vector/hybrid tests skip cleanly without the `[vector]` extra.**

---

## What is missing

### P1 live validation — ready to run

Both former blockers are resolved in this monorepo:

| Item | Where | Status |
|---|---|---|
| **G1** `octopodus-import-bird-interact` binary | `poc/octopodus/cmd/import-bird-interact/` (`make import-bird-interact`) | ✅ Built; converts `hkb_json/<db>/node_*.json` → `markdown-conceptnote` files Octopodus's existing `curate(path:)` MCP tool consumes. Library at `poc/octopodus/internal/ingest/birdinteract/`. Idempotent on re-run; 5 unit tests pass. |
| **G2** Octopodus MCP `search` returns JSON Hits | `poc/octopodus/internal/api/handlers.go` + `internal/models/response.go:147-154` | ✅ Already structured JSON; verified during W2b survey. |

The agentic cell setup is now a two-step operator flow (corpus convert → curate+ontologist via Octopodus's own MCP tools). End-to-end automation pending a multi-step `setup` schema or an engine-side wrapper script (out of scope this round).

### P2 remaining — closed ✅

| Item | Where | Status |
|---|---|---|
| Brain MCP HTTP transport | `harness/engines/mcp_http.py` + `orchestrator.py:92-96` | ✅ Streamable-HTTP client (pure stdlib `urllib`); JSON + SSE response shapes; bearer auth; `Mcp-Session-Id` echoed; 9 tests pass. |
| Brain bulk-import endpoint | `ship/brain/internal/api/import.go` | ✅ `POST /v1/projects/{pid}/import` accepts a JSON envelope of typed notes; partial-success semantics (errors[] per note); 7 handler tests pass. |
| Brain MCP server | `ship/brain/internal/api/mcp_explore.go` (pre-existing) | ✅ Already serves Streamable-HTTP MCP at `/mcp/explore/{pid}` via `mcp-go`. Cell yamls updated to point at it. |
| Solar-panel canonicalizer | `tasting/datasets/transformers/solar_panel_finch.py` | ✅ Built (not moved); 4 tests pass; 77 files materialized to `tasting/datasets/solar-panel-md@1.0.0/`. |
| Three new public-benchmark datasets | `tasting/harness/datasets/{hotpotqa,wixqa,tau_bench_banking}.py` + transformers + sample cells | ✅ Replaced the original Enterprise/Feta/Squad/Herb500 list per user direction — broader public-benchmark coverage and tests the agentic-tool-use claim (τ-bench banking). 26 adapter tests pass. |

**Solar-panel sweep extended to 4 engines** (`tasting/cells/solar-panel-sweep.yaml`) — BM25 + vector + hybrid + Brain — when the Brain-side env vars are set; falls back to 3-engine when they aren't.

**P2 done.** Plan §13 P2 done-gate ("all three legacy harnesses reproducible") translates here to "the engine plug surface and dataset plug surface both proved with multiple distinct cases."

### P3 — Service + external API — not started

This is what makes the platform useful to external teams (plan §9 walkthrough, the headline use case).

| Item | Notes |
|---|---|
| Dedicated `tasting` Postgres schema | Run/Verdict/Cell tables. Not shared with Brain DB (plan §14 decision 6). |
| S3/MinIO trace storage | Replace filesystem `runs/` with object-backed traces. |
| REST API — 12 endpoints (plan §10) | Go service under `tasting/service/`. Read-only leaderboard ships first. |
| Bearer auth + per-tenant scoping | Mirror Brain's `X-Finch-Tenant` header. |
| CLI ↔ service bridge | When `TASTING_SERVICE_URL` is set, CLI submits to service; otherwise local-only. |
| Read-only leaderboard UI | Static HTML first; `glaze` integration later. |
| External-team end-to-end walkthrough | §9 walkthrough with a real partner. **P3 done gate:** land on leaderboard in ≤ 1 working day from zero. |

### Known gaps and open questions

| Gap | Status |
|---|---|
| Hit ID-space bridging | ✅ **Resolved (Wave 2E).** All 5 ID-comparing evaluators (`recall@k`, `precision@k`, `mrr`, `ndcg@k`, `kb-coverage`) wire `resolve_reference` through the orchestrator. WixQA adapter demonstrates engine-id branching (Octopodus/Brain → `wix-kb-{id}` slug; BM25/vector → identity). The earlier "Known gap" entry was stale. |
| LLM-as-judge evaluator | ✅ **Shipped (Wave 6, 2026-05-05).** `harness/evaluators/llm_judge.py` + `prompts/llm_judge.md`. Default `claude-sonnet-4-6`. Wired into `wixqa-octopodus-agentic.yaml` to fix the silent no-op `exact-match` reference. Mock mode via `TASTING_LLM_JUDGE_MOCK=1` for CI. |
| `exact-match` evaluator | ✅ **Shipped (Wave 6, 2026-05-05).** SQuAD/HotpotQA normalization + token F1. Closes the latent bug where wixqa/hotpotqa cells declared `exact-match` but no implementation existed. |
| `ontology-audit` reporter | Deferred — depends on a completed agentic Run; blocked on P1 live validation. |
| Dataset versioning governance | Not locked (plan §14 open questions). |
| Trace privacy defaults | Not locked (plan §14 open questions). |
| `markdown-leaderboard` reporter is single-cell only | Derives `cell_id` from `verdicts[0]`; emits one cell's tables. Multi-cell sweep reporting goes through the new `sweep-leaderboard` reporter (Wave 2 deliverable). |
| Legacy harness deletion (`benchmarks/`, `scripts/bench/`) | Explicitly deferred — both keep running until parity is reproduced via the new harness. |

---

## What is next

**Priority 1 — Run P1 live validation** (no remaining blockers)
1. `cd poc/octopodus && make import-bird-interact` (or `make build`).
2. Convert solar_panel corpus: `bin/octopodus-import-bird-interact --corpus benchmarks/.../solar_panel --out /tmp/bi-solar --db-id solar_panel`.
3. Operator runs the six live-validation steps below.

**Priority 2 — Run the multi-engine sweep**
1. Brain side: `cd ship && make dev`; create project; `POST /v1/projects/{pid}/import` with the converted notes.
2. Set `BRAIN_PROJECT_ID`, `BRAIN_TOKEN`, `FINCH_TENANT` env vars.
3. `tasting run-sweep --sweep solar-panel-sweep` → 4-engine leaderboard.

**Priority 3 — Start P3** (out of scope this round)
Go service scaffold, read-only leaderboard, REST API. Until this ships, external teams can only run the CLI locally.

---

## P1 live validation checklist

Requires `scripts/ce-status.sh` reporting healthy and both Octopodus blockers resolved.

| Step | Command | Success criterion |
|---|---|---|
| MCP probe | `tasting validate tasting/cells/bird-interact-agentic.yaml` | Exits 0; asserts `search`/`get`/`traverse` exist. |
| Importer smoke | `cd poc/octopodus && make import-bird-interact && bin/octopodus-import-bird-interact --corpus ../../benchmarks/external/bird-interact/dataset/corpus/hkb_json/solar_panel --out /tmp/bi-solar --db-id solar_panel --json` | Emits 35 markdown-conceptnote files under `/tmp/bi-solar/solar_panel/`; summary JSON reports `nodes_read`/`files_written`. |
| Octopodus curate + ontologist | (from inside Octopodus stdio MCP session) `tools/call curate {path: "/tmp/bi-solar/solar_panel"}` then `tools/call ontologist {classify: true}` | Concepts visible via `mcp__octopodus__resolve`; ontology pipeline emits 6 progress notifications. |
| Retrieval-only cell | `tasting run --cell bird-interact-retrieval-only --slice "selected_database=solar_panel" --limit 5` | Non-zero `recall_at_5` on at least one task. |
| Agentic cell (5 tasks) | `tasting run --cell bird-interact-agentic --slice "selected_database=solar_panel,difficulty=medium" --limit 5` | Completes within budget; writes traces; prints leaderboard table. |
| Historical parity check | Compare against `runs/historical_solar_bench_20260504T180551/summary_by_cell.json` | `correct%`, `recall_at_5`, `mrr` within ±2pp. `cost_per_task` within ±20% for same model. |
| Full agentic run | `tasting run --cell bird-interact-agentic --slice "difficulty in (medium, hard)"` | 96 tasks, budget ≤ $15. **P1 done gate.** |

---

## Wave 10 — τ²/τ³-bench integration: all 5 domains, bash + Brain cells (2026-05-07)

Integrates Sierra Research's τ²/τ³-bench (`sierra-research/tau2-bench@v1.0.0`) into
tasting as the canonical **`tool-env`** benchmark (plan §14d8). Enables head-to-head
comparison of `claude + bash` vs `claude + Brain` across all 5 upstream domains, with
`banking_knowledge` as the headline retrieval-differentiation cell. All 5 domains,
10 cells, 36 new tests, zero harness schema changes.

### Architecture: hybrid composite MCP shim

τ-bench is a stateful-environment benchmark — the "corpus" is a mutable in-memory DB
mutated by domain tools, not a document collection. To enable bash/Brain comparison, each
engine is a **composite MCP shim**: a single stdio server exposing (1) all upstream domain
tools, (2) a retrieval tool (`bash` or Brain `search_notes`/`get_note`/`follow_links`),
and (3) a `talk_to_user` tool that drives the upstream user-simulator LLM. Domain
selection is via `TASTING_TAU2_DOMAIN`; one shim binary serves all 5 domains.

The τ-bench Python env runs in its own `uv`-managed venv (`python 3.12+`) via a
subprocess `_runner.py` — tasting's main env stays on its current Python version. The
`reset_task` tool resets domain DB state between tasks; the system prompt and task query
prefix (`[task_id: X]`) ensure the agent calls it first.

| # | Item | What landed |
|---|---|---|
| **W10a** | Download script | `tasting/scripts/download_tau2.sh` — idempotent clone of `sierra-research/tau2-bench@v1.0.0` into `tasting/datasets/_sources/tau2-bench@v1.0.0/`; runs `uv sync --extra knowledge`; no-ops on re-run if SHA matches. Requires `uv` + `git` on PATH. |
| **W10b** | τ²-bench runner subprocess | `tasting/baselines/tau2/_runner.py` — JSON-lines protocol driven by parent shim: `init → reset → call → snapshot`. Discovers domain tools via `@is_tool` attribute introspection on `ToolKitBase`. Serialises Pydantic v1/v2 + dataclasses to JSON. Runs inside the cloned repo's `.venv` via `uv run`. |
| **W10c** | Shared env loader | `tasting/baselines/tau2/env.py` — `Tau2Env` manages the `_runner.py` subprocess. `start()` returns domain tool schemas; `reset()` resets state; `call_tool()` dispatches; `snapshot()` returns DB. `_resolve_corpus_dir()` globs `tasting/datasets/tau2-<domain>@*` to handle `@latest` cell references. `TASTING_TAU2_MOCK_ENV=1` stubs out the subprocess for CI. |
| **W10d** | Bash composite shim | `tasting/baselines/tau2/bash_shim.py` — Fixed tools: `reset_task`, `bash` (sandboxed grep/cat, corpus-rooted, `srt` optional), `talk_to_user` (Anthropic SDK Haiku). Plus dynamic domain tools from `Tau2Env.start()`. `TASTING_TAU2_USERSIM_MOCK=1` for CI. |
| **W10e** | Brain composite shim | `tasting/baselines/tau2/brain_shim.py` — Same structure; retrieval tools (`search_notes`, `get_note`, `follow_links`) are HTTP-proxied to Brain's `/mcp/explore/<project-id>` via stdlib `urllib`. `TASTING_TAU2_MOCK_BRAIN=1` for CI. |
| **W10f** | τ²-bench transformer | `tasting/datasets/transformers/tau2.py` — Registered as `"tau2"` in REGISTRY. For each domain: reads `tasks.json` (or `tasks/task_NNN.json` for `banking_knowledge`), maps to §6.1 Task JSON (query prefixed `[task_id: X]`, `nl_assertions` → `nl_assertion:` test cases, `required_documents` → `gold.references`). Builds `corpus/` from `policy.md` + tool docs (uv subprocess introspection) + banking_knowledge `documents/` (JSON→markdown). Emits `manifest.json` with `corpus_kind: tool-env`. |
| **W10g** | τ²-bench dataset adapter | `tasting/harness/datasets/tau2.py` — `Tau2Dataset(Dataset)`. `_find_dataset_dir()` exact-matches then falls back to newest `tau2-<domain>@*` glob. Holdout: `SHA256(task_id)[:8] % 100 < 30`. Slice parser copied from `bird_interact.py`. Dispatch added to `harness/datasets/base.py`. |
| **W10h** | `tau2-pass` evaluator | `tasting/harness/evaluators/tau2_pass.py` — Extends `task-success` structural assertions (`called:`, `not_called:`, `answer_contains:`, `min/max_turns:`) with `nl_assertion:` (LLM judge, `TASTING_LLM_JUDGE_MOCK=1` for CI). Emits: `tau2_pass`, `tau2_partial`, `tau2_kb_recall` (fraction of `gold.references` retrieved — `banking_knowledge` headline metric), `n_assertions_pass`. Inserted into `_CORRECT_PRECEDENCE` ladder after `task_success`. Registered in `harness/evaluators/base.py:load_evaluators`. |
| **W10i** | System prompts | `tasting/harness/system_prompts/tau2_bash.md`, `tau2_brain.md` — Generic per-engine prompts (no substitution placeholders). Contract: call `reset_task` first → look up policy → communicate via `talk_to_user` → act with domain tools → confirm result. |
| **W10j** | 10 cell YAMLs | `tasting/cells/tau2-{mock,airline,retail,telecom,banking_knowledge}-{bash,brain}.yaml`. Dataset `tau2-<domain>` (no SHA; `_find_dataset_dir` globs at runtime). `corpus.kind: tool-env`. stdio shim command. `anthropic-sdk` runner, `claude-sonnet-4-6`. `max_turns: 20–35` (domain-dependent). `evaluators: [task-success, tau2-pass, cost-and-turns, calibration]` + `kb-coverage` for brain cells. `cost_estimate_usd_per_run: $0.50–$5.00`. |
| **W10k** | Brain ingest helper | `tasting/scripts/tau2_brain_import.sh` — finds corpus dir by glob, ensures Brain is running, finds/creates `tau2-<domain>` project, enables explore MCP, imports corpus via `brain_import_markdown.py`. Exports `BRAIN_PROJECT_ID`, `BRAIN_TOKEN`, `FINCH_TENANT`, `FINCH_BRAIN_URL`. |
| **W10l** | Smoke guide | `tasting/docs/20260507_smoke_tau2_bash_brain.md` — TL;DR, prereqs, step-by-step (download → ingest → validate → bash smoke → brain smoke → banking_knowledge headline), expected results matrix, gaps with file:line pointers. |
| **W10m** | 36 new tests | `tests/test_tau2_shim.py` (14: bash/brain shim JSON-RPC handshake, tool dispatch, env reset, mock user-sim), `tests/test_tau2_transformer.py` (10: task mapping, corpus hash determinism/order-independence/content-sensitivity, registry), `tests/test_tau2_evaluator.py` (12: structural assertions, nl assertions mock, kb_recall full/partial/zero/no-refs, registry, accepts_kinds). All CI-safe: `TASTING_TAU2_MOCK_ENV=1`, `TASTING_TAU2_USERSIM_MOCK=1`, `TASTING_LLM_JUDGE_MOCK=1`. |

**Files modified (not created):**
- `tasting/harness/datasets/base.py` — added `tau2-` dispatch branch
- `tasting/harness/evaluators/base.py` — added `tau2_pass` to `load_evaluators` imports
- `tasting/harness/orchestrator.py:61` — added `tau2_pass` in `_CORRECT_PRECEDENCE` tuple
- `tasting/datasets/transformers/__init__.py` — registered `Tau2Transformer` in `REGISTRY`
- `.gitignore` — `/tasting/datasets/_sources/` ignores all upstream sources (replaces the earlier `_raw/` rule)

**Test totals after Wave 10:** 248 passing, 2 skipped (vector/hybrid extras). +36 from W10m.

**Operator quick-start (bash cell, mock domain — ~$0.50):**
```bash
bash tasting/scripts/download_tau2.sh            # one-time: ~2-5 min, clones + uv sync
tasting ingest tau2 --domain mock                # transformer: writes datasets/tau2-mock@<sha>/
tasting validate cells/tau2-mock-bash.yaml       # probes shim, checks tools/list
TASTING_TAU2_USERSIM_MOCK=1 tasting run --cell tau2-mock-bash --limit 2
# Inspect traces: cat tasting/runs/run_*/traces/*.jsonl | python3 -c "import sys,json; [print(e['tool']) for l in sys.stdin for e in [json.loads(l)] if e.get('kind')=='tool_call']"
```

**Operator quick-start (Brain cell — requires Brain running):**
```bash
cd sauce/ship && make dev                        # terminal 1: keep running
source ship/.envrc                               # loads BIRD_BRAIN_SHARED_SECRET
eval "$(tasting/scripts/tau2_brain_import.sh mock)"   # creates project, imports corpus, exports env vars
TASTING_TAU2_USERSIM_MOCK=1 tasting run --cell tau2-mock-brain --limit 2
```

**Headline comparison (banking_knowledge — ~$5/run, remove USERSIM_MOCK for real eval):**
```bash
tasting ingest tau2 --domain banking_knowledge   # 142 tasks, 702 corpus files
eval "$(tasting/scripts/tau2_brain_import.sh banking_knowledge)"
tasting run-sweep \
  --cells tau2-banking_knowledge-bash,tau2-banking_knowledge-brain \
  --limit 10
# sweep-leaderboard renders tau2_kb_recall column: Brain semantic search expected to
# outperform bash grep on the banking_knowledge required_documents gold references.
```

**Known gaps (v0):**
| Gap | File:line | Severity |
|---|---|---|
| User-simulator uses Haiku by default — not τ²-bench's upstream `--user-llm` model. `TASTING_TAU2_USERSIM_MOCK=1` bypasses for CI. | `baselines/tau2/bash_shim.py:_USERSIM_MODEL` | Medium |
| `_runner.py` tool discovery uses `@is_tool` attribute detection; verify against upstream `tau2.environment.toolkit.is_tool` decorator name if upstream changes. | `baselines/tau2/_runner.py:_discover_tools` | Medium |
| No `pass^k` (k>1) — only pass@1. Multi-trial averaging deferred to P2. | `harness/evaluators/tau2_pass.py` | Low |
| `tau2_kb_recall` for non-banking domains always 1.0 (no `required_documents`). Correct per plan but may confuse reporters. | `tau2_pass.py:_kb_recall` | Low |
| Cell YAMLs use `tau2-<domain>@latest` as corpus source; `_resolve_corpus_dir()` globs at runtime. If multiple ingests exist for the same domain, newest wins — no explicit version pin. Mitigatable by pinning the full `tau2-<domain>@<sha>` id in cells after ingesting. | `baselines/tau2/env.py:_resolve_corpus_dir` | Low |

---

## Wave 9 — SHIP/Brain HTTP MCP runner wiring + solar-panel-md baseline cell (2026-05-07)

Closed the wiring gap that blocked an agentic run with `anthropic-sdk` + Brain
HTTP MCP, and delivered the template artefacts for the "plug in your own CE"
goal (plan §16 / P3 precondition).

| # | Item | What landed |
|---|---|---|
| **W9a** | `anthropic-sdk` HTTP transport dispatch | `tasting/harness/runners/anthropic_sdk.py:108-113` — runner now dispatches to `MCPHttpEngine` when `mcp_cfg.transport == "http"`, falling back to `MCPStdioEngine` for stdio (the prior behaviour). Previously the runner unconditionally spawned a stdio process, crashing on any HTTP MCP cell. |
| **W9b** | Runner HTTP dispatch test | `tasting/tests/test_anthropic_sdk_http.py` — 1 test: asserts `MCPHttpEngine` is instantiated (not `MCPStdioEngine`) when engine config carries `transport: http`. Mock-patched, no network required; skips cleanly if the `anthropic` package is not installed. |
| **W9c** | New agentic cell | `tasting/cells/bird-interact-brain-solar-panel-md.yaml` — uses `anthropic-sdk` runner, `solar-panel-md@1.0.0` as corpus, Brain HTTP MCP for all retrieval. Env vars: `BRAIN_PROJECT_ID`, `FINCH_TENANT`, `BRAIN_TOKEN`, `FINCH_BRAIN_URL`. Evaluators: `sql-exec`, `recall@k`, `mrr`, `cost-and-turns`, `kb-coverage`. |
| **W9d** | Bootstrap script | `tasting/scripts/brain_solar_panel_baseline.sh` — bash + curl + jq. Checks Brain healthz + readyz, finds or creates the `solar_panel` project, enables the explore MCP server, imports corpus if note count = 0, emits `export BRAIN_PROJECT_ID=<uuid>`. Outputs the sentinel file `runs/.brain-baseline.{pid}.imported` so re-runs skip import. |
| **W9e** | Markdown importer helper | `tasting/scripts/brain_import_markdown.py` — stdlib Python. Parses YAML frontmatter from each `.md` file, maps `aliases` field to stable external IDs, batches to `POST /v1/projects/{pid}/import`. Called by the bootstrap script; also runnable standalone. |

**Test totals after Wave 9:** 212 passing, 2 skipped (vector/hybrid extras). +1 from W9b.

**Operator quick-start (SHIP/Brain context engine) — 3 commands:**
```bash
cd sauce/ship && make dev && cd ..     # terminal 1: keep running
source ship/.envrc                     # loads BIRD_BRAIN_SHARED_SECRET
eval "$(tasting/scripts/brain_solar_panel_baseline.sh)"
# ↑ finds/creates solar_panel project, enables explore MCP, imports corpus if needed,
#   exports BRAIN_PROJECT_ID + BRAIN_TOKEN + FINCH_TENANT + FINCH_BRAIN_URL
TASTING_DB_DSN="postgresql://root:root@127.0.0.1:55432/postgres" \   # optional — see scripts/bird-interact-db/
tasting run --cell bird-interact-brain-solar-panel-md --limit 5
# Result (2026-05-07 smoke): 2/2 correct, exec_accuracy=1.0, $0.04/task, 4 turns avg.
```

**Known gap (logged, not in scope):** `resolve_reference` for `engine_id=brain`
maps gold node ids to `kb-{id}`, but Brain's `search_notes` returns UUID hit ids.
recall@k / mrr scores will be structurally zero until either the importer records
the original node id in `aliases[]` AND the search surface exposes it as the hit
id, or a per-engine reverse-mapping table is introduced. `exec_accuracy` (from
`sql-exec`) is the primary quality signal for this smoke.

---

## Wave 8 — Two-tool grep + sql-exec error-kind + CLI slice fix (2026-05-06)

Closed three drift items uncovered while running the grep baseline
against the solar-panel-md corpus:

| # | Item | What landed |
|---|---|---|
| **W8a** | Grep shim `get(id)` tool | `tasting/baselines/grep/shim.py` — `search` returns 200-char truncated snippets; agent calls `get(id)` for the full body. Both agentic cells (`bird-interact-grep-finch-corpus-agentic.yaml`, `bird-interact-grep-solar-panel-md.yaml`) now bind both tools. System prompt (`harness/system_prompts/bird_interact_grep.md`) rewritten around the two-tool contract: search-then-get, never write SQL from a truncated snippet. |
| **W8b** | `sql_exec_error_kind` enum on Verdict scores | `tasting/harness/evaluators/sql_exec.py` — five values (`OK=0`, `NO_DSN=1`, `CONNECT_FAILED=2`, `GOLD_FAILED=3`, `NO_GOLD=4`) emitted alongside `exec_accuracy`. Reporters can split infra failures from real model errors instead of conflating every `-1.0` into one bucket. 3 new tests in `test_sql_exec_dsn.py` covering NO_DSN, NO_GOLD, OK paths. |
| **W8c** | CLI cell-slice fallback | `tasting/harness/cli.py:160-187` — `tasting run` now honours the cell's `slice:` field when `--slice` isn't passed (was silently overriding to `None`, which made the cell-level slice declaration cosmetic and meant `--limit 5` against any agentic cell tripped `HoldoutAccessError` ~83% of the time). Mirrors the existing `run-sweep` behaviour at `cli.py:238`. 2 regression tests in `test_cli_smoke.py`. |

**Test totals after Wave 8:** 211 passing, 2 skipped (vector/hybrid extras). +11 from Wave 7 — `test_cli_smoke` × 2 (cell-slice fallback), `test_sql_exec_dsn` × 3 (error-kind enum), and the rest from `get`-tool coverage and surrounding adjustments.

**Onboarding doc updated.** `tasting/docs/bird_interact_eval.md` §5.3, §5.4, §6.2, §7.1, §8.1, §11 now reflect the two-tool contract and the kind-aware diagnostic for `exec_accuracy=-1.0`. The grep baseline runbook (`tasting/docs/grep_baseline.md`) is unchanged — it was already aligned with the two-tool contract.

---

## Wave 7 — Grep baseline + BIRD-Interact Postgres stack (2026-05-06)

Closed the "first baseline" gap: a context-engine-free reference cell
that exercises every plug-in surface end-to-end on real BIRD-Interact
text-to-SQL tasks. Operator runbook in `tasting/docs/grep_baseline.md`.

| # | Item | What landed |
|---|---|---|
| **W7a** | Grep MCP shim | `tasting/baselines/grep/shim.py` — pure-stdlib MCP stdio server, single `search` tool. Case-insensitive literal substring scoring with mild length normalisation; auto-detects node_*.json directory vs jsonl-chunks file like the BM25 shim. Optional `TASTING_GREP_SANDBOX` env locks the corpus path under a prefix. 8 unit tests. |
| **W7b** | BIRD-Interact `resolve_reference` engine-id-aware | `harness/datasets/bird_interact.py:58-72` — adopts the WixQA pattern: `(grep,bm25,vector,hybrid) → identity`, `(octopodus,brain,…) → kb-{id}`. Closes smoke-test G4: existing BM25/vector/hybrid retrieval cells were silently scoring zero on recall@k because the gold-side slug never matched the hit-side raw id. |
| **W7c** | Two grep cells | `cells/bird-interact-grep-retrieval-only.yaml` (no setup, no runner, ~$0) and `cells/bird-interact-grep-agentic.yaml` (anthropic-sdk runner, sonnet-4-6, sql-exec wired). |
| **W7d** | Grep system prompt | `harness/system_prompts/bird_interact_grep.md` — strict ```sql ... ``` answer contract; tells the model the schema lives in `<db>_template` and the search tool is grep over a small concept KB. |
| **W7e** | sql-exec DSN per-task rewrite | `harness/evaluators/sql_exec.py` — replaces the broken `search_path` trick (the upstream loader creates each `<db>_template` as a separate database, not a schema). New `_per_task_dsn` parses the base DSN and swaps the path segment. 4 unit tests. |
| **W7f** | BIRD-Interact Postgres docker-compose | `tasting/scripts/bird-interact-db/{docker-compose.yml,Makefile,README.md}` — Postgres 16 on port 55432 (avoids Brain/Octopodus 5432 collision), mounts upstream `init-databases_postgresql.sh` + dumps, persistent volume. `make up && make wait` is the only command an operator needs. |

**Test totals after Wave 7:** 200 passing, 2 skipped (vector/hybrid extras). +12 new (grep_shim × 8, sql_exec_dsn × 4) plus the resolve_reference test was rewritten to assert the corrected contract.

**P1 done-gate path is now unblocked:** `tasting run --cell bird-interact-grep-agentic --slice "difficulty in (medium, hard)" --official` runs end-to-end with no context-engine setup whatsoever — the headline "external partner plugs in within one to three working days" claim is now demonstrable on the grep cell as the reference template.

---

## Wave 6 — Free-form QA scoring (2026-05-05)

Closed the answer-scoring gap on free-form QA datasets. Both new evaluators
plus the schema extension that makes per-cell judge config possible.

| # | Item | What landed |
|---|---|---|
| **W6a** | `exact-match` evaluator | `harness/evaluators/exact_match.py` — SQuAD/HotpotQA normalization (lowercase, drop articles, strip punctuation), token F1, multi-gold best-match. Returns `{exact_match, f1, correct}`. Pure stdlib. 11 tests. Closes the latent bug where `wixqa-octopodus-agentic.yaml:70` and the HotpotQA manifest declared `exact-match` but no implementation existed. |
| **W6b** | `llm-judge` evaluator | `harness/evaluators/llm_judge.py` + `prompts/llm_judge.md`. Anthropic SDK call (default `claude-sonnet-4-6`, `temperature=0`). Returns `{judge_correct, judge_score, correct}`. Per-cell config `{model, prompt_template, temperature, max_tokens}`. Prompt body SHA exposed via `config_for_hash()`. Mock mode via `TASTING_LLM_JUDGE_MOCK=1` (substring/token-set match) for CI. 11 tests. |
| **W6c** | Per-evaluator config schema | `cell.schema.json:110` — `evaluators` accepts bare strings (legacy) or `{id, config}` objects via `oneOf`. Backward-compatible: every existing cell still validates. |
| **W6d** | Hash sensitivity | `core/hashing.py` — new `canonicalize_evaluator_set()`; `config_hash()` accepts `evaluator_config_resolvers` so the orchestrator injects derived fields (e.g. judge prompt SHA) the YAML can't carry. Per-evaluator config is sorted by id; YAML reorder doesn't change the hash. 6 tests. |
| **W6e** | Verdict.correct precedence | `orchestrator.compute_verdict_correct()` — extracted helper. Ladder: `exec_accuracy` → `task_success` → `correct` → `judge_correct`. Deterministic scorers always win; judge is the last fallback. Also closes a latent τ-bench gap (task-success now feeds Verdict.correct). 8 tests. |
| **W6f** | Judge cost in Verdict | Orchestrator sums `runner.cost_usd + Σ evaluator._last_cost_usd` into `Verdict.cost_usd` so cost-per-correct dashboards include judge spend. |
| **W6g** | Self-preference warning | When runner.model == llm-judge.model, orchestrator logs `[warn] llm-judge model … matches runner model — self-preference bias possible`. |
| **W6h** | wixqa cell rewired | `cells/wixqa-octopodus-agentic.yaml` — `evaluators` now `[exact-match, {id: llm-judge, config: {model: claude-sonnet-4-6, …}}, recall@k, precision@k, mrr, cost-and-turns, calibration]`. `cost_estimate_usd_per_run: 8.00 → 9.50` to reflect judge spend. |

**Test totals after Wave 6:** 188 passing, 2 skipped (vector/hybrid extras). +43 new (exact_match × 11, llm_judge × 11, evaluators_config × 7, hashing_evaluator_config × 6, orchestrator_correct_precedence × 8).

---

## Wave 5 — P1/P2 closeout (2026-05-05)

This wave landed everything missing from P1/P2 except work that genuinely
belongs to P3 (service + REST API + leaderboard UI). User-redirected the
legacy-dataset list to three public benchmarks for broader coverage:

| # | Item | What landed |
|---|---|---|
| **W1** | Octopodus G1 importer | `poc/octopodus/cmd/import-bird-interact/` + `internal/ingest/birdinteract/` library. Pure Go, file-system only — emits `markdown-conceptnote` files Octopodus's existing `curate(path:)` MCP tool consumes. 5 unit tests; `make import-bird-interact` Makefile target. Verified end-to-end on the solar_panel slice (35 nodes converted). |
| **W2a** | Brain bulk-import endpoint | `ship/brain/internal/api/import.go` — `POST /v1/projects/{pid}/import` with partial-success semantics. Reuses tenant middleware + typed-Create validation. 7 handler tests. (Brain's Streamable-HTTP MCP server at `/mcp/explore/{pid}` was already in place — no new MCP server work needed.) |
| **W2b** | Harness HTTP MCP client | `tasting/harness/engines/mcp_http.py` — pure stdlib `urllib`+`json`. JSON + SSE response shapes; bearer auth; `Mcp-Session-Id` echoed; 9 tests against an in-process fake. Cell schema extended with `transport: http`/`url`/`headers`/`auth.bearer` fields. |
| **W3a** | HotpotQA dataset | `harness/datasets/hotpotqa.py` + `datasets/transformers/hotpotqa.py`. `corpus_kind: jsonl-chunks`. Wikipedia-title-as-id space; identity `resolve_reference`. 6 tests. Sample cell with BM25 baseline (BM25 shim extended with jsonl-chunks mode). |
| **W3b** | τ-bench banking dataset + `task-success` evaluator | `harness/datasets/tau_bench_banking.py`, `baselines/tau_bench_banking/shim.py` (self-contained synthetic banking env), `harness/evaluators/task_success.py` (trace-pattern matching: `called:`, `not_called:`, `answer_contains:`, `min/max_turns:`). New `corpus_kind: tool-env`. 14 tests including end-to-end shim roundtrip. Tests the agentic-mode-beyond-text-to-SQL claim. |
| **W3c** | WixQA dataset | `harness/datasets/wixqa.py` + transformer. `corpus_kind: markdown-conceptnote`. **Engine-id-aware `resolve_reference`** — Octopodus/Brain → `wix-kb-{id}` slug; BM25/vector → identity. 6 tests. Two sample cells (BM25 retrieval-only + Octopodus agentic). |
| **W4** | Solar-panel canonicalizer | `tasting/datasets/transformers/solar_panel_finch.py` extracts `benchmarks/solar_panel_finch.zip` into `tasting/datasets/solar-panel-md@1.0.0/corpus/`. Idempotent, deterministic. 4 tests including a real-zip integration test. 77 files materialized. |
| **W5** | Sweep + docs | `solar-panel-sweep.yaml` extended to 4 engines (BM25 + vector + hybrid + Brain). `ship/docs/ontology-adherence.md` bumped per CLAUDE.md project rules. |

**Test totals after Wave 5:** Python 145 passing / 2 skipped (vector + hybrid extras). Go: 5 in `internal/ingest/birdinteract/`, 7 in Brain `import_test.go`, all green.

---

## Design-review remediation (PR #97, 2026-05-05)

The architect + data-science review surfaced 21 issues across 🔴/🟡/🟢 priorities. Every one is now resolved in code or doc. Highlights:

### 🔴 High (architectural blockers — must ship before any external announcement)
| Wave | Issue | What changed |
|---|---|---|
| **1A** | §3 ↔ §7.2 HTTP contradiction | `cell.schema.json` drops the HTTP `import_trigger` form; renamed to `setup` with two forms only — `mcp:` (MCP tool call) and `command:` (subprocess). Orchestrator dispatches via `engine.call_tool` or `subprocess.run`. Cells migrated to `setup.mcp.tool: ontologist`. |
| **1B** | Comparability invariant incomplete | New `tasting/harness/core/hashing.py`. `RunRecord` gains `tenant`, `corpus_hash`, `config_hash`. `config_hash` covers model, prompt body SHA, evaluator set, corpus hash. Plan §6.5 rewrites the invariant. |
| **1C** | No sealed holdout | `Dataset.is_holdout(task)` plug-in surface. BIRD-Interact ships a 30% deterministic holdout via `SHA256(task_id) % 100 < 30`. CLI `--official` gates access; `HoldoutAccessError` blocks unauthorized runs. Reporter `[dev]` / `[OFFICIAL]` badges. |

### 🟡 Medium (engineering + evaluation rigor)
| Wave | Issue | What changed |
|---|---|---|
| **2D** | Missing `progress` trace kind | `trace_event.schema.json` enum extended. `MCPStdioEngine` drains JSON-RPC `notifications/progress`. Orchestrator emits `setup_trace.jsonl`. |
| **2E** | `resolve_reference` unowned | Promoted to sixth plug-in surface (plan §7.6). Evaluator signature gained `resolve_reference: Callable | None`. recall/precision/mrr/ndcg/kb_coverage all wired. |
| **2G** | No retrieval-vs-generation attribution | `Verdict.retrieval_sufficient` computed in orchestrator. Reporter renders 2×2 attribution table in agentic mode (plan §6.7). |
| **2H** | System prompt body not frozen + tool-name gaming | Orchestrator captures resolved prompt body SHA into `RunRecord.cell_config.runner.system_prompt_body_sha256`. Cell schema gains `engine.tools.<role>.canonical_description`; SDK runner substitutes. |
| **2I** | sql-exec DB isolation unspecified + project IDs collide | `sql_exec.py` wraps each test in `BEGIN…ROLLBACK` (per_task_savepoint default). Cell `corpus.project` recommends `{run_id}` placeholder; optional `engine.teardown`. |
| **3F** | Pooled-only reports + missing metrics | New `precision_at_k`, `calibration` evaluators. `kb_coverage` adds `gold_seen_within_first_N_calls` (budget-bounded). `cost_and_turns` paired with `runner.completion_rate_floor` (reporter flag). New `reporters/_bootstrap.py` cluster bootstrap; `n < 30` returns `n/a`. Reporter renders per-difficulty + per-db_id tables, latency p50/p95/p99, dev/official badge, cost-vs-estimate ratio. |
| **4J** | Corpus format lock-in | `corpus.kind` required on dataset manifest (enum). Sweep reporter segments by kind; CLI `--cross-kind` flag for explicit cross-format comparison. |
| **4K** | No Collibra-shaped dataset | Spec target `collibra-governance@0.1.0` documented in plan §15 risks + success criteria. Build is a separate workstream (per user direction). |

### 🟢 Low
| Issue | What changed |
|---|---|
| §7.2 URLs 404 (`/curate` vs `/api/v1/curate`) | URLs deleted — MCP-only setup moots the question. |
| "One working day" claim optimistic | Tightened to "one to three working days, assuming MCP fluency"; P3 validates by onboarding two real external partners. |
| Tenant namespace ambiguity | Plan §10 / §14d7 explicitly: tasting tenant ≠ Brain tenant; header name shared, value spaces independent. |
| Schema drift Python ↔ Go service | P3 generates Go DTOs from JSON Schema; CI drift-check planned. |

### Test coverage gained
33 new tests across:
`test_hashing.py` (8) — config_hash determinism, corpus_hash content sensitivity, evaluator-order invariance.
`test_holdout.py` (4) — deterministic 30% predicate, official/dev gating.
`test_run_record_secrets.py` (1) — `${ENV_VAR}` raw-reference preservation.
`test_progress_kind.py` (2) — schema enum + setup-trace emission.
`test_resolve_reference.py` (4) — identity, slug-mapping, evaluator wiring.
`test_retrieval_sufficient.py` (3) — 2×2 quadrants in agentic mode + null in retrieval-only.
`test_cluster_bootstrap.py` (5) — n<30 sentinel, cluster width > task-level width, latency percentiles.
`test_stratified_reporter.py` (2) — per-db breakdown + 2×2 + latency tables, OFFICIAL badge.
`test_calibration_evaluator.py` (2) — abstain-pattern detection.
Plus updated `test_negative_paths.py` (4 new) — schema rejects HTTP form; setup mcp/command dispatch; bad form raises ValueError.

**Total tests: 145 passing, 2 skipped (vector/hybrid require optional fastembed extra).** The +42 are: HTTP MCP transport (9), task-success evaluator + τ-bench shim (14), HotpotQA loader (6), WixQA loader (6), solar-panel canonicalizer (4), HTTP transport schema (2), BM25 jsonl-chunks mode (1). Octopodus G1 importer ships 5 Go tests in `poc/octopodus/internal/ingest/birdinteract/`. Brain bulk-import ships 7 Go tests in `ship/brain/internal/api/import_test.go`.

---

## Appendix — Deviation fixes (2026-05-05)

Six drifts from plan_V0.md found during audit and resolved:

| # | Deviation | Fix |
|---|---|---|
| D1 | `engines/normalize.py` — Octopodus-specific parsing baked in unconditionally, violating plan §3 MCP-only spirit | Deleted. Harness now enforces the contract: engines return JSON hits or metrics are zero. |
| D2 | Plan §7.2 only documented HTTP `import_trigger`; code also had `command:` form | Plan §7.2 updated to document both `command:` and HTTP `oneOf` forms. |
| D3 | Plan §7.1.4 said "V0 supports `markdown-conceptnote` only" — no enforcer existed and one would violate §2.1 | Plan §7.1.4 + §14 decision 8 updated: format is mandatory for the published tasting menu only; cells outside the menu trust the engine importer. |
| D4 | `status.md` said HTTP-transport `NotImplementedError` was in `engines/base.py`; actually in `orchestrator.py:56` | `status.md` corrected. |
| D5 | `TraceEvent`, `Actor`, `RunRecord` had `to_dict` but no `from_dict` | `from_dict` added to all three. 5 round-trip tests added. |
| D6 | `harness/importers/` directory name implied corpus ingestion (plan §2.1 violation smell) | Renamed to `harness/result_readers/`. |

Additional: `engine.close()` was only called on the success path — added `try/finally` in `orchestrator.py` so close is guaranteed even when the runner raises mid-loop.
