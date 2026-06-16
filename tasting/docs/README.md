# `tasting/docs/` — documentation index

## Onboarding

- **[`benchmark_integration_playbook.md`](benchmark_integration_playbook.md)** — **Start here when adding a new benchmark.**
  Explains the three-layer model (download → ingest → evaluate), the `_sources/`
  convention, the MCP-only engine contract, and a step-by-step checklist for
  integrating a new benchmark end-to-end. BIRD-Interact and τ²-bench are the
  two worked examples.
- **[`tau2_eval.md`](tau2_eval.md)** — Zero-to-result walkthrough for
  τ²-bench. Covers: what τ²-bench tests, all five domains, how the
  composite MCP shim works, the import-stub workaround, ingest →
  validate → smoke run → reading results, bash vs Brain comparison,
  and the full env-var and file reference.
- **[`evals/bird_interact_eval.md`](evals/bird_interact_eval.md)** — Zero-to-result
  walkthrough for BIRD-Interact. **Start here.** Covers:
  - §0 Dataset ingestion — `tasting ingest bird-interact`
  - §1–3 Install + env setup
  - §4 First retrieval-only run ($0) — grep and brain floors
  - §5 Agentic eval — including §5.5 Brain a-Interact cell (user_sim + db_exec)
  - §6 Reading results — verdicts, scores, traces
  - §7 Cell anatomy — field-by-field walkthrough including `task_files`, sidecars
  - §8 Writing your own cell (new engine, new dataset, what not to do)
  - §9–10 Sweeps, holdout, troubleshooting, full reference
- [`grep_baseline.md`](grep_baseline.md) — Deeper runbook for the
  grep baseline cells (the simplest engine, useful as a reference
  template when plugging in your own).

## Architecture diagrams

- **[`tasting_architecture.md`](tasting_architecture.md)** — Mermaid diagrams covering
  the full system: three-layer overview (ingest → cell → run), cell-to-run sequence,
  data shapes (Cell YAML / Manifest / Task / Verdict / Hit), the MCP engine contract,
  all active benchmark families and their cells, and the service + UI route map.

## Design and status

- [`plan_V0.md`](plan_V0.md) — Architectural plan and design
  rationale. The canonical spec — sections §3 (MCP-only contract),
  §6 (data shapes), §7 (plug-in surfaces), §8 (Cell manifest), §13
  (phasing) are the load-bearing reading.
- [`status.md`](status.md) — Implementation status: what has
  shipped, what's missing, by phase (P0/P1/P2/P3) and remediation
  wave.
- [`octopodus-requirements.md`](octopodus-requirements.md) — Handoff
  doc to the Octopodus team for what `tasting` needs from them.

## Integrations

- **[`integrations/collibra_integration.md`](integrations/collibra_integration.md)** —
  Collibra integration design: scenario ladder (S1–S4), primary-engine vs sidecar
  semantics, tool binding vs tool exposure, frozen-snapshot upgrade path,
  Redshift sidecar topology, Scenario 4 Brain composition, MTM corpus, naming
  convention, cost + holdout policy, Dockerized fixture sketch.

## Journals (dated)

Smoke-test reports, design reviews, and operational notes from real
end-to-end runs. All dated entries live under
[`journals/`](journals/) to keep them separate from stable design docs.
Each captures operational gotchas, surfaced bugs, and recommended fixes
— read the most recent one before going to production.

- [`journals/20260507_dataset_layout_standardization.md`](journals/20260507_dataset_layout_standardization.md)
  — **Layout convention.** Establishes `_sources/` as the standard location for
  all upstream benchmark artefacts (clones, HF snapshots, vendor bundles, DB
  dumps). Explains why τ²-bench needs a full repo clone (stateful-env runtime
  dep), includes one-time migration steps, and flags the legacy tau-bench-banking
  cleanup.
- [`journals/20260507_smoke_brain_solar_panel_baseline.md`](journals/20260507_smoke_brain_solar_panel_baseline.md)
  — **Start here for SHIP/Brain.** First end-to-end run of
  Claude + Brain HTTP MCP against the solar-panel-md@1.0.0 corpus.
  Covers health check, project bootstrap script, anthropic-sdk runner
  wiring fix, and 5-task smoke result.
- [`journals/20260507_smoke_tau2_bash_brain.md`](journals/20260507_smoke_tau2_bash_brain.md)
  — τ²-bench smoke guide: TL;DR, prereqs, step-by-step (download →
  ingest → validate → bash smoke → brain smoke → banking_knowledge
  headline), expected results matrix, gaps with file:line pointers.
- [`journals/20260505_design_plan_review.md`](journals/20260505_design_plan_review.md)
  — Architect + data-science review of plan v0 (PR #97). Drove the
  Wave 1–4 remediation tracked in `status.md`.
- [`journals/20260506_smoke_octopodus_brain_bird_interact.md`](journals/20260506_smoke_octopodus_brain_bird_interact.md)
  — First end-to-end run of the four Octopodus + Brain
  BIRD-Interact cells. Surfaced 7 gaps including the
  `resolve_reference` engine-id-awareness bug.
- [`journals/20260506_smoke_grep_baseline_bird_interact.md`](journals/20260506_smoke_grep_baseline_bird_interact.md)
  — Grep baseline smoke + finch markdown corpus comparison. Fixed
  two latent bugs uncovered by the prior smoke (`resolve_reference`,
  `sql_exec` DSN).
- [`journals/20260514_collibra_connector.md`](journals/20260514_collibra_connector.md)
  — First end-to-end Collibra integration: MCP shim, 10 navigation tools, 3 cells,
  dataset adapter, and system prompts. Harness ready; dataset blocked on real UUIDs.
- [`journals/20260514_collibra_mtm_dataset.md`](journals/20260514_collibra_mtm_dataset.md)
  — MTM domain task corpus: 27 expert NL→SQL tasks vendored from `sai-semantic-context`.
  Replaces placeholder seed; ready to run `bash-agentic` vs `collibra-agentic`.
- [`journals/20260515_redshift_sidecar_integration.md`](journals/20260515_redshift_sidecar_integration.md)
  — Redshift sidecar wired in: new `redshift-agentic` cell (scenario 1), Redshift sidecar
  added to both Collibra cells (scenarios 2 & 3), sql-exec evaluator fixed for Collibra
  tasks, two live-run bugs fixed (SAVEPOINT + schema name). 4-cell sweep ready to run.
- [`journals/20260516_brain_alias_contract_fix.md`](journals/20260516_brain_alias_contract_fix.md)
  — **Start here for Brain + bird-interact after the 10% run.** Root-cause analysis of
  R@k=0 / 10% exec accuracy: seeder was posting notes without `aliases`, breaking the Wave 13
  contract. Fixes: seeder rewrite (frontmatter → `kb-{N}` aliases, bulk import), system prompt
  overhaul (correct tool names, mandatory `ask_user`, abstain channel), grep baseline id fix.
- [`journals/20260517_bird_interact_brain_agentic_0_5_fix.md`](journals/20260517_bird_interact_brain_agentic_0_5_fix.md)
  — **Start here after the 0/5 smoke run.** Five root causes (evaluator column-strict, user-sim
  over-refusing, Brain FTS blind to aliases, agent overrides KB, flat 25-turn budget / no q₂).
  Full three-phase fix: paper Appendix G evaluator rewrite + scalar-projection + q₂ scoring;
  Brain simple-config FTS + `get_note_by_alias` MCP tool; harness generalization
  (cell-local prompts, `task_files` config, corpus-kind dispatcher, auto-import registry, DSN strategy).
- [`journals/20260518_schema_v3_migration.md`](journals/20260518_schema_v3_migration.md)
  — **Schema v3 platform overhaul.** Full 6-PR migration: BudgetPolicy registry, TaskType
  abstraction, cell_loader default-merge pipeline, dataset_loader manifest auto-discovery,
  `tasting migrate` CLI tool, schema v3 (drops `mode`/`scenario`/`engine.tools`/`interaction`,
  adds `task_type`/`engine.retrieval`/flat `corpus`), all 30 cells migrated,
  `exclude_from_scoring` for retrieval scoring, setup classes emit v3. 588 tests passing.
- [`journals/20260518_tasting_v4_scope_reduction.md`](journals/20260518_tasting_v4_scope_reduction.md)
  — **Tasting v4 scope reduction.** Platform reduced to 3 benchmark families (bird-interact,
  tau2-banking-knowledge, text-to-sql). Deleted 5 datasets, 4 tau2 domains, bm25/vector/hybrid
  baselines, and Brain seeding code. Manifest-driven cell loading: task_type, corpus, evaluators,
  and sql-exec DSN binding now derived from manifest — cells only declare dataset + engine.
  All schema v2/v3 forks removed from orchestrator, cli, and placeholders. 12 cells remain (was 22).

## Conventions

- **Where new docs go:** under `tasting/docs/`. If it's an
  onboarding/reference doc (stable design, eval walkthrough, runbook),
  add it at the top level and add an index entry above. If it's a
  dated journal entry (smoke report, design review, operational note),
  file it under `tasting/docs/journals/` as `YYYYMMDD_<short>_<topic>.md`
  and add an entry in the Journals section above.
- **What stays out of `docs/`:** API contracts (use JSON Schema in
  `harness/schemas/`), per-cell prerequisites (use comments at the
  top of the cell YAML), Postgres-stack details (use
  [`../scripts/bird-interact-db/README.md`](../scripts/bird-interact-db/README.md)).
