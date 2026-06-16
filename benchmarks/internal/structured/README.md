# Context Engine Eval

A/B evaluation framework that measures whether a semantic context engine improves LLM accuracy on enterprise analytics problems. Each problem is run twice: once without definitions (the agent must guess column meanings) and once with access to the Octopodus context server.

## Prerequisites

- **Go** 1.26+ (managed via `mise`)
- **Docker** and Docker Compose (for Postgres + embedding sidecar, needed by the context server)
- **Claude CLI** (`claude` command on PATH) -- the eval spawns `claude --print` sub-processes
- **ANTHROPIC_API_KEY** environment variable (enables `--bare` mode, skipping OAuth)

## Infrastructure Setup

The context server (Octopodus) needs Postgres with pgvector and an embedding sidecar. From the repo root:

```bash
cd poc/octopodus
docker compose up -d
```

This starts:
- **Postgres 16** with pgvector on port 5432
- **Embedding sidecar** on port 8081

Wait for both services to be healthy before running the eval. The eval runner builds and starts the Octopodus server binary automatically -- you do not need to start it manually.

Source the env vars if you want to run the server independently:

```bash
source poc/octopodus/.env
go run ./poc/octopodus/cmd/server
```

## Running the Eval

From the repo root:

```bash
cd eval
go run .
```

### Flags

| Flag | Default | Description |
|------|---------|-------------|
| `-n` | `0` (all) | Max number of problems to run |
| `-condition` | `both` | Which condition: `no_defs`, `with_defs`, or `both` |
| `-log` | `both` | Which condition to show live logs for |
| `-config` | `eval/eval.config.json` | Path to config file |

Examples:

```bash
# Run first 5 problems, both conditions
go run . -n 5

# Run only the with_defs condition on all problems
go run . -condition with_defs

# Quick smoke test: 2 problems, no_defs only
go run . -n 2 -condition no_defs
```

## Configuration

All tunable parameters live in `eval.config.json`:

| Field | Description |
|-------|-------------|
| `model` | Claude model to use (e.g. `"sonnet"`) |
| `max_budget_usd` | Max spend per agent invocation |
| `timeout_seconds` | Per-problem timeout |
| `concurrency` | How many problems to run in parallel |
| `search_limit` | Max results returned by context search endpoint |
| `allowed_tools` | Tools the Claude agent can use (e.g. `["Bash", "Read"]`) |
| `answer_tolerance` | Relative tolerance for `close_number` answers (0.05 = 5%) |
| `server_addr` | Listen address for the auto-started context server |
| `db` | Path to SQLite database (relative to repo root) |
| `definitions` | Path to column definitions JSON |
| `problems` | Path to problems JSON |
| `agent_prompt` | Prompt template with `{{db_path}}`, `{{problem}}`, `{{hint}}` placeholders |
| `no_defs_hint` | Hint appended when running without definitions |
| `with_defs_hint` | Hint appended when running with definitions (includes curl examples) |

## What It Measures

### Accuracy

Each problem has an expected answer. The eval compares agent output against it using three answer types:
- **exact_number** -- integer must appear in output
- **close_number** -- decimal within `answer_tolerance` (default 5%)
- **exact_string** -- case-insensitive substring match

Results are reported as pass/fail for both `no_defs` and `with_defs` conditions. The delta shows whether the context engine helps.

### Retrieval Quality (with_defs only)

Problems can declare `required_columns` (columns the agent should use) and `confusing_columns` (plausible-looking wrong columns). The eval parses agent traces to compute:

- **MRR** (Mean Reciprocal Rank) -- how early the right column appears in search results
- **Recall@2** -- fraction of required columns found in the top 2 search results
- **Confusion rate** -- percentage of problems where the agent used a confusing column

### Cost and Efficiency

Per-condition: total tokens, total cost (USD), average time per problem, context API call counts.

## Output

### Terminal

1. **Summary box** -- side-by-side accuracy, tokens, cost, time, retrieval metrics, and deltas
2. **Per-problem breakdown** -- table with pass/fail, cost, context API calls, MRR, Recall@2, and failure reasons

### Files (in `eval/results/`)

- **`eval-YYYYMMDD-HHMMSS.json`** -- full structured results (config, summaries, per-problem details without traces)
- **`traces-YYYYMMDD-HHMMSS/`** -- per-problem trace files (`{id}-no_defs.txt`, `{id}-with_defs.txt`) with the full agent conversation, tool calls, retrieval analysis, and final answer
