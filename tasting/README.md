# `tasting` — MCP-engine benchmark platform

Tasting benchmarks MCP-compatible context engines against industry-standard evals (BIRD-Interact, τ²-bench, and others). It is:

- **CLI-only** — no service API, no UI.
- **Engine-agnostic** — engines plug in via `tasting.engine.yaml`. No adapter code lives in this repo.
- **Benchmark-faithful** — each benchmark ships as a self-contained package with the upstream evaluator vendored at a pinned commit. Tasting never reimplements benchmark evaluation logic.

## Quick start

```bash
# 1 — install
cd tasting && make install
source .venv/bin/activate

# 2 — set up the benchmark (installs eval venv, checks Docker)
tasting benchmark setup bird-interact@1.0.0

# 3a — noop baseline (no context engine; uses benchmark's own KB tools)
tasting run --benchmark bird-interact@1.0.0 --engine engines/noop.engine.yaml \
  --slice solar_panel --tasks 5

# 3b — Brain engine (replace noop with your context engine)
cp examples/tasting.engine.yaml my-engine.yaml
# edit: mcp_server_url, tool_name, knowledge_id_field
tasting engine validate --benchmark bird-interact@1.0.0 --engine my-engine.yaml
tasting run --benchmark bird-interact@1.0.0 --engine my-engine.yaml \
  --slice solar_panel --tasks 5

# 4 — compare noop baseline vs. engine run
tasting run diff <noop-run-id> <engine-run-id>

# 5 — paper-mode run (upstream ReAct prompt + action-cost budget; for leaderboard numbers)
tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml \
  --slice solar_panel --paper-mode
```

For a full end-to-end walkthrough see `docs/plan_V1.md §11`. For the authoritative how-to, use the `tasting` skill in Claude Code.

## Why two engine paths?

The `noop` baseline run establishes what BIRD-Interact scores look like with **no context engine** — the agent uses only the benchmark's built-in KB tools. Running the same command with `engines/brain.engine.yaml` (or any retrieval engine) and comparing via `tasting run diff` gives a clean Δ that is directly attributable to the context engine.

## Directory layout

```
benchmarks/          self-contained benchmark packages (<name>@<version>/)
  bird-interact@1.0.0/
    benchmark.yaml   metadata and budget policy
    contract.yaml    engine compliance requirements
    formatter.py     trace → submission (pure function, 100% test coverage)
    system_prompt.txt       default system prompt
    system_prompt_paper.txt upstream ReAct prompt (paper-mode)
    data/tasks.jsonl 600-task FULL dataset
    data/kb/         vendored knowledge base files per database
    eval/            vendored upstream evaluator + isolated uv venv
      vendor/action_space.json  9-action Universal Cost Scheme
    infra/           docker-compose.yml + seed.sh
      db_exec/       execute_sql, submit_sql, get_schema, get_column_meanings
      user_sim/      ask_user (LLM-routed)
      kb_oracle/     get_all_external_knowledge_names, get_knowledge_definition
engines/             concrete engine declarations
  noop.engine.yaml   no-context-engine baseline
  brain.engine.yaml  Brain MCP server
core/                V1 generic harness (runner, evaluator, orchestrator, reporter)
schemas/             five JSON Schema Draft-07 schemas (trace, verdict, run_report, …)
examples/            tasting.engine.yaml template
```

## CLI reference

```
tasting run --benchmark <n@v> --engine <yaml> [--slice <name>] [--tasks N] [--seed N] [--keep-infra] [--paper-mode]
tasting run diff <run-id-a> <run-id-b>
tasting run ls [--limit N]
tasting run show <run-id>

tasting benchmark list
tasting benchmark info <n@v>
tasting benchmark setup <n@v>
tasting benchmark export-kb <n@v> --db <db> --out <file.jsonl>

tasting engine validate --benchmark <n@v> --engine <yaml>
tasting schema validate <schema-name> <file>
```

Run `tasting --help` or `tasting <subcommand> --help` for full flag details.

## Architecture

See `docs/plan_V1.md` for the full V1 design. The key rule:

> **Tasting never reimplements benchmark evaluation logic.** It uses the benchmark provider's own evaluator code, run locally. Tasting-owned adapters do format translation only, never scoring.

## Environment variables and secrets

Copy `.env.example` to `.env` and fill in your values:

```bash
cp .env.example .env   # then edit .env
```
