# Running a τ²-bench eval with `tasting`

> **Audience:** contributor or partner who wants to run τ²-bench tasks
> against Claude using the `tasting` harness.
> **Outcome:** a working local env, a validated cell, a smoke run in
> ~5 minutes, and the knowledge to interpret results and plug in your
> own retrieval engine.

---

## Table of contents

1. [What is τ²-bench?](#1-what-is-τ²-bench)
2. [How the benchmark works](#2-how-the-benchmark-works)
3. [Domains](#3-domains)
4. [How we implemented it](#4-how-we-implemented-it)
5. [Prerequisites](#5-prerequisites)
6. [Step 1 — Download tau2-bench](#6-step-1--download-tau2-bench)
7. [Step 2 — Ingest a domain](#7-step-2--ingest-a-domain)
8. [Step 3 — Validate a cell](#8-step-3--validate-a-cell)
9. [Step 4 — Smoke run](#9-step-4--smoke-run)
10. [Reading the results](#10-reading-the-results)
11. [Anatomy of a cell](#11-anatomy-of-a-cell)
12. [The evaluators](#12-the-evaluators)
13. [Bash vs Brain — the headline comparison](#13-bash-vs-brain--the-headline-comparison)
14. [Troubleshooting](#14-troubleshooting)
15. [Reference](#15-reference)

---

## 1. What is τ²-bench?

τ²-bench (tau2-bench, published by Sierra Research) is a **agentic
customer service benchmark**. It tests whether an AI agent can handle
end-to-end customer service conversations across multiple real-world
domains: banking, airline booking, retail returns, telecom support, and
a synthetic "mock" domain for quick smoke tests.

Unlike retrieval-only benchmarks (BIRD-Interact, WixQA), τ²-bench is
**stateful**: the agent must both read policy documents to know what it
is allowed to do *and* call domain APIs (book a flight, process a
refund, apply for a card) against a live in-memory database. The
conversation is interactive — a user simulator (another LLM) plays the
customer, and the agent must gather information, look up policy, and
take action across multiple turns.

τ²-bench's primary metric is **pass@1**: did the agent complete all
required actions and satisfy all stated assertions in a single
conversation?

---

## 2. How the benchmark works

Each τ²-bench task defines:

| Field | What it contains |
|---|---|
| `user_scenario.persona` | Customer persona the user-sim should adopt |
| `user_scenario.instructions` | The customer's actual goal (secret from the agent) |
| `ticket` | One-line task brief shown to the agent (the "query") |
| `evaluation_criteria.actions` | Expected tool calls (e.g. `create_task`, `cancel_flight`) |
| `evaluation_criteria.nl_assertions` | Natural-language assertions checked by an LLM judge |
| `required_documents` | (banking_knowledge only) KB documents the agent must retrieve |

**A single task evaluation looks like this:**

```
harness                  agent (Claude)          user-simulator (Haiku)
   │                          │                        │
   ├── reset_task(task_id,      │                        │
   │         instructions) ──►│                        │
   │◄── ok ──────────────────┤                        │
   │                          │── talk_to_user("Hi") ─►│
   │                          │◄── "I need to cancel" ─┤
   │                          │── bash("cat policy.md") │
   │                          │── cancel_flight(...)    │
   │                          │── talk_to_user("Done") ►│
   │                          │◄── "Thanks" ────────────┤
   │                          │
   ├── evaluate (actions + assertions + kb_recall)
```

The agent runs for up to `max_turns` turns (20–35 depending on domain).
After the conversation ends, the evaluator checks:

1. Were all required tool calls made with the correct arguments?
2. Do all NL assertions hold (LLM-judged)?
3. For banking_knowledge: did the agent retrieve all `required_documents`?

---

## 3. Domains

| Domain | Tasks | What the agent does | Corpus |
|---|---|---|---|
| `mock` | 10 | Create/update task records in a simple database | `policy.md`, tool docs |
| `airline` | ~50 | Book/cancel flights, check baggage policy | `policy.md`, tool docs |
| `retail` | ~50 | Process returns, check order status | `policy.md`, tool docs |
| `telecom` | ~50 | Modify mobile plans, troubleshoot billing | `policy.md`, tool docs |
| `banking_knowledge` | 97 | Answer credit-card questions, apply for products, cross-sell — must retrieve from a 700-document KB | `policy.md`, tool docs, `documents/*.md` (KB) |

`banking_knowledge` is the headline domain because it couples tool use
with retrieval: the agent must find the right policy documents from a
large knowledge base before advising the customer. This makes it the
most useful domain for comparing bash grep vs. Brain semantic search.

---

## 4. How we implemented it

### Overview

τ²-bench has no PyPI package and is stateful — the environment lives
in Python objects that get mutated by tool calls. We need the actual
tau2-bench source code running in a subprocess during every eval.

Our implementation has four layers:

```
tasting harness
      │
      ▼
bash_shim.py (or brain_shim.py)   ← composite MCP stdio server
      │
      ├── bash tool            ← sandboxed grep/cat over corpus/
      ├── talk_to_user tool    ← user simulator (Haiku LLM)
      ├── reset_task tool      ← per-task env reset
      └── domain tools ────────────────────┐
                                           ▼
                              _runner.py subprocess (uv run inside tau2 venv)
                                           │
                                           ▼
                              tau2.domains.<domain>.environment
                              (stateful in-memory DB, actual tools)
```

### The source clone and its dual role

`download_tau2.sh` clones `sierra-research/tau2-bench@v1.0.0` into
`tasting/datasets/_sources/tau2-bench@v1.0.0/`. This directory serves
two purposes:

1. **Ingest time** — `data/tau2/domains/<domain>/` is read by the
   transformer to build `tasks.jsonl`, `corpus/policy.md`, and
   `corpus/tools/*.md`.

2. **Eval time** — `_runner.py` is invoked with
   `uv run --project <clone>`, which starts a subprocess inside the
   tau2 venv. That subprocess imports
   `tau2.domains.<domain>.environment` and handles all domain tool calls.

The `.venv/` inside the clone (~2.5 GB) is the runtime dependency. The
repo source itself is ~50 MB. Both are gitignored under
`tasting/datasets/_sources/*`.

### The import problem and how we solved it

`tau2/__init__.py` eagerly imports `tau2.voice` (→ `scipy`, `pyaudio`,
`elevenlabs`) which are in the `voice` extra — an extra we don't need
and don't install. We can't just skip `tau2/__init__.py` at the OS
level because Python's import machinery requires the package to be
initialized.

**Solution:** `_runner.py` installs a custom `MetaPathFinder` before
any tau2 import happens:

```python
class _TauStubFinder(importlib.abc.MetaPathFinder):
    def find_spec(self, fullname, path, target=None):
        if fullname == "tau2":
            return ModuleSpec(fullname, _TauPackageStubLoader())
        if any(fullname == p or fullname.startswith(p + ".") for p in _STUB_PREFIXES):
            return ModuleSpec(fullname, _TauStubLoader())
        return None
```

`_TauPackageStubLoader` creates a stub `tau2` module that:
- Skips `__init__.py` entirely (no voice imports run)
- Sets `__path__` to the real `tau2/` directory so subpackage imports
  (`tau2.domains.*`, `tau2.environment.*`, `tau2.data_model.*`) still
  resolve from the filesystem

`_TauStubLoader` handles the remaining heavy subpackages (runner,
agent, evaluator, orchestrator, user, registry, run) with empty modules
whose `__getattr__` returns placeholder stub classes.

### The transformer (`tasting/datasets/transformers/tau2.py`)

Reads from the tau2-bench clone and writes per-domain canonical dataset
directories under `tasting/datasets/tau2-<domain>@<sha>/`:

```
tau2-mock@17e07b1/
  tasks.jsonl          # tasting §6.1 task schema
  corpus/
    policy.md          # domain policy document
    tools/*.md         # per-tool docs (signature + docstring)
    documents/*.md     # banking_knowledge only — 700 KB documents
  manifest.json
```

**Task mapping:** each raw tau2 task becomes a tasting Task with:
- `task_id`: `<domain>-<raw_id>` (e.g. `mock-create_task_1`)
- `query`: prefixed with `[task_id: <task_id>]` so the agent knows
  which task to pass to `reset_task`
- `gold.test_cases`: `called:<tool>` entries from `evaluation_criteria.actions`
  plus `nl_assertion:<text>` entries from `evaluation_criteria.nl_assertions`
- `gold.references`: `required_documents` doc IDs (banking_knowledge only)

### The composite MCP shim (`tasting/baselines/tau2/bash_shim.py`)

A single stdio MCP server that exposes four groups of tools to Claude:

| Tool | What it does |
|---|---|
| `reset_task(task_id)` | Reloads the domain env to the task's initial DB state |
| `bash(command)` | Sandboxed grep/cat over `corpus/` (policy.md, tool docs, KB) |
| `talk_to_user(message)` | Sends a message to the user simulator, returns reply |
| domain tools | Real tau2 environment calls forwarded to `_runner.py` subprocess |

The `brain_shim.py` variant replaces `bash` with SHIP/Brain semantic search
(`search_notes`, `get_note`) while keeping the other three groups identical.

### The evaluator (`tasting/harness/evaluators/tau2_pass.py`)

Scores each task across four metrics:

| Metric | What it checks |
|---|---|
| `tau2_pass` | 1.0 if all assertions pass; 0.0 otherwise |
| `tau2_partial` | Fraction of assertions passed |
| `tau2_kb_recall` | Fraction of `required_documents` the agent retrieved (banking_knowledge) |
| `n_assertions_pass` | Raw assertion count (float, for aggregation) |

Assertion types:
- `called:<tool>` — checks the trace for the tool call
- `called:<tool>:<json_args>` — checks call with matching arguments
- `nl_assertion:<text>` — LLM-judged (claude-sonnet-4-6 by default;
  `TASTING_TAU2_JUDGE_MOCK=1` stubs all as passed for CI)

---

## 5. Prerequisites

| Requirement | How to get it |
|---|---|
| `uv` | `brew install uv` |
| `git` | standard |
| `ANTHROPIC_API_KEY` | for the user simulator and the agent |
| `tasting` CLI | `pip install -e 'tasting/[agentic]'` from repo root |
| Brain running (brain cells only) | `make dev` in `ship/` |

---

## 6. Step 1 — Download tau2-bench

```bash
# From repo root (sauce/)
bash tasting/scripts/download_tau2.sh
```

This clones `sierra-research/tau2-bench@v1.0.0` into
`tasting/datasets/_sources/tau2-bench@v1.0.0/` and runs
`uv sync --extra knowledge` to install the Python environment (~2.5 GB
for the venv). Safe to re-run; exits immediately if already up to date.

After the script finishes, export the path for convenience:

```bash
export TASTING_TAU2_REPO=tasting/datasets/_sources/tau2-bench@v1.0.0
```

---

## 7. Step 2 — Ingest a domain

```bash
# Start with mock (fastest — 10 tasks, no large KB):
tasting ingest tau2 --domain mock

# The headline comparison domain (97 tasks, 700 KB documents):
tasting ingest tau2 --domain banking_knowledge

# All domains at once:
tasting ingest tau2 --domain all
```

Expected output:

```
  mock: 10 tasks, 3 corpus files → tau2-mock@17e07b1
  banking_knowledge: 97 tasks, 702 corpus files → tau2-banking_knowledge@17e07b1
```

Verify the output:

```bash
ls tasting/datasets/tau2-mock@*/
# corpus/  manifest.json  tasks.jsonl

# Inspect a task:
head -1 tasting/datasets/tau2-mock@*/tasks.jsonl | python3 -m json.tool | head -20
```

Ingest is idempotent. Re-running the same domain over the same source
SHA produces the same output (same corpus hash, same task IDs).

---

## 8. Step 3 — Validate a cell

Validation checks YAML schema, resolves placeholders, and probes the
MCP server with a real `tools/list` call. Run before every first smoke:

```bash
# Bash engine — no Brain required
tasting validate tau2-mock-bash

# All bash cells at once
for d in mock airline retail telecom banking_knowledge; do
  tasting validate tau2-$d-bash
done
```

Expected output:

```
validating tasting/cells/tau2/mock-bash.yaml
  schema: ok
  placeholders: ok
  probing MCP server: ['python3', '-m', 'tasting.baselines.tau2.bash_shim']
  MCP probe: ok (16 tools, required {'bash'})
validate: PASS
```

`banking_knowledge` exposes ~20–25 domain tools (base banking toolkit
only — no embedded retrieval pipeline; retrieval is handled by the bash
or brain shim externally). All other domains expose ~12–16 tools.

---

## 9. Step 4 — Smoke run

### Cheap smoke (mock user simulator, no user-sim API cost)

```bash
TASTING_TAU2_USERSIM_MOCK=1 tasting run --cell tau2-mock-bash --limit 2
```

`TASTING_TAU2_USERSIM_MOCK=1` replaces the Haiku user simulator with a
deterministic stub that echoes messages. Use this for CI or to test
infrastructure without spending on user-sim API calls.

### Real eval (full user simulator)

```bash
# Mock domain — cheap, good for iteration ($0.05–0.15 per task)
tasting run --cell tau2-mock-bash --limit 5

# Banking_knowledge — headline domain ($0.20–0.50 per task)
tasting run --cell tau2-banking_knowledge-bash --limit 10
```

The `--limit` flag restricts to the first N tasks from the dev split
(30% holdout tasks are excluded unless you add `--official`).

---

## 10. Reading the results

After a run, `tasting` writes to `tasting/runs/run_<timestamp>_<id>/`:

```
run_2026-05-07_192424_bd590770/
  config.json       cell config snapshot
  run.json          run metadata
  report.json       aggregated metrics
  report.md         markdown leaderboard
  verdicts.jsonl    one verdict per task
  traces/
    mock-create_task_1.jsonl   per-task event log
```

### Reading verdicts

```bash
cat tasting/runs/run_*/verdicts.jsonl | python3 -m json.tool
```

Key fields per verdict:

| Field | What it means |
|---|---|
| `tau2_pass` | 1.0 = all assertions passed. The authoritative metric. |
| `tau2_partial` | Fraction of assertions passed (useful when tau2_pass=0) |
| `tau2_kb_recall` | Fraction of required KB docs retrieved (banking_knowledge only; 1.0 for others) |
| `turns` | Number of conversation turns |
| `cost_usd` | Inference cost for this task |
| `correct` | Driven by `task_success` (LLM-judged general evaluator — secondary to tau2_pass) |

### Reading a trace

```bash
python3 -c "
import json
with open('tasting/runs/run_*/traces/mock-create_task_1.jsonl') as f:
    for line in f:
        ev = json.loads(line)
        kind = ev.get('kind')
        if kind == 'tool_call':
            print('CALL:', ev['tool'], str(ev.get('input',''))[:80])
        elif kind == 'tool_result':
            print('RESULT:', str(ev.get('output',''))[:80])
"
```

A successful mock task trace typically shows:

```
CALL: reset_task   {"task_id": "mock-create_task_1", "instructions": "You are playing the role of..."}
CALL: bash         {"command": "cat policy.md"}
CALL: talk_to_user {"message": "Hello, how can I help?"}
CALL: create_task  {"user_id": "user_1", "title": "Important Meeting"}
CALL: talk_to_user {"message": "Task created successfully."}
```

---

## 11. Anatomy of a cell

All τ²-bench cells follow the same structure. Here is `tau2-mock-bash.yaml`
annotated:

```yaml
schema_version: 1

cell:
  id: tau2-mock-bash
  label: "τ²-bench mock / bash retrieval / claude-sonnet-4-6"

  dataset: tau2-mock          # matches tasting/datasets/tau2-mock@*/
  slice: null                 # run all dev tasks
  mode: agentic

  corpus:
    source: tasting/datasets/tau2-mock@latest/corpus   # @latest resolves to newest SHA
    kind: tool-env            # tells reporters this is a tool-env eval

  engine:
    id: tau2-mock-bash
    mcp:
      transport: stdio
      command: ["python3", "-m", "tasting.baselines.tau2.bash_shim"]
      env:
        TASTING_TAU2_DOMAIN: "mock"
        TASTING_TAU2_CORPUS: "{corpus.source}"          # resolved at run time
        TASTING_TAU2_REPO: "tasting/datasets/_sources/tau2-bench@v1.0.0"
        TASTING_TAU2_USERSIM_MODEL: "claude-haiku-4-5-20251001"
        ANTHROPIC_API_KEY: "${ANTHROPIC_API_KEY}"

  runner:
    adapter: claude-agent-sdk
    model: claude-sonnet-4-6
    max_turns: 20             # 35 for banking_knowledge
    max_budget_usd: 2.00
    system_prompt_template: tau2_bash   # reads tasting/harness/system_prompts/tau2_bash.md

  evaluators:
    - task-success            # LLM judge (secondary)
    - tau2-pass               # primary τ²-bench evaluator
    - cost-and-turns
    - calibration
```

### Available cells

| Cell ID | Domain | Engine | Notes |
|---|---|---|---|
| `tau2-mock-bash` | mock | bash grep | Cheapest smoke target |
| `tau2-airline-bash` | airline | bash grep | |
| `tau2-retail-bash` | retail | bash grep | |
| `tau2-telecom-bash` | telecom | bash grep | |
| `tau2-banking_knowledge-bash` | banking_knowledge | bash grep | Headline bash cell |
| `tau2-mock-brain` | mock | Brain semantic search | Requires Brain |
| `tau2-airline-brain` | airline | Brain semantic search | |
| `tau2-retail-brain` | retail | Brain semantic search | |
| `tau2-telecom-brain` | telecom | Brain semantic search | |
| `tau2-banking_knowledge-brain` | banking_knowledge | Brain semantic search | Headline brain cell |

---

## 12. The evaluators

### `tau2-pass` (primary)

The authoritative τ²-bench evaluator. After each task:

1. Checks structural assertions (`called:*`, `not_called:*`,
   `answer_contains:*`, `min_turns:N`, `max_turns:N`) against the
   event trace.
2. Checks NL assertions via a single LLM call (claude-sonnet-4-6 by
   default). Set `TASTING_TAU2_JUDGE_MOCK=1` to stub all NL assertions
   as passed (for CI / cheap smoke).
3. Computes `tau2_kb_recall` by intersecting the `required_documents`
   gold set with the set of document IDs the agent actually retrieved
   during the conversation. Only meaningful for `banking_knowledge`.

### `task-success` (secondary)

The general LLM-judged task success evaluator used across all tasting
benchmarks. It sees the agent's final answer and the task query and
asks an LLM whether the task was completed. For τ²-bench its judgment
is less reliable than `tau2_pass` because it cannot inspect the
environment state. Use `tau2_pass` as the primary metric.

### `cost-and-turns`

Records `cost_usd` and `turns` per task. Useful for identifying tasks
that time out or over-spend.

---

## 13. Bash vs Brain — the headline comparison

The key story of τ²-bench in tasting is comparing two retrieval
strategies for `banking_knowledge`:

| | `tau2-banking_knowledge-bash` | `tau2-banking_knowledge-brain` |
|---|---|---|
| Retrieval | `bash` sandboxed grep over `documents/*.md` | SHIP/Brain semantic search (`search_notes` / `get_note`) |
| Hypothesis | Grep finds exact-match terms; misses semantic variants | Brain's embedding search finds relevant docs even with different wording |
| Key metric | `tau2_kb_recall` — fraction of required docs retrieved |

### Running the comparison

```bash
# First run: ingest and import corpus into Brain
tasting ingest tau2 --domain banking_knowledge
eval "$(tasting/scripts/tau2_brain_import.sh banking_knowledge)"
# exports BRAIN_PROJECT_ID, BRAIN_TOKEN, FINCH_TENANT, FINCH_BRAIN_URL

# Run both cells (10 tasks each — ~$3 total)
tasting run --cell tau2-banking_knowledge-bash  --limit 10
tasting run --cell tau2-banking_knowledge-brain --limit 10

# Side-by-side sweep report
tasting run-sweep \
  --cells tau2-banking_knowledge-bash,tau2-banking_knowledge-brain \
  --limit 10
```

The sweep leaderboard shows `tau2_kb_recall` per cell. Brain's semantic
search is expected to significantly outperform bash grep on this metric.

---

## 14. Troubleshooting

### `MCP probe: FAILED — MCP server closed stdout unexpectedly`

The shim subprocess crashed on start. Common causes:

**tau2-bench not downloaded:**
```bash
bash tasting/scripts/download_tau2.sh
```

**knowledge extra not installed** (banking_knowledge only):
```bash
cd tasting/datasets/_sources/tau2-bench@v1.0.0
uv sync --extra knowledge
```

**TASTING_TAU2_REPO not pointing to the right place:**
```bash
ls tasting/datasets/_sources/tau2-bench@v1.0.0/src/tau2/  # should exist
```

**Debug the shim directly:**
```bash
TASTING_TAU2_DOMAIN=mock \
TASTING_TAU2_REPO=tasting/datasets/_sources/tau2-bench@v1.0.0 \
TASTING_TAU2_CORPUS=tasting/datasets/tau2-mock@latest/corpus \
TASTING_TAU2_USERSIM_MOCK=1 \
python3 -m tasting.baselines.tau2.bash_shim 2>&1 <<'EOF'
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"probe","version":"0"}}}
{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}
EOF
```
A healthy response shows two JSON objects with an `id:0` initialize
response and an `id:1` tools list with 16+ tools.

### `tau2_pass: null` in verdicts

The tau2-pass evaluator was not registered or the task kind doesn't
match. Confirm the cell YAML includes `tau2-pass` in the `evaluators`
list. The evaluator only scores tasks with `kind: agentic-tool-use`.

### `corpus root ... is not a directory`

The `@latest` resolution failed — no ingested dataset exists yet for
this domain. Run `tasting ingest tau2 --domain <domain>` first.

### NL assertions all fail

The LLM judge is returning false for everything. Check
`ANTHROPIC_API_KEY` is set. For CI, use
`TASTING_TAU2_JUDGE_MOCK=1` to stub NL assertions.

---

## 15. Reference

### Environment variables

| Variable | Required | Default | Purpose |
|---|---|---|---|
| `TASTING_TAU2_DOMAIN` | Yes | — | Domain name (`mock`, `airline`, `retail`, `telecom`, `banking_knowledge`) |
| `TASTING_TAU2_REPO` | Yes | — | Path to cloned tau2-bench repo (with `.venv/`) |
| `TASTING_TAU2_CORPUS` | Yes | — | Path to corpus directory for bash sandbox |
| `TASTING_TAU2_USERSIM_MODEL` | No | `claude-haiku-4-5-20251001` | LLM for user simulator |
| `TASTING_TAU2_USERSIM_MOCK` | No | — | `1` → stub user simulator (no API calls) |
| `TASTING_TAU2_JUDGE_MOCK` | No | — | `1` → stub NL assertions as passed |
| `TASTING_TAU2_MOCK_ENV` | No | — | `1` → skip tau2 subprocess entirely (unit tests) |
| `ANTHROPIC_API_KEY` | Yes | — | API key for agent and user simulator |

### Key files

| Path | Purpose |
|---|---|
| `tasting/scripts/download_tau2.sh` | Clone + install tau2-bench venv |
| `tasting/datasets/transformers/tau2.py` | Ingest transformer — raw → canonical |
| `tasting/baselines/tau2/_runner.py` | tau2 domain subprocess (JSON-lines protocol) |
| `tasting/baselines/tau2/env.py` | Shared env manager (`Tau2Env`, `load_env`) |
| `tasting/baselines/tau2/bash_shim.py` | Composite MCP server — bash + domain tools |
| `tasting/baselines/tau2/brain_shim.py` | Composite MCP server — Brain + domain tools |
| `tasting/harness/evaluators/tau2_pass.py` | τ²-bench pass@1 evaluator |
| `tasting/harness/system_prompts/tau2_bash.md` | System prompt for bash engine |
| `tasting/harness/system_prompts/tau2_brain.md` | System prompt for brain engine |
| `tasting/cells/tau2-*.yaml` | Cell configs for all 10 domain×engine combinations |
| `tasting/datasets/_sources/tau2-bench@v1.0.0/` | Gitignored clone (ingest + eval runtime) |

### Domains quick reference

| Domain | Tasks | Tool calls expected | Has KB docs |
|---|---|---|---|
| mock | 10 | `create_task`, `update_task_status` | No |
| airline | ~50 | `book_flight`, `cancel_flight`, `check_baggage` | No |
| retail | ~50 | `process_return`, `get_order_status` | No |
| telecom | ~50 | `update_plan`, `process_payment`, `transfer_to_human_agents` | No |
| banking_knowledge | 97 | `apply_for_card`, `get_account_info`, `transfer_funds` | Yes (700 docs) |

### `_runner.py` JSON-lines protocol

The `_runner.py` subprocess communicates with the shim on stdin/stdout:

```
→ {"op": "init",     "domain": "<d>"}             → {"ok": true, "tools": [...]}
→ {"op": "reset",    "db_path": "<optional>"}      → {"ok": true}
→ {"op": "call",     "tool": "<n>", "args": {...}} → {"ok": true, "result": ...}
→ {"op": "snapshot"}                               → {"ok": true, "snapshot": {...}}
```

One JSON object per line, no streaming. The subprocess stays alive for
the lifetime of one MCP shim session (one task sequence); `reset`
reloads the domain environment to a clean state between tasks.
