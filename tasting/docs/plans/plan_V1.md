# Tasting V1 — Product System Design

> **Status:** Draft
> **Author:** erkan.turut@collibra.com
> **Date:** 2026-05-26

---

## 1. What Tasting Is

Tasting is a company-internal eval system for testing Context Engines (MCP servers) against industry benchmarks. It must be:

- **Independent of what it evaluates** — variance in scores must come only from changes to the Context Engine, not from Tasting changes
- **CLI only** (no UI)
- **Reproducible** — same configuration → same infrastructure state → re-run produces a score within a declared variance band

The cardinal rule: **Tasting never reimplements benchmark evaluation logic.** It uses the benchmark provider's own evaluator code, run locally. Tasting-owned adapters do format translation only, never scoring.

---

## 2. What Changes from V0

V0 defined a general-purpose eval harness where Tasting owned the entire evaluation stack: datasets, evaluators, runners, reporters, and a service API. This worked for running our own engines against benchmarks we controlled, but introduced two structural problems:

1. **Tasting reimplemented benchmark evaluators.** BIRD-Interact eval logic, τ²-bench pass/fail logic, and others were re-written inside Tasting. Any drift from the upstream evaluator means scores are not comparable to published results. Every upstream update requires a Tasting change.

2. **Benchmark-specific code lived in the harness.** Dataset loaders, schema adapters, and evaluator branches were all benchmark-specific code inside the harness runner. Adding a new benchmark required touching the harness.

V1 eliminates both problems with a single structural move: **benchmark packages**. Each supported benchmark ships as a self-contained directory containing its own infrastructure definition, vendored evaluator code at a pinned commit, and a format-translation script. The harness stays generic. Tasting never writes evaluation logic again.

---

## 3. Three-Layer Architecture

```
┌─────────────────────────────────────────────────────────────┐
│  BENCHMARK PACKAGE                                          │
│  (per benchmark: infra def, vendored eval code,             │
│   submission formatter, dataset slices, contract spec)      │
└──────────────────────────┬──────────────────────────────────┘
                           │ defines contract / provides eval
┌──────────────────────────▼──────────────────────────────────┐
│  TASTING CORE                                               │
│  Infra Orchestrator → Harness Runner → Trace Store          │
│  → Submission Formatter → Evaluator Runner → Reporter       │
└──────────────────────────┬──────────────────────────────────┘
                           │ MCP calls + compliance declaration
┌──────────────────────────▼──────────────────────────────────┐
│  ENGINE (user-owned)                                        │
│  MCP server + tasting.engine.yaml compliance file           │
└─────────────────────────────────────────────────────────────┘
```

Tasting Core is generic. Benchmark Packages are versioned and vendored. Engines are user-owned. The interfaces between layers are narrow, versioned, and enforced at startup.

---

## 4. Benchmark Package Specification

All benchmark packages live under `tasting/benchmarks/<name>@<version>/`. The directory structure is canonical:

```
benchmarks/
  bird-interact@1.0.0/
    benchmark.yaml          # package metadata
    infra/
      docker-compose.yml    # infrastructure definition
      seed.sh               # idempotent dataset seeder
      <sidecar>/            # optional: benchmark-provided MCP tool shims
        shim.py
    eval/
      pyproject.toml        # deps + pinned Python version
      <vendored eval code>  # benchmark provider's evaluator, pinned commit
    slices.yaml             # available dataset slices
    contract.yaml           # engine compliance requirements
    formatter.py            # format_submission(trace, task_metadata) -> dict
```

### 4.1 `benchmark.yaml`

```yaml
name: bird-interact
version: "1.0.0"
family: text-to-sql
description: "BIRD-Interact: Interactive text-to-SQL benchmark with knowledge base retrieval"
eval_commit: "a3f7c92"          # pinned commit of vendored eval code
supported_slices:
  - solar_panel
  - all
required_engine_roles:
  - retrieval
budget_policy:
  max_turns: 20
  max_cost_usd: 1.0
provided_tools:
  - id: db_exec
    command: ["python3", "infra/db_exec/shim.py"]
    env:
      TASTING_DB_DSN: "postgresql://root:123123@127.0.0.1:55432/postgres"
      TASTING_DB_NAME: "${TASTING_DB_NAME}"
  - id: user_sim
    command: ["python3", "infra/user_sim/shim.py"]
    task_data_path_env: TASTING_USERSIM_TASK_FILE
```

`family` groups benchmarks for reporting purposes. `eval_commit` is the canonical reference for reproducibility — upgrading the evaluator is a new package version.

`required_engine_roles` lists only roles the engine must provide. SQL execution for BIRD-Interact is handled by a benchmark-provided sidecar (`db_exec`) — see §4.8. Only `retrieval` is required from the engine.

### 4.2 `infra/docker-compose.yml`

Standard Docker Compose format. Defines all infrastructure the benchmark needs: databases, mock services, seed containers. Tasting uses this verbatim via `docker compose up -d`. No modifications.

### 4.3 `infra/seed.sh`

Shell script. Idempotent — running it twice produces the same state. Seeds the benchmark dataset into the infrastructure. Exits 0 on success.

Tasting computes an infra state hash from the compose file, seed script, and dataset files. This hash appears in every run report and is the basis for reproducibility claims about infrastructure.

### 4.4 `eval/`

The benchmark provider's evaluator code, vendored at the commit pinned in `benchmark.yaml`. Tasting never pulls new versions automatically. Upgrading the evaluator means creating a new package version.

`eval/pyproject.toml` pins both Python version and all dependencies:

```toml
[project]
requires-python = ">=3.10,<3.11"
dependencies = [
  "func-timeout==4.3.5",
  "psycopg2-binary==2.9.9",
  ...
]
```

Tasting manages a `uv`-isolated venv per benchmark package. Conflicting dependencies across benchmarks are structurally impossible.

### 4.5 `slices.yaml`

```yaml
slices:
  solar_panel:
    description: "Single-domain solar panel energy data"
    task_count: 42
    db_ids: [solar_panel]
  all:
    description: "Full benchmark, all domains"
    task_count: 1534
    db_ids: [solar_panel, financial, academic, ...]
```

### 4.6 `contract.yaml`

Declares what an engine must expose to run this benchmark. Tasting validates the engine's `tasting.engine.yaml` against this at startup, before any infrastructure comes up.

Roles listed here are **engine requirements only** — benchmark-provided tools (§4.8) do not appear in this file. A benchmark that provides its own SQL executor still only contracts the engine for retrieval.

```yaml
# BIRD-Interact: only retrieval is required from the engine.
# SQL execution, schema introspection, and user simulation are
# provided by the benchmark's db_exec and user_sim sidecars (§4.8).
required_roles:
  retrieval:
    description: "A tool that retrieves knowledge base items by query"
    required_output_fields:
      - knowledge_id_field   # must be declared in engine yaml
```

### 4.7 `formatter.py`

The only code Tasting writes per benchmark. A pure function that translates a trace into the benchmark's native submission format.

```python
def format_submission(trace: dict, task_metadata: dict) -> dict:
    """
    Pure function. Same trace + task_metadata → same submission, always.
    No evaluation logic. Format translation only.
    """
    ...
```

The formatter has no access to ground truth. It cannot score. It can only reshape the trace into whatever format the benchmark evaluator expects. `task_metadata` carries the benchmark's own task fields (e.g. `sol_sql`, `conditions`) that the upstream evaluator requires in the submission file — the formatter copies them through verbatim without interpreting them.

`formatter.py` has 100% test coverage. Because it is a pure function with a fixed interface, testing is straightforward.

### 4.8 `provided_tools` (benchmark-provided MCP sidecars)

Benchmarks may ship their own MCP tool servers as sidecars. These are declared in `benchmark.yaml` under `provided_tools` and started by Tasting Core alongside the engine for every run. The agent's tool surface is the union of engine tools and benchmark-provided tools.

**When to use `provided_tools`:** when the benchmark needs a controlled execution environment that must not vary with the engine. Examples:

- `db_exec` (BIRD-Interact) — exposes `execute_sql`, `get_schema`, `get_column_meanings` against the seeded Postgres database. All SQL execution happens here, inside SAVEPOINTs that roll back automatically, so the evaluation state is never polluted by trial-and-error queries.
- `user_sim` (BIRD-Interact) — exposes `ask_user`, a user simulator seeded with the task's expected clarification answers. It is respawned fresh per task via `task_data_path_env`.

**Persistence:**
- If a tool entry has no `task_data_path_env`, it is started once and shared across all tasks in the run (e.g. `db_exec`).
- If a tool entry has `task_data_path_env`, Tasting writes the current task metadata to a temp file, exports the env var, and starts a fresh sidecar per task (e.g. `user_sim`).

**Why this design:** separating benchmark infrastructure from engine tools means the engine only needs to implement what it actually does (retrieval). The benchmark controls the execution environment without placing implementation burden on every engine author. Scores across engines are comparable because all engines hit the same SQL execution layer.

---

## 5. Engine Contract

Engine authors provide a `tasting.engine.yaml` alongside their MCP server. This is the engine's compliance declaration.

```yaml
engine:
  name: "my-context-engine"
  version: "0.2.1"
  mcp_server_url: "http://localhost:3000/mcp"
  tools:
    retrieval:
      tool_name: "search_knowledge"
      knowledge_id_field: "result.knowledge_id"
```

`knowledge_id_field` is a dotted path into the tool's JSON response. Tasting extracts the knowledge ID from each retrieval call using this path. This is the field that drives `retrieval_recall@k` scoring.

**What the engine must provide vs. what the benchmark provides:**
The engine only needs to declare roles listed in the benchmark's `contract.yaml`. Benchmark-provided tools (§4.8) — SQL execution, user simulation, schema introspection — are started by Tasting Core and do not appear in `tasting.engine.yaml`.

Tasting validates the engine declaration against `contract.yaml` before any run starts. Failure is immediate and explicit:

```
Error: engine compliance check failed for bird-interact@1.0.0
  - Required role 'retrieval' declared but knowledge_id_field missing

Fix: add the missing role declarations to ./tasting.engine.yaml
```

---

## 6. Tasting Core Components

### 6.1 Infra Orchestrator

Manages benchmark infrastructure lifecycle.

**Responsibilities:**
- Read `infra/docker-compose.yml` from the benchmark package
- Run `docker compose up -d` and wait for health checks
- Run `infra/seed.sh`
- Compute infra state hash: `SHA256(compose_file_bytes || seed_script_bytes || sorted_dataset_file_hashes)`
- Record the hash in the run report
- Run `docker compose down` on completion (configurable: `--keep-infra` skips teardown)

The infra state hash is deterministic given the same files. If two runs share the same hash, their infrastructure was identical. If they differ, the reporter flags this when diffing runs.

### 6.2 Harness Runner

Generic agent loop. Contains no benchmark-specific logic.

**Per-task loop:**
1. Read task from benchmark package's task list
2. Build the agent's tool surface: engine tools + benchmark-provided sidecar tools (§4.8). The agent sees a unified namespace — it does not distinguish engine tools from benchmark tools.
3. Call tools following the benchmark's task instructions
4. Capture a `TastingTrace` with every MCP call recorded
5. Respect budget policy from `benchmark.yaml` (`max_turns`, `max_cost_usd`)
6. Write trace to `~/.tasting/runs/<run-id>/traces/<task-id>.json`

The runner reads task format from the benchmark package's task schema. It does not know what BIRD-Interact is, what τ²-bench is, or how any specific benchmark's turns should proceed. It follows instructions from the task object.

Every MCP call is recorded with full fidelity: tool name, input, output, latency, timestamp, and any knowledge IDs extracted via `knowledge_id_field`.

### 6.3 Submission Formatter

Calls `formatter.py:format_submission(trace)` for each completed trace. Produces a benchmark-native submission object ready for the evaluator.

The formatter runs in-process. It is a pure function call, not a subprocess. The submission object is passed directly to the Evaluator Runner.

### 6.4 Evaluator Runner

Calls the benchmark's vendored evaluator via subprocess, inside the benchmark's `uv`-isolated venv.

```
uv run --project benchmarks/bird-interact@1.0.0/eval \
    python -m bird_interact.evaluate \
    --submission submission.json \
    --ground-truth ground_truth.json
```

The evaluator runner:
- Passes the formatted submission and ground truth to the evaluator
- Captures stdout/stderr
- Parses the evaluator's output into Tasting's common `Verdict` schema
- Never interprets the evaluator's logic — it only reads the output

If the evaluator crashes or produces unparseable output, the task result is `error` with the full stderr captured. The run continues; a single task failure does not abort the run.

### 6.5 Tasting Evaluators (Additive Layer)

These run on top of benchmark evaluators, against the `TastingTrace`. They are additive — they do not replace or override the benchmark evaluator's scores.

| Evaluator | Description | Input |
|---|---|---|
| `retrieval_recall@k` | Recall of ground-truth knowledge IDs in top-k retrieval calls | Trace `knowledge_ids_returned` vs benchmark-provided gold IDs |
| `cost_and_turns` | Token cost and turn count from trace | Trace `token_cost`, turn count |
| `latency_percentiles` | p50/p95/p99 of MCP call latencies | Trace `latency_ms` per call |

These metrics are available for all benchmarks without any benchmark-specific code.

`retrieval_recall@k` requires the benchmark package to provide ground-truth knowledge IDs per task. If a benchmark does not have them, the metric is omitted from the report without error.

### 6.6 Reporter

Aggregates all verdicts and Tasting metrics into a Run Report.

**Storage:** `~/.tasting/runs/<run-id>/report.json`

**Run report contents:**
- `run_id`, `timestamp`
- `benchmark` name and version
- `engine_declaration` snapshot (copy of `tasting.engine.yaml` at run time)
- `infra_state_hash`
- `slice` used
- Per-task results (verdict + Tasting metrics)
- Aggregate metrics
- `variance_declaration`: which metrics are `deterministic` vs `stochastic`

The variance declaration is populated from the benchmark package's declared variance profile. Metrics that involve LLM judges are marked `stochastic`. SQL execution accuracy is `deterministic`. This makes delta interpretation explicit when diffing runs.

**CLI diff output:**

```
$ tasting run diff run-abc123 run-def456

Benchmark:  bird-interact@1.0.0 / solar_panel slice
Engine:     my-context-engine v0.2.1 → v0.3.0
Infra hash: 9f3a1b... (unchanged)

                          run-abc123   run-def456   delta
─────────────────────────────────────────────────────────
exec_accuracy            [det]  0.612       0.684   +0.072  ▲
retrieval_recall@5       [det]  0.441       0.523   +0.082  ▲
latency_p95_ms           [det]  4210        2890    -1320   ▲
cost_usd_per_task        [det]  0.042       0.039   -0.003  ▲
judge_correct            [sto]  0.71        0.74    +0.03   (stochastic — rerun to confirm)

Regressions: none
```

---

## 7. Run Lifecycle

```
tasting run \
  --benchmark bird-interact@1.0.0 \
  --slice solar_panel \
  --engine ./tasting.engine.yaml \
  [--keep-infra] [--tasks 10] [--seed 42]
```

### Step 1: Validate

- Parse `tasting.engine.yaml`
- Load `contract.yaml` from the benchmark package
- Validate engine declaration against contract
- Fail fast with a clear error message if any required role is missing or malformed
- No infrastructure is started until validation passes

### Step 2: Provision

- Infra Orchestrator reads `infra/docker-compose.yml`
- Runs `docker compose up -d`
- Waits for container health checks (timeout: 120s by default)
- Runs `infra/seed.sh`
- Computes and records `infra_state_hash`

### Step 3: Run

- Harness Runner loads task list for the specified slice
- If `--tasks N` specified, takes first N tasks (deterministic order; `--seed` controls shuffle if desired)
- For each task: agent loop → MCP calls → TastingTrace captured
- Progress printed to stdout: `[23/42] solar_panel_23 ✓ (4.2s, 6 turns, $0.038)`

### Step 4: Format

- Submission Formatter calls `formatter.py:format_submission(trace)` for each trace
- Produces benchmark-native submission objects

### Step 5: Evaluate

- Evaluator Runner calls the vendored evaluator for each submission
- Tasting evaluators (`retrieval_recall@k`, `cost_and_turns`, `latency_percentiles`) run against traces
- Results merged into per-task `Verdict` objects

### Step 6: Report

- Verdicts aggregated into Run Report
- Report written to `~/.tasting/runs/<run-id>/report.json`
- Summary table printed to stdout

### Step 7: Teardown

- `docker compose down` unless `--keep-infra` was set
- Teardown failure is a warning, not an error — the run is already complete

---

## 8. CLI Design

```
tasting benchmark list
    List all supported benchmarks and versions.

tasting benchmark info <name>[@version]
    Show benchmark metadata: contract, slices, infra requirements, eval commit.

tasting benchmark setup <name>@<version>
    Pull eval code at pinned commit, create uv venv, validate docker is available.
    Idempotent — safe to re-run.

tasting run \
  --benchmark <name>@<version> \
  --engine <path-to-tasting.engine.yaml> \
  [--slice <slice-name>] \
  [--tasks <n>] \
  [--seed <int>] \
  [--keep-infra]
    Main eval command. See §7 for full lifecycle.

tasting run ls
    List past runs with timestamp, benchmark, slice, and aggregate score.

tasting run show <run-id>
    Print full run report for one run.

tasting run diff <run-id-a> <run-id-b>
    Compare two runs. Highlight regressions. Label deterministic vs stochastic metrics.

tasting engine validate \
  --benchmark <name>@<version> \
  --engine <path-to-tasting.engine.yaml>
    Dry-run contract check. No infrastructure started. Prints pass/fail per required role.
```

All commands that require a benchmark package first check whether `tasting benchmark setup` has been run for that version. If not, they print a clear error:

```
Error: benchmark package bird-interact@1.0.0 not set up.
Run: tasting benchmark setup bird-interact@1.0.0
```

---

## 9. Python Environment Isolation

Each benchmark package's evaluator runs in its own `uv`-managed virtual environment. The venv is created from the benchmark's `eval/pyproject.toml` on first use and cached under `~/.tasting/envs/<benchmark>@<version>/`.

Why `uv`: fast venv creation (under 10 seconds for most benchmarks), deterministic resolution from lockfiles, supports per-project Python version pinning.

**Conflict isolation in practice:**

| Benchmark | Python | Key deps |
|---|---|---|
| BIRD-Interact | 3.10.x | psycopg2 2.9.9, func-timeout 4.3.5 |
| τ²-bench | 3.11.x | tau2-eval, different DB clients |
| Beaver | 3.10.x | Potentially overlapping but pinned separately |
| Spider 2.0 | 3.9.x | Complex dep tree; isolated cleanly |

Each package's venv is self-contained. Tasting Core itself runs in its own environment (the `tasting` package's own `pyproject.toml`). The evaluator is always invoked via `uv run --project <eval-dir>`, never via the global Python.

---

## 10. Reproducibility Model

A run is reproducible if the following are identical across two runs:

| Factor | How captured |
|---|---|
| Benchmark package version | `benchmark` field in run report |
| Benchmark evaluator commit | `eval_commit` in `benchmark.yaml`, part of package version |
| Infra state | `infra_state_hash` in run report |
| Engine declaration | `engine_declaration` snapshot in run report |
| Slice and task IDs | `slice` + task ordering + `seed` in run report |
| Python evaluator env | Locked by `eval/pyproject.toml` + uv lockfile |

**Variance sources Tasting declares but does not eliminate:**

- LLM judge calls inside benchmark evaluators (non-deterministic by nature — `stochastic` in variance declaration)
- Engine-side non-determinism (engine author's responsibility — flagged if `engine.version` differs between runs)

The `variance_declaration` in every run report labels each metric explicitly. Engineers know which deltas are signal and which are noise without having to reason about it.

---

## 11. Canonical User Flow (Leo's Scenario)

1. Leo builds a Context Engine MCP server running at `localhost:3000/mcp`
2. He writes `tasting.engine.yaml` declaring his retrieval tool and `knowledge_id_field`
3. He runs `tasting benchmark setup bird-interact@1.0.0` — Tasting creates the uv venv and checks docker is available
4. He ingests the BIRD-Interact domain knowledge into his engine (using his engine's own UI or CLI — Tasting does not touch this)
5. He runs `tasting engine validate --benchmark bird-interact@1.0.0 --engine ./tasting.engine.yaml` to confirm compliance
6. He runs `tasting run --benchmark bird-interact@1.0.0 --slice solar_panel --engine ./tasting.engine.yaml --tasks 10`
7. Tasting spins up Postgres, seeds BIRD-Interact data, runs 10 tasks, evaluates with BIRD-Interact's own evaluator plus Tasting retrieval metrics
8. He gets a run report: per-task traces, BIRD-Interact exec_accuracy, retrieval_recall@k, cost, latency
9. He improves his engine and re-runs the same command — gets a new run ID
10. He runs `tasting run diff <old-run-id> <new-run-id>` to see what improved and what regressed

Nothing in Tasting changes between step 9 and step 10. Score variance comes only from the engine.

---

## 12. What Gets Removed from V0

V0 shipped evaluation logic inside the harness for BIRD-Interact and τ²-bench. V1 replaces all of it.

| V0 component | V1 replacement |
|---|---|
| Reimplemented BIRD-Interact SQL eval logic | Vendored `eval/` in `bird-interact@1.0.0` package |
| Reimplemented τ²-bench pass/fail logic | Vendored `eval/` in `tau2@1.0.0` package |
| Benchmark-specific branches in harness runner | Generic harness + benchmark package task schema |
| Shared Python environment across all benchmarks | Per-benchmark `uv` venv |
| V0 cell YAML `evaluators` list | Benchmark package `contract.yaml` + `formatter.py` |

The V0 evaluators (`sql-exec`, `exact-match`, `llm-judge`, `recall@k`, etc.) that reimplement benchmark scoring logic are deprecated. The Tasting evaluators that are additive (`retrieval_recall@k`, `cost_and_turns`, `latency_percentiles`) are retained and generalized.

---

## 13. Supported Benchmarks (Initial Set)

| Benchmark | Family | Engine requirement | Benchmark-provided tools |
|---|---|---|---|
| BIRD-Interact@1.0.0 | text-to-sql | `retrieval` role | `db_exec` (execute_sql, get_schema, get_column_meanings), `user_sim` (ask_user) |
| τ²-bench@1.0.0 | agentic tool-use | `tool_use` role | TBD |
| Beaver@1.0.0 | QA over structured data | `retrieval` role | None planned |
| Spider 2.0@1.0.0 | text-to-sql | `retrieval` role | TBD; complex deps need careful env isolation |

Each is a separate package directory. Adding a new benchmark is entirely additive — no harness code changes required.

---

## 14. Phasing

### Phase 0 — Schemas and Interfaces (1 week)

Define all interfaces before writing any implementation. Nothing ships without a schema.

**Deliverables:**
- `TastingTrace` JSON schema (versioned, `schema_version: 1`)
- Benchmark package directory structure spec (this document)
- `tasting.engine.yaml` spec
- `format_submission(trace) -> BenchmarkSubmission` interface definition
- `Verdict` schema (common output of any evaluator run)
- `RunReport` schema

**Done when:** All schemas are in `tasting/schemas/` with JSON Schema validation. A schema validator CLI (`tasting schema validate`) can validate any artifact against its schema.

### Phase 1 — First Benchmark End-to-End (BIRD-Interact) (3 weeks)

One benchmark, fully working, end-to-end.

**Deliverables:**
- Benchmark package `bird-interact@1.0.0`: `benchmark.yaml`, `infra/docker-compose.yml`, `seed.sh`, `slices.yaml`, `contract.yaml`
- Vendored BIRD-Interact eval code at pinned commit, `eval/pyproject.toml`
- `formatter.py` for BIRD-Interact (100% test coverage)
- Infra Orchestrator (docker-compose lifecycle + infra state hash)
- Harness Runner (generic agent loop, MCP calls, TastingTrace capture)
- Evaluator Runner (subprocess via `uv run`, verdict parsing)
- Tasting evaluators: `retrieval_recall@k`, `cost_and_turns`
- Reporter: JSON run report + CLI summary table
- CLI: `tasting run`, `tasting run diff`, `tasting engine validate`

**Done when:** `tasting run --benchmark bird-interact@1.0.0 --slice solar_panel --engine ./tasting.engine.yaml` completes end-to-end and produces scores that match the benchmark's published evaluator output on the same submissions.

### Phase 2 — Second Benchmark + Stability (3 weeks)

Prove the benchmark package abstraction works for a second benchmark with different requirements.

**Deliverables:**
- Benchmark package `tau2@1.0.0` (different Python version, different infra)
- `tasting benchmark setup`, `tasting benchmark list`, `tasting benchmark info` commands
- `latency_percentiles` Tasting evaluator
- Infra state hash included in all run reports
- `variance_declaration` in run reports (deterministic vs stochastic labels per metric)
- `--tasks N` smoke test mode

**Done when:** `tasting run --benchmark tau2@1.0.0` works with zero changes to harness runner code. Two benchmarks run with isolated Python environments that do not conflict.

### Phase 3 — Remaining Benchmarks + Contribution Guide (4 weeks)

Complete the initial benchmark set. Document the contribution path.

**Deliverables:**
- Benchmark package `beaver@1.0.0`
- Benchmark package `spider2@1.0.0` (complex dep tree — validates env isolation robustness)
- `tasting run ls` and `tasting run show` commands
- Empirical variance band documentation per benchmark (from repeated runs)
- Contribution guide: how to add a new benchmark package (no harness changes required)

**Done when:** All four benchmarks run cleanly. An engineer unfamiliar with Tasting internals can add a fifth benchmark by following the contribution guide, touching only files under `benchmarks/`.

---

## Appendix A — TastingTrace JSON Schema

Schema version: `1`

```json
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "title": "TastingTrace",
  "type": "object",
  "required": ["schema_version", "task_id", "benchmark", "engine_declaration", "turns", "final_answer", "token_cost", "duration_ms"],
  "properties": {
    "schema_version": { "type": "integer", "const": 1 },
    "task_id": { "type": "string" },
    "benchmark": {
      "type": "string",
      "description": "benchmark name@version, e.g. bird-interact@1.0.0"
    },
    "engine_declaration": {
      "type": "object",
      "description": "Full copy of tasting.engine.yaml at run time"
    },
    "turns": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["turn_index", "role"],
        "properties": {
          "turn_index": { "type": "integer" },
          "role": { "type": "string", "enum": ["harness", "engine"] },
          "mcp_calls": {
            "type": "array",
            "items": {
              "type": "object",
              "required": ["tool", "input", "output", "latency_ms"],
              "properties": {
                "tool": { "type": "string" },
                "input": { "type": "object" },
                "output": { "type": "object" },
                "latency_ms": { "type": "integer" },
                "timestamp_ms": { "type": "integer" },
                "knowledge_ids_returned": {
                  "type": "array",
                  "items": { "type": "string" },
                  "description": "IDs extracted via engine_declaration.tools.retrieval.knowledge_id_field"
                }
              }
            }
          },
          "agent_output": { "type": "string" }
        }
      }
    },
    "final_answer": { "type": "string" },
    "token_cost": {
      "type": "object",
      "properties": {
        "input_tokens": { "type": "integer" },
        "output_tokens": { "type": "integer" },
        "cost_usd": { "type": "number" }
      }
    },
    "duration_ms": { "type": "integer" }
  }
}
```

**Example instance:**

```json
{
  "schema_version": 1,
  "task_id": "solar_panel_1",
  "benchmark": "bird-interact@1.0.0",
  "engine_declaration": {
    "engine": {
      "name": "my-context-engine",
      "version": "0.2.1",
      "mcp_server_url": "http://localhost:3000/mcp",
      "tools": {
        "retrieval": {
          "tool_name": "search_knowledge",
          "knowledge_id_field": "result.knowledge_id"
        }
        // sql_execution omitted — BIRD-Interact provides it via db_exec sidecar (§4.8)
      }
    }
  },
  "turns": [
    {
      "turn_index": 0,
      "role": "harness",
      "mcp_calls": [
        {
          "tool": "search_knowledge",
          "input": { "query": "Which plants underperformed in Q3?", "limit": 5 },
          "output": {
            "results": [
              { "result": { "knowledge_id": "kb_042" }, "title": "Plant performance thresholds" },
              { "result": { "knowledge_id": "kb_107" }, "title": "Q3 reporting definitions" }
            ]
          },
          "latency_ms": 142,
          "timestamp_ms": 1716757821000,
          "knowledge_ids_returned": ["kb_042", "kb_107"]
        }
      ],
      "agent_output": "Based on the knowledge base, I'll query for underperforming plants..."
    },
    {
      "turn_index": 1,
      "role": "harness",
      "mcp_calls": [
        {
          "tool": "execute_sql",
          "input": { "sql": "SELECT plant_id, efficiency FROM plants WHERE quarter = 'Q3' AND efficiency < 0.75" },
          "output": { "rows": [["plant_003", 0.61], ["plant_017", 0.58]] },
          "latency_ms": 89,
          "timestamp_ms": 1716757822000,
          "knowledge_ids_returned": []
        }
      ],
      "agent_output": "Plants 003 and 017 underperformed in Q3."
    }
  ],
  "final_answer": "Plants 003 and 017 underperformed in Q3 with efficiencies of 0.61 and 0.58 respectively.",
  "token_cost": {
    "input_tokens": 2847,
    "output_tokens": 312,
    "cost_usd": 0.038
  },
  "duration_ms": 3200
}
```

---

## Appendix B — `tasting.engine.yaml` Spec

The engine compliance declaration. Lives alongside the engine's MCP server. Authored by the engine developer.

```yaml
engine:
  name: string                  # human-readable engine name
  version: string               # semver

  mcp_server_url: string        # URL of the running MCP server
                                # (http://localhost:PORT/mcp for HTTP transport)

  tools:
    retrieval:                  # REQUIRED if any benchmark requires this role
      tool_name: string         # exact name of the MCP tool
      knowledge_id_field: string  # dotted path into tool response JSON
                                  # e.g. "result.knowledge_id" or "hits[0].id"

    sql_execution:              # Only if a benchmark requires it AND does not provide
                                # its own db_exec sidecar (§4.8). BIRD-Interact uses a
                                # benchmark-provided sidecar — engines for that benchmark
                                # do NOT declare this role.
      tool_name: string         # exact name of the MCP tool
      result_field: string      # dotted path to query result rows (optional)

    # Additional roles as required by specific benchmarks:
    # tool_use:
    #   tool_name: string
```

**Validation rules enforced at startup:**

- `name` and `version` must be present and non-empty
- `mcp_server_url` must be a valid URL
- Each declared tool role must have `tool_name`
- `knowledge_id_field` is required on `retrieval` role if `retrieval` is declared
- No additional properties allowed at any level (strict schema)

**Field resolution for `knowledge_id_field`:**

Given `knowledge_id_field: "result.knowledge_id"`, Tasting extracts:

```python
import jmespath
ids = [jmespath.search("result.knowledge_id", call_output)]
```

Array paths are supported: `"hits[*].id"` extracts all IDs from an array of hits.

---

## Appendix C — Benchmark Package Directory Structure

```
benchmarks/
  <name>@<version>/
    benchmark.yaml            # REQUIRED
    infra/
      docker-compose.yml      # REQUIRED
      seed.sh                 # REQUIRED (must be idempotent, exit 0)
      .env.example            # OPTIONAL — documents required env vars
    eval/
      pyproject.toml          # REQUIRED — pins Python version + all deps
      uv.lock                 # REQUIRED — deterministic dep resolution
      <eval source files>     # REQUIRED — vendored at eval_commit
    slices.yaml               # REQUIRED
    contract.yaml             # REQUIRED
    formatter.py              # REQUIRED
    tests/
      test_formatter.py       # REQUIRED — 100% coverage of formatter.py
      fixtures/               # sample traces for formatter tests
```

**Naming convention:** `<name>` is lowercase-hyphenated, matches `benchmark.yaml:name`. `<version>` is semver with no `v` prefix.

**Versioning policy:** A new version is required whenever:
- The vendored eval code changes (new `eval_commit`)
- `infra/docker-compose.yml` or `seed.sh` changes (changes `infra_state_hash`)
- `contract.yaml` changes (breaks existing engine declarations)
- `formatter.py` changes (changes submission format)

`slices.yaml` changes that only add new slices do not require a new version.

---

## Appendix D — Verdict Schema

The common output format produced by parsing any benchmark evaluator's output, merged with Tasting evaluator scores.

```json
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "title": "Verdict",
  "type": "object",
  "required": ["schema_version", "task_id", "benchmark", "run_id", "status"],
  "properties": {
    "schema_version": { "type": "integer", "const": 1 },
    "task_id": { "type": "string" },
    "benchmark": { "type": "string" },
    "run_id": { "type": "string" },
    "status": {
      "type": "string",
      "enum": ["scored", "error", "skipped"],
      "description": "'scored' = evaluator ran and produced scores; 'error' = evaluator crashed; 'skipped' = task excluded by slice filter"
    },
    "error_message": {
      "type": ["string", "null"],
      "description": "Evaluator stderr or error description when status = error"
    },

    "benchmark_scores": {
      "type": "object",
      "description": "Raw scores from benchmark's own evaluator. Keys are benchmark-defined.",
      "additionalProperties": { "type": "number" }
    },

    "tasting_scores": {
      "type": "object",
      "description": "Scores from Tasting evaluators. Keys are standardized.",
      "properties": {
        "retrieval_recall_at_1": { "type": ["number", "null"] },
        "retrieval_recall_at_5": { "type": ["number", "null"] },
        "retrieval_recall_at_10": { "type": ["number", "null"] },
        "cost_usd": { "type": ["number", "null"] },
        "turn_count": { "type": ["integer", "null"] },
        "latency_ms": { "type": ["integer", "null"] }
      }
    },

    "variance": {
      "type": "object",
      "description": "Per-metric variance declaration.",
      "additionalProperties": {
        "type": "string",
        "enum": ["deterministic", "stochastic"]
      }
    }
  }
}
```

**Example instance:**

```json
{
  "schema_version": 1,
  "task_id": "solar_panel_1",
  "benchmark": "bird-interact@1.0.0",
  "run_id": "run_20260526_143021",
  "status": "scored",
  "error_message": null,
  "benchmark_scores": {
    "exec_accuracy": 1.0,
    "reward": 0.85
  },
  "tasting_scores": {
    "retrieval_recall_at_5": 0.667,
    "retrieval_recall_at_1": 0.333,
    "retrieval_recall_at_10": 1.0,
    "cost_usd": 0.038,
    "turn_count": 2,
    "latency_ms": 3200
  },
  "variance": {
    "exec_accuracy": "deterministic",
    "reward": "stochastic",
    "retrieval_recall_at_5": "deterministic",
    "cost_usd": "deterministic"
  }
}
```

**Notes on `benchmark_scores`:**

- Keys are whatever the benchmark evaluator emits. Tasting parses them by reading the evaluator's stdout.
- Tasting does not validate or interpret these keys. It stores them and passes them through to the run report.
- The benchmark package's `benchmark.yaml` documents what keys to expect, but Tasting does not enforce this at runtime.

**Notes on `variance`:**

- Populated from the benchmark package's declared variance profile.
- Metrics from LLM judge calls are always `stochastic`.
- SQL execution accuracy is always `deterministic`.
- `retrieval_recall@k` is `deterministic` given the same engine state and same task.

---

## Appendix E — Run Report Schema

```json
{
  "run_id": "run_20260526_143021",
  "timestamp": "2026-05-26T14:30:21Z",
  "benchmark": "bird-interact@1.0.0",
  "slice": "solar_panel",
  "tasks_requested": 10,
  "tasks_completed": 10,
  "tasks_errored": 0,

  "engine_declaration": { "...": "full copy of tasting.engine.yaml" },
  "infra_state_hash": "9f3a1b2c...",

  "aggregate": {
    "benchmark_scores": {
      "exec_accuracy": 0.684
    },
    "tasting_scores": {
      "retrieval_recall_at_5": 0.523,
      "cost_usd_total": 0.391,
      "cost_usd_per_task": 0.039,
      "latency_p50_ms": 2100,
      "latency_p95_ms": 4800,
      "latency_p99_ms": 7200
    }
  },

  "variance_declaration": {
    "exec_accuracy": "deterministic",
    "retrieval_recall_at_5": "deterministic",
    "latency_p50_ms": "deterministic"
  },

  "artifacts": {
    "verdicts": "~/.tasting/runs/run_20260526_143021/verdicts.jsonl",
    "traces": "~/.tasting/runs/run_20260526_143021/traces/"
  }
}
```
