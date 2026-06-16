# Running a BIRD-Interact eval with `tasting`

> **Audience:** new contributor or external partner who has never run
> a `tasting` eval before.
> **Outcome:** a working local env, a green retrieval-only run in
> ~5 minutes, a green agentic run with real `exec_accuracy` in
> ~15 minutes, and the knowledge to write your own cell.

This is the canonical onboarding doc. It is BIRD-Interact-specific
because that's the published menu entry. The same shape applies to any
other dataset (`solar-panel-md@1.0.0`, `wixqa@1.0.0`,
`hotpotqa@1.0.0`, `tau-bench-banking@1.0.0`); BIRD-Interact is the
worked example.

---

## Table of contents

0. [Dataset ingestion (one-time)](#0-dataset-ingestion-one-time)
1. [What you'll build](#1-what-youll-build)
2. [Prerequisites](#2-prerequisites)
3. [Local environment setup](#3-local-environment-setup)
4. [Your first run — retrieval-only smoke (~$0)](#4-your-first-run--retrieval-only-smoke-0)
5. [Running an agentic eval (~$0.30 for 5 tasks)](#5-running-an-agentic-eval-030-for-5-tasks) — includes §5.5 Brain a-Interact cell (user_sim + db_exec)
6. [Reading the results](#6-reading-the-results)
7. [Anatomy of a cell](#7-anatomy-of-a-cell)
8. [Writing your own cell](#8-writing-your-own-cell)
9. [Running a sweep across engines](#9-running-a-sweep-across-engines)
10. [The `--official` flag and the sealed holdout](#10-the---official-flag-and-the-sealed-holdout)
11. [Troubleshooting](#11-troubleshooting)
12. [Reference](#12-reference)

---

## 0. Dataset ingestion (one-time)

`tasting` is fully self-contained — all dataset files live inside
`tasting/datasets/`. Before running any cell you need to populate the
dataset directory by running the **ingest** command.

```bash
# Run once from the repo root (sauce/)
tasting ingest bird-interact
```

This runs in four stages (each idempotent — safe to re-run):

1. **fetch-public** — downloads `birdsql/bird-interact-full` from HuggingFace into `tasting/datasets/_sources/bird-interact-full/` (~1 min first time)
2. **fetch-db** — downloads the Postgres dump zip from Google Drive into `tasting/datasets/_sources/bird-interact-postgres/` (~3 min first time)
3. **merge-gt** — merges the GT bundle from `tasting/datasets/_sources/bird-interact-gt/` (place `bird_interact_*_gt*.jsonl` there; see below)
4. **canonicalize** — writes `tasks.jsonl`, `corpus/hkb_json/`, `corpus/markdown/`, `manifest.json` to `bird-interact@1.0.0/`

Expected output:

```json
{
  "dataset_id": "bird-interact@1.0.0",
  "n_tasks": 600,
  "n_hkb_json_nodes": 1369,
  "n_markdown_files": 1369,
  "corpus_hash": "9d41df44...",
  "out_dir": "…/tasting/datasets/bird-interact@1.0.0"
}
```

The GT bundle (`bird_interact_*_gt*.jsonl`) is sent by the BIRD team — email
`bird.bench25@gmail.com` with subject `[bird-interact-full GT&Test Cases]`.
Save the attachment to `tasting/datasets/_sources/bird-interact-gt/`.

Skip individual stages with `--no-fetch-public`, `--no-fetch-db`, or `--no-merge-gt`.
Force a clean re-run with `--force`.

### What gets produced

Upstream artefacts land under `_sources/` (gitignored):
```
tasting/datasets/_sources/
├── bird-interact-full/              ← HuggingFace snapshot (birdsql/bird-interact-full)
├── bird-interact-gt/                ← vendor GT bundle (bird_interact_*_gt*.jsonl)
└── bird-interact-postgres/          ← Postgres dump zip + extracted SQL
```

Canonical dataset output (only transformer output, regeneratable):
```
tasting/datasets/bird-interact@1.0.0/
├── tasks.jsonl                      ← 600 text-to-SQL tasks
├── corpus/
│   ├── hkb_json/<db>/node_*.json   ← raw JSON knowledge nodes
│   └── markdown/<db>/<id>-<slug>.md ← generated concept-note files
├── manifest.json                    ← dataset metadata (self-relative paths)
└── canonicalize_summary.json        ← corpus hash + file counts
```

### The markdown concept-note format

The `corpus/markdown/` files are the "formatted md files" — they are
what the bash baseline (and Octopodus / Brain) use as their corpus.
Each file represents one knowledge concept:

```markdown
---
id: "4"
knowledge: "System Unavailability"
type: "calculation_knowledge"
database: "solar_panel"
---

# System Unavailability

Calculates the proportion of time a system is non-operational…

## Definition

The probability that a system will not be operational when needed…

## Formula

SQL: ROUND(CAST(om."mttrh" / (om."mtbfh" + om."mttrh") AS numeric), 4)

## Schema Mapping

MTTRh → operational_metrics.mttrh (REAL, hours)
…

## Disambiguation

WARNING: Do NOT use elec_perf_snapshot → …
```

**Authoring your own corpus.** The format is plain markdown — YAML
frontmatter (any fields you find useful) followed by a markdown body.
To create a corpus for your own domain:

1. Make a directory of `.md` files, one per knowledge concept.
2. Point your cell's `corpus.source` at that directory.
3. Set `corpus.kind: markdown-conceptnote`.

The bash baseline (`bird-interact-bash-solar-panel-md.yaml`) shows
this pattern: it uses `tasting/datasets/solar-panel-md@1.0.0/corpus/`
as the corpus and the agent browses it with `rg`, `find`, `cat`. You
can drop in any directory of markdown files and it works the same way.

---

## 1. What you'll build

`tasting` is a single-platform benchmark harness (plan §1–§3). One
YAML file describes one experiment ("cell"). One CLI verb runs it.
One normalised record lands on a leaderboard.

By the end of this doc you will have:

- A working `tasting` install with all five CLI verbs available
  (`ingest`, `validate`, `run`, `run-sweep`, `import-historical`).
- A local Postgres instance with all 22 BIRD-Interact `<db>_template`
  databases preloaded (needed only for agentic mode with
  `sql-exec`; retrieval-only doesn't touch Postgres).
- A green retrieval-only run on the BIRD-Interact `solar_panel` slice
  using the **grep baseline** (no context engine, ~$0).
- A green agentic run on the same slice using `claude-agent-sdk` runner
  + grep, producing real `exec_accuracy` numbers (not the `-1.0`
  unevaluated sentinel).
- Enough understanding of the cell schema to copy
  `tasting/cells/bird-interact-grep-agentic.yaml` and swap in
  your own engine.

---

## 2. Prerequisites

Required to run anything:

| Tool | Minimum | Check |
|---|---|---|
| Python | 3.11 | `python3.11 --version` (Homebrew: `brew install python@3.11`) |
| Git checkout of this repo | — | `pwd` should end in `sauce/` |

Required to run **agentic** cells (skip if you only want retrieval-only):

| Tool | Minimum | Check |
|---|---|---|
| Docker Desktop | any recent | `docker info` (daemon must be running) |
| Anthropic API key | active | export `ANTHROPIC_API_KEY` (project `.env` already has it) |

Optional:

| Tool | Why |
|---|---|
| `psycopg2-binary` (Python) | only if you want `sql-exec` to actually execute generated SQL — `pip install psycopg2-binary` |
| `pyyaml`, `jsonschema` (Python) | required by `tasting validate` — `pip install pyyaml jsonschema` |
| Claude Agent SDK (Python) | required by the `claude-agent-sdk` runner — `pip install 'tasting[agent-sdk]'` (or `pip install claude-agent-sdk`) |

---

## 3. Local environment setup

> **Before §3:** if you haven't run the dataset transformer yet, do it
> now — see [§0 Dataset ingestion](#0-dataset-ingestion-one-time).

### 3.1 Python deps

From the repo root:

```bash
make tasting-install
# or: /opt/homebrew/bin/python3.11 -m pip install -e "tasting/[dev,ingest,agent-sdk]"
```

This installs `tasting` as an editable package (Python 3.11+ required — macOS system Python 3.9 is read-only). Then verify the CLI is reachable:

```bash
tasting --help
```

You should see five subcommands: `ingest`, `validate`, `run`, `run-sweep`,
`import-historical`.

### 3.2 Anthropic API key

The repo's `.env` ships with `ANTHROPIC_API_KEY` already exported.
Load it into your shell **once per terminal session**:

```bash
set -a && source .env && set +a
```

`set -a` makes every assignment exported; `set +a` turns that
behavior off again. After this, `echo $ANTHROPIC_API_KEY` should
return a key starting with `sk-ant-`.

### 3.3 Postgres (only if you want `sql-exec`)

`sql-exec` runs the agent's generated SQL against a real Postgres
database and compares result rows to gold. If Postgres isn't
reachable, `sql-exec` returns `exec_accuracy = -1.0` (a sentinel
meaning "unevaluated") and the run continues. The companion
`sql_exec_error_kind` field on the verdict tells you *why* — see
[§6.2](#62-the-verdicts) for the enum.

Bring up the BIRD-Interact stack:

```bash
cd tasting/scripts/bird-interact-db
make up && make wait
```

First boot takes ~5 minutes — the upstream loader creates each
`<db>_template` database (22 of them) and imports per-table SQL
dumps. Subsequent `make up` is instant.

Then export the DSN:

```bash
export TASTING_DB_DSN=postgres://root:root@127.0.0.1:55432/postgres
```

> **Use `127.0.0.1`, not `localhost`** — see
> [§11 Troubleshooting](#11-troubleshooting) for why.

Verify Postgres is reachable from your shell:

```bash
docker exec tasting-bird-interact-db \
  psql -U root -d solar_panel_template -c "SELECT count(*) FROM plants;"
# → 939
```

Full Postgres operator details: `tasting/scripts/bird-interact-db/README.md`.

---

## 4. Your first run — retrieval-only smoke (~$0)

Retrieval-only mode runs the engine's `search` tool directly, scores
recall/precision/MRR/NDCG against gold KB references, and never
touches an LLM. It's free and deterministic — the right thing for
your first run.

### 4.1 Validate the cell

```bash
tasting validate \
  tasting/cells/bird-interact-grep-retrieval-only.yaml
```

Expected output:

```
validating tasting/cells/bird-interact-grep-retrieval-only.yaml
  schema: ok
  placeholders: ok (env vars resolved; task-level vars are runtime)
  probing MCP server: ['python3', 'tasting/baselines/grep/shim.py']
  MCP probe: ok (1 tools, required {'search'})
validate: PASS
```

`validate` does four things:
1. JSON Schema check against `tasting/harness/schemas/cell.schema.json`.
2. Resolves any `${ENV_VAR}` placeholders in the cell — fails loud
   if one is missing from your shell.
3. Spawns the engine's MCP server and calls `tools/list` to confirm
   the named tools exist.
4. Validates the engine declares all the tools the cell binds to.

If any step fails the CLI exits non-zero with a clear error. **Run
this every time you write or edit a cell.**

### 4.2 Run

```bash
tasting run \
  --cell bird-interact-grep-retrieval-only \
  --slice "selected_database=solar_panel" \
  --limit 10 \
  --official
```

Flags:

- `--cell` — cell name (`.yaml` extension optional, looked up under
  `tasting/cells/`) or full path to a cell file.
- `--slice` — task filter expression. Comma-separated `field=value`
  or `field in (v1, v2)`. Slice fields are anything in `Task.context`
  (most useful: `selected_database`, `difficulty`).
- `--limit N` — stop after N tasks. Always set this on first runs.
- `--official` — allow execution against the sealed 30% holdout
  (plan §6.6). Without it, slices intersecting holdout abort with
  `HoldoutAccessError`. For learning, keep it on.
- `--dry-run` — plan only, don't run tasks. Good for sanity-checking
  budget and slice size.

Expected: ~10 tasks finish in <1 second total. The CLI prints one
line per task and a summary.

### 4.3 What just happened

The harness:
1. Loaded `BirdInteractDataset` and filtered tasks by your slice.
2. Spawned the grep MCP shim (`tasting/baselines/grep/shim.py`).
3. For each task, called `engine.search(query, k=10)` once.
4. Mapped each retrieved id through
   `Dataset.resolve_reference(ref_id, engine_id="grep")` and compared
   against `task.gold.references`.
5. Wrote `runs/<run_id>/{verdicts.jsonl,run.json,report.{md,json},config.json}`.
6. Closed the engine's MCP subprocess.

Look at the report:

```bash
cat runs/$(ls -1t runs | head -1)/report.md
```

You should see a stratified table with non-zero `recall@5` on at
least 2–3 tasks. If every recall is 0, jump to
[§11 Troubleshooting](#11-troubleshooting).

---

## 5. Running an agentic eval (~$0.30 for 5 tasks)

Agentic mode runs an LLM agent that has access to the engine's MCP
tools and produces a final answer. For BIRD-Interact, that answer
is a SQL statement — `sql-exec` runs it and compares result rows.

### 5.1 Confirm prereqs

```bash
echo $ANTHROPIC_API_KEY     # must start with sk-ant-
echo $TASTING_DB_DSN        # must be the 127.0.0.1:55432 one
```

If either is empty, redo [§3.2](#32-anthropic-api-key) and
[§3.3](#33-postgres-only-if-you-want-sql-exec).

### 5.2 Validate

```bash
tasting validate \
  tasting/cells/bird-interact-grep-agentic.yaml
```

### 5.3 Smoke run (5 tasks, ~$0.30)

```bash
tasting run \
  --cell bird-interact-grep-agentic \
  --slice "selected_database=solar_panel" \
  --limit 5 \
  --official
```

Each task prints something like:

```
[1/5] solar_panel_1 ✗  cost=$0.1620  28443ms  rs=Y
```

Fields:
- `✓` / `✗` — whether `Verdict.correct` was true. Computed from a
  precedence ladder (`exec_accuracy` → `task_success` → `correct`
  → `judge_correct`); for text-to-SQL it's `exec_accuracy ≥ 1.0`.
- `cost=$X.XXXX` — exact token cost from the SDK.
- `Yms` — wall time per task.
- `rs=Y/N` — `retrieval_sufficient` (plan §6.7): did the agent's
  retrieved-id union contain the gold KB node? Lets you split
  failure modes into "retrieval miss" vs "generation miss."

Costs scale with corpus richness and the agent's `get(id)` reads —
the hkb_json corpus runs at ~$0.10/task, the solar-panel-md corpus
(concepts + DDL) at ~$0.30/task because the agent calls `get` on
both the concept and table-DDL hits. Both stay well under the
per-task `max_budget_usd: 1.00` ceiling.

### 5.4 Two BIRD-Interact agentic cells exist

| Cell | Corpus | What's exposed |
|---|---|---|
| `bird-interact-grep-agentic` | `corpus/hkb_json/solar_panel/` (50 concept JSON nodes) | Concept definitions only. No DDL → agent fabricates table/column names. Floor for the leaderboard. |
| `bird-interact-grep-finch-corpus-agentic` | `tasting/datasets/solar-panel-md@1.0.0/corpus/` (77 markdown files: concepts + DDL + jsonb-paths + joins) | Concept defs **plus** schema. Agent gets real column names; `col_f1` jumps from ~0 to ~0.29. |

Both run with the same command — swap the `--cell` arg.

**The agent has two tools, not one.** The grep MCP shim exposes:

- `search(q, k)` — ranked-hit search returning `{id, score, title, snippet}`. **Snippets are truncated to 200 chars** so a single hit fits in the LLM context cheaply.
- `get(id)` — fetch the **full body** of a hit by its id. The agent should call `get` on every promising hit before writing SQL — formulas and column lists do not fit in 200 chars.

Engines without a `get` tool work fine in retrieval-only mode but
degrade in agentic mode (the agent has only the truncated snippet to
go on). See `grep_baseline.md` for the full search/get contract.

### 5.5 Brain agentic cell — a-Interact protocol

The `bird-interact/brain-agentic` cell implements the full
**a-Interact** action space from the ICLR 2026 BIRD-Interact paper.
It differs from the grep cells in three ways:

**Two sidecar MCP servers alongside the main Brain engine:**

| Sidecar | MCP tool | What it does |
|---|---|---|
| `user_sim` | `ask_user(question)` | Routes ambiguity questions to pre-annotated clarifications from the GT bundle. Returns one of: AMB (matched annotated ambiguity), LOC (localised answer via AST), UNA (refused — agent fishing for gold). |
| `db_exec` | `execute_sql(sql)`, `get_schema(table?)`, `get_column_meanings(table?)` | Direct PostgreSQL access for Management tasks. Every `execute_sql` call is savepoint-isolated so trial-and-error doesn't pollute eval state. |

Brain's Explore MCP server exposes four tools to the agent: `search_notes`, `get_note` (by UUID), `get_note_by_alias(alias)` (direct lookup by `kb-N` alias — use this instead of searching when a note references another via `[[kb-N-slug]]`), and `follow_links`. The system prompt instructs the agent to use `get_note_by_alias` for alias-based lookups to avoid FTS misses on hyphenated IDs.

**Two task categories in BIRD-Interact (`category` field in tasks):**

| `category` value | Paper name | What the agent must produce |
|---|---|---|
| `Query` | BI task | A `SELECT` statement retrieving data using domain formulas |
| `Management` | DM task | DDL/DML: `CREATE TABLE`, `CREATE VIEW`, `CREATE MATERIALIZED VIEW`, `CREATE FUNCTION`, etc. |

**Slicing by category:**

```bash
# All solar_panel tasks (both BI and DM — the database is always "solar_panel")
tasting run --cell bird-interact/brain-agentic \
  --slice "selected_database=solar_panel" --limit 5 --official

# DM-only (Management category)
tasting run --cell bird-interact/brain-agentic \
  --slice "category=Management" --limit 5 --official

# BI-only (Query category)
tasting run --cell bird-interact/brain-agentic \
  --slice "category=Query" --limit 5 --official
```

> **Important:** Do NOT use `--slice "selected_database=solar_panel_M"`. The
> `_M` suffix appears only in task IDs (e.g. `solar_panel_M_1`) as a naming
> convention — all tasks have `selected_database = "solar_panel"`. That slice
> returns 0 tasks.

**Management task strategy:** The agent should call `get_schema()` first to
discover column names and constraints, then use `execute_sql()` to test DDL
before finalising. Watch for: (a) column aliases (`maint_prio` vs `maintprio`)
which are in the GT bundle knowledge but not in raw schema names; (b)
`CREATE MATERIALIZED VIEW` vs `CREATE VIEW` — the task description encodes
hints ("faster queries", "snapshot") that determine which is correct.

**User simulator mock mode:** Set `TASTING_USERSIM_MOCK=1` to skip the Haiku
LLM call and have the user simulator return all annotated clarifications at once.
This is the paper's "idealized single-turn" upper bound — useful for measuring
how much score ambiguity resolution contributes vs. generation quality.

```bash
TASTING_USERSIM_MOCK=1 tasting run \
  --cell bird-interact/brain-agentic \
  --slice "category=Query" --limit 5 --official
```

### 5.6 Production run (P1 done-gate)

When you're ready to commit budget:

```bash
tasting run \
  --cell bird-interact-grep-agentic \
  --slice "difficulty in (medium, hard)" \
  --official
```

96 tasks across multiple databases, budget ≤ $30 with
`max_budget_usd: 1.00` per task. This is the plan §13 P1 done-gate
for the grep baseline.

---

## 6. Reading the results

Every run produces one directory under `tasting/runs/<run_id>/`:

```
runs/run_2026-05-06_115550/
├── config.json          # frozen Cell snapshot — ${ENV_VAR} refs raw
├── run.json             # RunRecord (tenant, corpus_hash, config_hash)
├── verdicts.jsonl       # one Verdict per task — primary data
├── tasks_meta.jsonl     # per-task metadata (category, difficulty_tier, db_id)
├── traces/<task>.jsonl  # per-task event log
├── setup_trace.jsonl    # only if cell has engine.setup
├── report.md            # human-readable leaderboard
└── report.json          # machine-readable archive
```

`tasks_meta.jsonl` is written by the orchestrator as each task starts, so it
exists even for partial runs. It's used by the markdown reporter to build
Table 1b (category × difficulty_tier breakdown). One JSON line per task:

```json
{"task_id": "solar_panel_M_1", "category": "Management", "difficulty_tier": "medium", "difficulty": "high_level", "db_id": "solar_panel"}
```

### 6.1 The report

`report.md` is the headline artifact. For agentic mode it contains:

| Table | What it shows |
|---|---|
| 1. Execution accuracy by difficulty | `correct%` per difficulty bucket + cluster-bootstrap CI (or `n/a` if n<30) |
| 1b. Execution accuracy by category × difficulty tier | `correct%` stratified by `category` (Query/Management) × `difficulty_tier` (easy/medium/hard). Only rendered when `tasks_meta.jsonl` is present. |
| 2. Retrieval quality | Mean `R@1/5/10`, `P@1/5/10`, `MRR`, `col_f1`, `kb_coverage` |
| 3. Per-database breakdown | Same metrics stratified by `db_id` (BIRD-Interact has 22 DBs) |
| 4. Cost and efficiency | Total cost, mean turns, `actual / cost_estimate_usd_per_run` ratio |
| 5. Latency | p50, p95, p99 across tasks |
| 6. Retrieval-vs-generation 2×2 | (agentic only) splits failures into "retrieval miss" vs "generation miss" |
| 7. Calibration | Abstain rate and false-confidence rate |

The `[OFFICIAL — sealed holdout]` badge appears at the top of the
report when `--official` was set (plan §6.6).

### 6.2 The verdicts

`verdicts.jsonl` is one Verdict per line — the schema is
`tasting/harness/schemas/verdict.schema.json` (plan §6.4). For
agentic text-to-SQL, the load-bearing fields are:

```json
{
  "task_id": "solar_panel_1",
  "correct": false,
  "completed": true,
  "retrieval_sufficient": true,
  "scores": {
    "exec_accuracy": 0.0,          // 1.0 if SQL matches gold, 0.0 if wrong, -1.0 if unevaluated
    "exec_accuracy_q2": 0.0,       // q₂ follow-up score (if task has follow_up); absent if no follow_up
    "reward": 0.0,                 // 1.0 if both q₁+q₂ pass, 0.7 if q₁ only, 0.0 otherwise
    "match_kind": 0.0,             // 1.0 exact, 0.75 column-name, 0.5 scalar-projected, 0.0 none
    "sql_exec_error_kind": 0,      // why -1.0 — see below
    "recall_at_5": 1.00,           // 1.0 = all gold KB nodes retrieved in top 5
    "mrr": 0.333,
    "col_f1": 0.42                 // Jaccard on column references in the SQL
  },
  "cost_usd": 0.0932,
  "turns": 5,
  "ms": 19677
}
```

`sql_exec_error_kind` (Wave 8) encodes *why* a task was unevaluated
when `exec_accuracy: -1.0`, so reporters can split infra failures
from real model errors:

| Value | Constant | Meaning |
|---|---|---|
| `0` | `OK` | `exec_accuracy` is a real `0.0` or `1.0` — not unevaluated |
| `1` | `NO_DSN` | `TASTING_DB_DSN` was not set |
| `2` | `CONNECT_FAILED` | psycopg2 raised on connect — Postgres unreachable, wrong port, IPv6 quirk |
| `3` | `GOLD_FAILED` | Gold SQL itself failed against the loaded DB — usually wrong dump or stale schema |
| `4` | `NO_GOLD` | Task has no gold SQL (schema-only task) — expected for some BIRD-Interact subsets |

If most tasks land on `1`, fix `TASTING_DB_DSN`. If most land on `2`,
fix Postgres reachability. If most land on `3`, the dumps loaded
incorrectly — re-run the loader. `4` is benign and expected on a
small fraction of tasks.

### 6.3 The traces

`traces/<task>.jsonl` is the full audit log of the agent loop —
every assistant turn, every tool call, every tool result. Useful
for debugging "why did the agent do that?" Schema:
`tasting/harness/schemas/trace_event.schema.json` (plan §6.3).

---

## 7. Anatomy of a cell

`tasting/cells/example.yaml` is the documented reference cell with
every field annotated. The minimal fields (schema v3):

```yaml
schema_version: 3

cell:
  id: <unique-cell-id>
  label: "Human-readable label"
  task_type: bird-interact              # determines default evaluators + budget policy

  dataset: bird-interact@1.0.0          # registered dataset id (§7.1)
  slice: "selected_database=solar_panel" # null = all tasks
  cost_estimate_usd_per_run: 0.50       # used by reporter cost-vs-estimate

  corpus: <path-to-corpus-dir>          # flat string or null; replaces v2 corpus.source

  engine:                               # the only contract — MCP-only (§7.2)
    id: grep                            # any string; folded into config_hash
    mcp:
      transport: stdio                  # stdio | http
      command: ["python3", "shim.py"]   # for stdio
      env: { TASTING_GREP_CORPUS: "{corpus}" }
    retrieval:
      id_field: id                      # dotted path into each hit; "aliases.0" for Brain
      # exclude_from_scoring: [bash]    # tools that don't count for recall@k
    # canonical_descriptions:           # optional — override shim's tool descriptions
    #   search: "Search the knowledge corpus"
    setup:                              # optional — engine-owned ingestion (plan §7.2)
      mcp: { tool: ontologist, args: { project: "{project}" }, timeout_s: 600 }
    teardown:                           # optional — best-effort cleanup
      mcp: { tool: publish, args: { op: delete-project, project: "{project}" } }
    sidecars:                           # optional — additional direct stdio MCP servers
      - id: user_sim                    # agent sees this as a separate MCP server
        mcp:
          transport: stdio
          command: ["python3", "tasting/baselines/user_sim/shim.py"]
          env:
            TASTING_USERSIM_TASK_FILE: "{TASTING_USERSIM_TASK_FILE}"
      - id: db_exec
        mcp:
          transport: stdio
          command: ["python3", "tasting/baselines/db_exec/shim.py"]
          env:
            TASTING_DB_NAME: "{selected_database}"

  budget_policy: bird_interact_a_interact  # optional — adaptive action-cost budget
  budget_overrides:
    lambda_pat: 3                       # paper default λ_pat; override with --lambda-pat
    b_base: 6                           # paper default B_base; override with --b-base
    subtask_scoped: true                # q₁ and q₂ each get their own fresh B

  runner:                               # omit for retrieval-only
    adapter: claude-agent-sdk
    model: claude-sonnet-4-6
    # max_turns IGNORED when budget_policy is set; SDK cap derived from derive_hard_cap(spec)
    max_budget_usd: 2.00
    system_prompt_template: bird_interact_bash   # → harness/system_prompts/<name>.md
    completion_rate_floor: 0.5

  sql_exec:
    isolation: per_task_savepoint       # per_task_savepoint | per_cell_ephemeral_db

  evaluators: [sql-exec, recall@k, precision@k, mrr, column-f1, cost-and-turns, kb-coverage, calibration]
  reporters: [markdown-leaderboard, json-export]
```

**Mode is derived:** `runner:` present → agentic; absent → retrieval-only. No
`mode:` field needed. **Tools are discovered:** in v3, the harness calls
`tools/list` at runtime — no static `engine.tools` block required.

### 7.1 Sidecars

`engine.sidecars` is an optional list of additional stdio MCP servers exposed
alongside the main engine. Sidecars are **not** wrapped in the canonical-proxy
(their tool descriptions go to the agent verbatim). Use them for:

- **`user_sim`** — the BIRD-Interact user simulator. Exposes `ask_user(question)`.
  The `engine.task_files` config in the cell YAML declares what gets written to
  the per-task JSON file and which env var receives its path (`TASTING_USERSIM_TASK_FILE`).
  The orchestrator writes the file generically — no BIRD-Interact-specific code in the harness.
- **`db_exec`** — direct PostgreSQL access for Management tasks. Exposes
  `execute_sql`, `get_schema`, `get_column_meanings`. `TASTING_DB_NAME` is
  injected per-task from `{selected_database}`, so the agent always targets the
  correct database.

Sidecar command paths are relative to `sauce/` (the repo root), **not** to
`sauce/tasting/` — the runner resolves them against `SAUCE_ROOT` at startup.

Anything in `{...}` is resolved at runtime. Two scopes:

- **Cell-static** (`{corpus.source}`, `{project}`, `{run_id}`,
  `${ENV_VAR}`) — resolved once at cell start. The engine's `env`
  block uses these.
- **Per-task** (`{query}`, `{task_id}`, `{selected_database}`,
  `{difficulty}`, …) — resolved per task. Tool-call `args` use these.

> **Trap.** A cell-static field that contains a per-task placeholder
> (e.g. `corpus: …/{selected_database}`) is unresolvable —
> the engine's env gets the literal `{selected_database}` string and
> the shim indexes nothing. Hardcode the corpus path or use a
> sweep manifest. See [§11 G5](#11-troubleshooting).

Full placeholder rules: plan §8.1 of `plan_V0.md`.

### 7.2 `engine.canonical_descriptions` (optional)

The harness substitutes these strings in place of the engine's own tool
descriptions before passing tools to the LLM. This neutralises "my engine wins
because I named the tool `brilliant_search`" (plan §15 risks). Set it if your
shim's own descriptions are too revealing:

```yaml
engine:
  canonical_descriptions:
    search: "Search the knowledge corpus"
    get: "Fetch the full body of a search result"
```

Omit it to use the shim's own `tools/list` descriptions verbatim.

### 7.3 Adaptive budget (`budget_policy`)

`budget_policy` activates the paper's action-cost-weighted budget
(BIRD-Interact §4.2 / Appendix J). When present at cell root, it governs how
much the agent can do per task, replacing the flat `runner.max_turns` limit.

**Formula:**

```
B = b_base + 2·m_amb + 2·λ_pat
```

where `m_amb` is the number of ambiguities in that specific task
(`|critical_ambiguity| + |non_critical_ambiguity| + |knowledge_ambiguity|`).
Defaults: `b_base=6`, `λ_pat=3`. A task with 4 ambiguities gets B=20; one with
0 gets B=12.

**Action cost tiers (Appendix J):**

| Action | Cost |
|---|---|
| `ask_user` | 2 |
| `execute_sql` | 1 |
| `search_notes`, `get_note`, `get_note_by_alias`, `follow_links`, `bash` | token-aware: 0.5 if input < 1 000 chars AND output < 4 000 chars, else 1.0 |
| submit (run termination) | 3 |

The agent is shown remaining budget each turn via a `[SYSTEM NOTE]` prepended
to the task prompt. When budget runs low (remaining ≤ submit_cost), the note
urges immediate submission.

**SDK hard cap.** `runner.max_turns` is **ignored** when `budget_policy` is
set. The SDK cap is derived as `ceil(B / min_cost) + 2` — a safety net that
lets the action budget govern in practice.

**Per sub-task budget.** When `subtask_scoped: true` (the default), q₁ and q₂
each receive a fresh B computed from their own `m_amb`. This matches the
orchestrator's two-pass structure and keeps each sub-task fairly budgeted.

**CLI overrides.** You can sweep `λ_pat` without editing the cell:

```bash
tasting run --cell bird-interact/brain-agentic --lambda-pat 0 --limit 5
tasting run --cell bird-interact/brain-agentic --lambda-pat 5 --limit 5
```

**Backward compatibility.** Cells without a `budget_policy` field continue to
use `runner.max_turns` as before — no changes needed for non-BIRD-Interact cells.

### 7.4 Evaluator config

Most evaluators are bare strings. A few accept per-cell config —
use the `{id, config}` form:

```yaml
evaluators:
  - sql-exec
  - { id: llm-judge, config: { model: claude-sonnet-4-6, temperature: 0 } }
  - recall@k
```

Per-evaluator config is folded into `config_hash` so two runs with
different judge models are not comparable (correctly).

---

## 8. Writing your own cell

The fastest path: copy the simplest existing cell and change three
things.

### 8.1 Plug in a new engine (most common)

You have an MCP server. You want to run it against BIRD-Interact.

```bash
cp tasting/cells/bird-interact-grep-agentic.yaml \
   tasting/cells/bird-interact-myengine-agentic.yaml
```

Then edit:

| Field | Change to |
|---|---|
| `cell.id` | unique string, e.g. `bird-interact/myengine-agentic` |
| `cell.task_type` | `bird-interact` (or the appropriate task type) |
| `cell.engine.id` | your engine's slug (matters for `resolve_reference`) |
| `cell.engine.mcp.command` (stdio) or `cell.engine.mcp.url` (http) | how to reach your MCP server |
| `cell.engine.mcp.env` | any env vars your shim needs |
| `cell.engine.retrieval.id_field` | dotted path to the canonical ID in each search hit (default: `"id"`; use `"aliases.0"` for Brain) |

In v3, tool names are **not** configured in the cell — the harness discovers
them from `tools/list` at runtime. Your engine just needs to expose a tool
whose name contains "search" for retrieval-only mode.

If your engine uses a different id-space than the BIRD baselines
(e.g. UUIDs not integers), add a branch in
`tasting/harness/task_types/bird_interact.py:resolve_reference`. See
the existing branches for `brain`/`grep`/`bm25` for the pattern.

`tasting validate <your-cell.yaml>` will probe your MCP server and
verify the engine starts cleanly.

### 8.2 Plug in a new dataset

Subclass `tasting/harness/datasets/base.py:Dataset`:

```python
from tasting.harness.datasets.base import Dataset
from tasting.harness.core.models import Gold, Task

class MyDataset(Dataset):
    @property
    def id(self) -> str:
        return "my-dataset@1.0.0"

    def load_tasks(self, slice_expr=None, limit=None):
        for raw in ...:
            yield Task(
                schema_version=1,
                task_id=raw["id"],
                dataset_id=self.id,
                kind="qa",                 # or "text-to-sql", "multi-hop-qa"
                query=raw["question"],
                context={...},
                gold=Gold(answers=[...], references=[...], sql=[...]),
            )

    def resolve_reference(self, ref_id, engine_id=None):
        # bridge dataset id-space to engine id-space; see wixqa.py for the pattern
        return ref_id

    def is_holdout(self, task):
        # 30% deterministic by SHA256(task_id) % 100, or constant False
        return False
```

The module self-registers via `@datasets.register()` at import time. The harness
auto-imports all `.py` files in `harness/datasets/` so no edits to any loader or
`__init__.py` are needed.

### 8.3 What NOT to do

- Don't add an adapter for your engine inside `tasting/`. The
  contract is MCP. If your engine doesn't speak MCP, wrap it in a
  ~50-line shim using `tasting/harness/templates/mcp_shim.py` as
  the template.
- Don't hardcode secrets in the cell. Use `${ENV_VAR}` references
  — they're frozen raw into `runs/<id>/config.json` (verified by
  `tests/test_run_record_secrets.py`).
- Don't put per-task placeholders (`{selected_database}`) inside
  cell-scope fields like the engine `env` block. They won't resolve.

---

## 9. Running a sweep across engines

A sweep manifest runs N cells against the same dataset slice and
emits a head-to-head leaderboard. The canonical example:

```bash
tasting run-sweep \
  --sweep solar-panel-sweep \
  --slice "selected_database=solar_panel" \
  --limit 5
```

`tasting/cells/solar-panel-sweep.yaml` runs BM25 + vector + hybrid
+ Brain (when env vars are set) against the same slice and produces
`runs/sweep_<id>/report.md` — a multi-cell table with one column
per engine.

To add your engine to the sweep, append your cell id to the
manifest's `cells:` list.

---

## 10. The `--official` flag and the sealed holdout

Plan §6.6 — without a sealed holdout, every leaderboard run trains
future submissions and reported numbers inflate over time. So:

- BIRD-Interact ships a **30% deterministic holdout** via
  `SHA256(task_id) % 100 < 30`. The predicate lives in
  `bird_interact.py`, not in YAML — submitters cannot derive which
  tasks are holdout without execution.
- A run is `dataset.official == true` only when the operator passes
  `--official`. Without it, slices that intersect holdout fail with
  `HoldoutAccessError` before any task runs.
- Reporters render `[OFFICIAL — sealed holdout]` and `[dev]` badges
  in `report.md`. The leaderboard refuses to render holdout numbers
  as headline unless `dataset.official == true`.

For learning and development, set `--official` so you can use any
slice. For a leaderboard submission, you'll be gated by an
operator-side authorization layer (v1 service work, not yet shipped).

---

## 11. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `tasting validate` reports `MCP probe: failed — server closed stdout unexpectedly` | Your MCP shim crashed on startup or is missing required env. | Run the shim command manually and watch stderr. Check the cell's `env` block has every var the shim reads. |
| Every `recall_at_*` is 0.0 even though the engine clearly searches | Hit-id space ≠ gold-id space. `Dataset.resolve_reference(ref_id, engine_id)` is the bridge. | Add an `engine_id` branch to the dataset adapter (mirror `wixqa.py` or the BIRD-Interact `_IDENTITY_ENGINES` set). |
| Every `exec_accuracy` is `-1.0` | `sql-exec` declined to score. Read `Verdict.scores.sql_exec_error_kind` to know which kind. | `1` (NO_DSN): `TASTING_DB_DSN` not exported in this shell. `2` (CONNECT_FAILED): use `127.0.0.1` (not `localhost`); confirm `make wait` actually finished; install `psycopg2-binary`. `3` (GOLD_FAILED): the dumps loaded incorrectly — `make wipe && make up && make wait` to re-run the loader against a fresh volume. `4` (NO_GOLD): expected on schema-only tasks; not a bug. |
| `make wait` times out, logs hammer `FATAL: database "root" does not exist` | Upstream init script's wait-loop bug. The `PGDATABASE=postgres` env in `docker-compose.yml` papers over it on a fresh volume. | `make wipe && make up && make wait`. **Only safe to wipe if you haven't loaded custom data.** |
| psycopg2: `server closed the connection unexpectedly` | macOS Docker Desktop IPv6 quirk. `localhost` resolves to `::1` first. | Use `127.0.0.1:55432` in the DSN. |
| `HoldoutAccessError: slice intersects sealed holdout` | Your slice covers tasks the dataset marks holdout. | Either pass `--official`, or refine the slice to exclude holdout. |
| Cell validates but engine env contains literal `{selected_database}` at runtime | You put a per-task placeholder in a cell-scope field. | Hardcode the value in `corpus.source` (e.g. `…/solar_panel`), or split into per-DB cells, or use a sweep manifest. (Smoke test G5 in `20260506_smoke_octopodus_brain_bird_interact.md` and `20260506_smoke_grep_baseline_bird_interact.md`.) |
| Cell validates but agent burns budget without progress | `system_prompt_template` not loaded. | Ensure `tasting/harness/system_prompts/<name>.md` exists. Falls back to no system prompt silently. |
| `--slice "selected_database=solar_panel_M"` returns 0 tasks | `_M` suffix exists only in task IDs (naming convention), not in the `selected_database` context field. All solar_panel tasks have `selected_database = "solar_panel"`. | Use `--slice "selected_database=solar_panel"` for all tasks. Use `--slice "category=Management"` for DM-only runs. |
| Agent calls `AskUserQuestion` and waits for a human reply instead of calling `ask_user` MCP tool | `AskUserQuestion` is a native Claude SDK built-in that intercepts before MCP dispatch. | Ensure `"AskUserQuestion"` is in `disallowed_tools` in the runner (already done in `claude_agent_sdk.py`). If you copy-paste the runner config elsewhere, keep it there. |
| Agent calls the built-in `Agent` sub-agent tool instead of using `get_schema` | Agent SDK's `Agent` tool is available by default; when a required MCP tool fails silently, the model falls back to spawning a sub-agent. | Ensure `"Agent"` is in `disallowed_tools`. Also validate sidecars: probe each manually (see sidecar debug below). |
| Sidecar MCP server fails silently — tools appear missing from agent perspective | Sidecar command paths in the YAML are relative to `sauce/` but the harness was launched from `sauce/tasting/`. Runner resolves paths against `SAUCE_ROOT` automatically, but only for existing files. | Run `python3 tasting/baselines/db_exec/shim.py` manually from `sauce/` root and confirm it responds to `initialize`. Check that the file exists at `sauce/tasting/baselines/db_exec/shim.py`. |
| `db_exec` sidecar errors: `invalid dsn: missing "=" after "postgresql:/solar_panel"` | Old regex-based DSN rewrite mangled the URL separator. Fixed in current `db_exec/shim.py` using `urllib.parse`. | Ensure you have the current version of `tasting/baselines/db_exec/shim.py` which uses `urlparse`/`urlunparse`. |
| `hops_to_all_kb` is always `-1.0` even when `gold_seen = 1.0` | Runner was only populating `retrieved_ids` on the final `result` event, not on individual `tool_result` events. Fixed in `claude_agent_sdk.py`. | Ensure the runner creates `TraceEvent(kind="tool_result", ..., retrieved_ids=event_ids)` — the fix is in the current `claude_agent_sdk.py`. Old runs may still show `-1.0`. |
| Table 1b missing from `report.md` | `tasks_meta.jsonl` not present (run was produced before the orchestrator was updated to write it). | Re-run with the current orchestrator. Old runs can be re-reported by generating a `tasks_meta.jsonl` from `verdicts.jsonl` if needed. |
| All tasks score `exec_accuracy: 0.0` even when `retrieval_sufficient=Y` | Evaluator output-type mismatch or column shape mismatch. Agent may be returning extra narrative columns or the SQL normalization is not stripping ROUND. | Check `match_kind` in verdicts — if it's `0.0` across the board with `rs=Y`, it's a generation issue. See `docs/journals/20260517_bird_interact_brain_agentic_0_5_fix.md` for the full root-cause breakdown. |
| User simulator always returns UNA (refusing every question) | Router routing is too conservative, or `sol_sql` was not in the per-task JSON. | Set `TASTING_USERSIM_DEBUG=1` to audit routing decisions. Confirm `engine.task_files` in the cell YAML includes `sol_sql` in `content_keys`. |

If you hit something not listed: read the most recent
`tasting/docs/20260*_smoke_*.md` doc — those are dated journal
entries from real runs and almost always cover the next gotcha.

---

## 12. Reference

### 12.1 CLI verbs

```
tasting ingest <dataset-name> [--no-fetch-public] [--no-fetch-db] [--no-merge-gt] [--force]
tasting validate <cell-name-or-path>
tasting run --cell <name> [--slice EXPR] [--limit N] [--dry-run] [--official]
tasting run-sweep --sweep <name> [--slice EXPR] [--limit N] [--dry-run] [--official]
tasting import-historical --dataset <id> --from <results_dir>
```

(`python3 -m tasting.harness.cli <verb>` also works if the entry point is not on PATH.)

### 12.2 Environment variables

| Var | Used by | Purpose |
|---|---|---|
| `ANTHROPIC_API_KEY` | `claude-agent-sdk` runner, `llm-judge` evaluator | LLM access |
| `TASTING_DB_DSN` | `sql-exec` evaluator | Base DSN for BIRD-Interact Postgres; per-task path swap |
| `DATABASE_URL` | `sql-exec` (fallback) | Same as above, used if `TASTING_DB_DSN` is unset |
| `TASTING_GREP_CORPUS` | grep shim | Corpus path |
| `TASTING_GREP_SANDBOX` | grep shim | Refuse paths outside this prefix |
| `TASTING_BM25_CORPUS`, `TASTING_BM25_DB_ID` | BM25 shim | Same shape |
| `TASTING_VECTOR_CORPUS` | vector shim | Same shape |
| `TASTING_HYBRID_ALPHA` | hybrid shim | BM25/vector interpolation weight (0..1) |
| `TASTING_LLM_JUDGE_MOCK=1` | `llm-judge` evaluator | Skip API calls in CI/dev |
| `TASTING_USERSIM_TASK_FILE` | `user_sim` sidecar shim | Injected per-task by orchestrator: path to a JSON file with the task's annotated ambiguities. Do not set manually. |
| `TASTING_USERSIM_MOCK=1` | `user_sim` sidecar shim | Skip Haiku routing call; return all annotated clarifications at once. Idealized upper bound — no LLM cost for user sim. |
| `TASTING_USERSIM_DEBUG=1` | `user_sim` sidecar shim | Log router decisions (AMB/LOC/UNA) and chosen clarification to stderr. Useful for auditing why the simulator responded a certain way. |
| `TASTING_DB_NAME` | `db_exec` sidecar shim | Per-task database name injected from `{selected_database}`. Used to rewrite the DSN to the correct database. |
| `BRAIN_PROJECT_ID`, `BRAIN_TOKEN`, `FINCH_TENANT` | Brain HTTP MCP cells | Required only for Brain agentic |

### 12.3 BIRD-Interact cell inventory

| Cell | Mode | Engine | Setup | Notes |
|---|---|---|---|---|
| `bird-interact-grep-retrieval-only` | retrieval-only | grep | none | Cheapest, deterministic, smoke-test friendly |
| `bird-interact-grep-agentic` | agentic | grep | none | Floor for the leaderboard. Uses `hkb_json` corpus (concepts only). |
| `bird-interact-grep-finch-corpus-agentic` | agentic | grep | none | Same questions, richer corpus (concepts + DDL + joins). |
| `bird-interact-grep-solar-panel-md` | retrieval-only | grep | none | Uses `solar-panel-md@1.0.0` dataset (different question set). |
| `bird-interact/grep-retrieval-only` | retrieval-only | grep | none | Cheapest floor — literal substring, deterministic, free |
| `bird-interact/brain-retrieval-only` | retrieval-only | Brain (HTTP MCP) | none | Semantic retrieval control without an agent. Requires Brain env vars. |
| `bird-interact/bash-agentic` | agentic | bash (srt sandbox) + `user_sim` + `db_exec` | none | Scenario (A): Claude + bash + KB + database. System prompt: `bird_interact_bash`. |
| `bird-interact/brain-agentic` | agentic | Brain (HTTP MCP) + `user_sim` + `db_exec` | none | Scenario (B): Claude + Brain + KB + database. System prompt: `bird_interact_agentic`. Full a-Interact protocol. See §5.5. |

### 12.4 File layout

```
tasting/
├── README.md                    ← top-level entry pointer
├── baselines/                   ← MCP shims for engines that don't ship their own
│   ├── grep/shim.py             ← simplest possible engine (the floor)
│   ├── bm25/shim.py             ← classical BM25, pure stdlib
│   ├── vector/shim.py           ← fastembed ONNX
│   ├── hybrid/shim.py           ← BM25 + vector
│   ├── bash/shim.py             ← sandboxed shell (srt-confined to corpus)
│   ├── user_sim/shim.py         ← BIRD-Interact user simulator (ask_user tool; Haiku routing)
│   └── db_exec/shim.py          ← PostgreSQL sidecar (execute_sql, get_schema, get_column_meanings)
├── cells/                       ← experiment configs (one YAML = one cell)
│   ├── bird-interact/
│   │   ├── prompts/
│   │   │   └── bird_interact_agentic.md  ← brain-agentic prompt (cell-local; takes precedence)
│   │   ├── grep-retrieval-only.yaml   ← retrieval floor (free, deterministic)
│   │   ├── brain-retrieval-only.yaml  ← semantic retrieval control
│   │   ├── bash-agentic.yaml          ← scenario (A): bash + KB + DB
│   │   └── brain-agentic.yaml         ← scenario (B): Brain + KB + DB
├── datasets/                    ← canonicalized datasets + sources
│   ├── _sources/                ← gitignored upstream artefacts (see _sources/README.md)
│   │   ├── bird-interact-full/  ← HuggingFace snapshot (fetched by ingest)
│   │   ├── bird-interact-gt/    ← vendor GT bundle (place jsonl here before ingest)
│   │   └── bird-interact-postgres/ ← Postgres dump zip + extracted SQL
│   ├── bird-interact@1.0.0/     ← canonical output (tasks + corpus + manifest)
│   │   ├── tasks.jsonl          ← 600 text-to-SQL tasks
│   │   ├── corpus/
│   │   │   ├── hkb_json/<db>/   ← raw JSON knowledge nodes
│   │   │   └── markdown/<db>/   ← concept-note .md files (bash corpus)
│   │   └── manifest.json
│   ├── solar-panel-md@1.0.0/    ← markdown-conceptnote: 77 files (concepts + DDL)
│   └── transformers/            ← ingestion scripts (one per dataset)
│       ├── bird_interact.py     ← populates _sources/ then bird-interact@1.0.0/
│       └── solar_panel_finch.py ← populates solar-panel-md@1.0.0/
├── docs/                        ← documentation (this directory)
│   ├── README.md                ← docs index
│   ├── plan_V0.md               ← architectural design (the spec)
│   ├── status.md                ← implementation status
│   ├── bird_interact_eval.md    ← THIS DOC — onboarding
│   ├── grep_baseline.md         ← deeper grep-cell runbook
│   ├── octopodus-requirements.md
│   └── 20260506_smoke_*.md      ← dated journal entries from real runs
├── harness/                     ← core platform code
│   ├── core/                    ← models, hashing, placeholders, trace writer
│   ├── datasets/                ← dataset adapters (one file per dataset)
│   ├── engines/                 ← MCP transports (stdio, http)
│   ├── runners/                 ← agentic loop drivers
│   ├── evaluators/              ← scorers (sql-exec, recall@k, …)
│   ├── reporters/               ← report renderers
│   ├── schemas/                 ← JSON Schemas for §6 data shapes
│   ├── system_prompts/          ← shared prompt fallback (for non-cell-specific prompts)
│   │   └── bird_interact_bash.md   ← bash-agentic prompt
│   ├── templates/mcp_shim.py    ← ~50-line MCP shim starter
│   └── cli.py                   ← the four CLI verbs
├── runs/                        ← run artifacts (gitignored)
│   └── run_<id>/
│       ├── verdicts.jsonl       ← primary — one verdict per task
│       ├── tasks_meta.jsonl     ← category/difficulty_tier/db_id per task
│       ├── traces/<task>.jsonl  ← full agent turn log
│       ├── report.md            ← leaderboard
│       └── config.json          ← frozen cell snapshot
├── scripts/
│   └── bird-interact-db/        ← Postgres docker-compose stack
└── tests/                       ← 200+ unit tests
```

### 12.5 Going further

- **Architectural deep-dive:** `tasting/docs/plan_V0.md` — the canonical
  spec. Sections §3 (MCP-only thesis), §6 (data shapes), §7 (plug-in
  surfaces), §8 (Cell manifest) are the load-bearing reading.
- **What's shipped vs what's pending:** `tasting/docs/status.md`.
- **Real-world failure journals:** `tasting/docs/20260506_smoke_*.md`
  — read at least the most recent one before going to production.
- **Plug a new dataset:** read `tasting/harness/datasets/wixqa.py`
  as the cleanest reference adapter (78 LOC).
- **Plug a new evaluator:** read `tasting/harness/evaluators/recall_at_k.py`
  (35 LOC, exercises the `resolve_reference` plug-in).
