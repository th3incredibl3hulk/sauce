# τ²-bench smoke — bash + brain retrieval / 2026-05-07

## TL;DR

Validates the τ²/τ³-bench (sierra-research/tau2-bench) integration end-to-end:
download → ingest → validate cell → run 2-5 tasks → inspect traces. Confirms
that the composite MCP shim correctly exposes domain tools, retrieval tools
(`bash` or `search_notes`), and the user-simulator (`talk_to_user`) to the
agent. The `mock` domain is the cheapest smoke target (~$0.50/run);
`banking_knowledge` is the headline head-to-head between bash and brain.

---

## Prerequisites

| Requirement | Check |
|---|---|
| `uv` on PATH | `brew install uv` |
| `git` | standard |
| `ANTHROPIC_API_KEY` set | user-simulator LLM |
| Brain running (brain cells only) | `make dev` or `make finch-up` in `ship/` |
| `BIRD_BRAIN_SHARED_SECRET` (brain cells) | `source ship/.envrc` |

---

## Step-by-step

### 1. Download tau2-bench

```bash
cd sauce/
bash tasting/scripts/download_tau2.sh
# Clones sierra-research/tau2-bench@v1.0.0 into tasting/datasets/_sources/tau2-bench@v1.0.0/
# Runs uv sync --extra knowledge inside the clone (~2-5 min first time)
export TASTING_TAU2_REPO=tasting/datasets/_sources/tau2-bench@v1.0.0
```

### 2. Ingest a domain

```bash
# Start with mock (fastest; no external DBs):
tasting ingest tau2 --domain mock

# Then the headline domain:
tasting ingest tau2 --domain banking_knowledge

# Or all at once:
tasting ingest tau2 --domain all
```

Expect output like:
```
  mock: 8 tasks, 3 corpus files → tau2-mock@<sha>
  banking_knowledge: 142 tasks, 702 corpus files → tau2-banking_knowledge@<sha>
```

Verify:
```bash
ls tasting/datasets/tau2-mock@*/
# → corpus/  manifest.json  tasks.jsonl

cat tasting/datasets/tau2-mock@*/tasks.jsonl | head -3 | python3 -m json.tool | head -20
# Confirm: task_id, query starting with "[task_id: mock-...]", gold.test_cases
```

### 3. Validate cells

```bash
# Bash cell (no Brain required):
tasting validate cells/tau2-mock-bash.yaml

# Brain cell (requires Brain to be running):
tasting validate cells/tau2-mock-brain.yaml
```

`tasting validate` checks the YAML schema, probes the MCP server (`tools/list`),
and confirms the declared tools are present. Expected output:

```
[validate] tau2-mock-bash: OK — tools: reset_task, bash, talk_to_user, mock_action
```

### 4. Smoke run — bash cell

```bash
TASTING_TAU2_USERSIM_MOCK=1 tasting run --cell tau2-mock-bash --limit 2
# TASTING_TAU2_USERSIM_MOCK=1 skips the LLM user-sim for a cheap smoke.
# Remove it for a real eval (costs ~$0.10-0.20 per task with user-sim).
```

Inspect the run:
```bash
# List tasks run:
cat tasting/runs/run_*/verdicts.jsonl | python3 -m json.tool | grep '"task_id"'

# Inspect one trace — confirm reset_task, bash, talk_to_user, domain tools all appear:
cat tasting/runs/run_*/traces/<task_id>.jsonl | python3 -c "
import sys, json
for line in sys.stdin:
    ev = json.loads(line)
    if ev.get('kind') == 'tool_call':
        print(ev['tool'])
"
```

Expected tools in trace (in rough order):
1. `reset_task`
2. `bash` (reading policy.md)
3. `talk_to_user` (greeting the user)
4. domain tool(s) (e.g. `create_task`)
5. `talk_to_user` (confirming result)

### 5. Smoke run — brain cell

```bash
# Start Brain:
cd sauce/
source ship/.envrc

# Import mock corpus into Brain:
eval "$(tasting/scripts/tau2_brain_import.sh mock)"
# Exports BRAIN_PROJECT_ID, BRAIN_TOKEN, FINCH_TENANT, FINCH_BRAIN_URL

# Run:
TASTING_TAU2_USERSIM_MOCK=1 tasting run --cell tau2-mock-brain --limit 2
```

Expected tools in trace:
1. `reset_task`
2. `search_notes` (policy lookup)
3. `get_note` (reading full policy)
4. `talk_to_user` (greeting)
5. domain tool(s)
6. `talk_to_user` (confirming)

### 6. Headline cell — banking_knowledge

```bash
# Import banking_knowledge corpus into Brain (698 documents — takes ~3 min):
eval "$(tasting/scripts/tau2_brain_import.sh banking_knowledge)"

# Run 5 tasks — bash vs brain:
ANTHROPIC_API_KEY=<key> tasting run --cell tau2-banking_knowledge-bash --limit 5
ANTHROPIC_API_KEY=<key> tasting run --cell tau2-banking_knowledge-brain --limit 5

# Compare:
tasting run-sweep \
  --cells tau2-banking_knowledge-bash,tau2-banking_knowledge-brain \
  --limit 5
```

The `banking_knowledge` domain has `required_documents` gold references per task.
The sweep leaderboard will show `tau2_kb_recall` — the fraction of required docs
the agent surfaced via retrieval. Brain's semantic search is expected to outperform
bash's grep on KB recall.

---

## Expected results matrix (dev, not official)

| Domain | Engine | Evaluator | Expected |
|---|---|---|---|
| mock | bash | task_success | ~0.5–0.8 (toy domain, policy is short) |
| mock | brain | task_success | ~0.5–0.8 |
| banking_knowledge | bash | task_success | ~0.3–0.6 (policy-heavy) |
| banking_knowledge | bash | tau2_kb_recall | ~0.2–0.5 (grep finds some docs) |
| banking_knowledge | brain | task_success | ~0.4–0.7 |
| banking_knowledge | brain | tau2_kb_recall | ~0.5–0.9 (semantic search advantage) |

These are rough estimates before any tuning. The key story: `tau2_kb_recall` for
Brain should significantly exceed bash on `banking_knowledge`, confirming that
semantic retrieval helps the agent find the right policy documents.

---

## Gaps / known limitations (v0)

| Gap | File:line | Severity |
|---|---|---|
| User-simulator is Haiku by default — not a faithful τ²-bench user-sim (should match upstream's `--user-llm`). The mock flag bypasses this for CI. | `baselines/tau2/bash_shim.py:_USERSIM_MODEL` | Medium |
| `_runner.py` tool discovery relies on `@is_tool` attribute detection which may not match tau2's actual decorator name. Verify against upstream `tau2.environment.toolkit.is_tool`. | `baselines/tau2/_runner.py:_discover_tools` | Medium |
| No `pass^k` (k>1) support — only pass@1. Multi-trial averaging deferred to P2. | `harness/evaluators/tau2_pass.py` | Low |
| `tau2_kb_recall` for non-banking domains always 1.0 (no required_documents). This is correct per the plan but may confuse reporters. | `tau2_pass.py:_kb_recall` | Low |
| `tasting validate` cell check may fail with "MCP tools/list not responding" until the shim properly starts the tau2 runner subprocess (requires download_tau2.sh to have run). Workaround: run `TASTING_TAU2_MOCK_ENV=1 tasting validate ...` for local validation without the full tau2 venv. | `harness/cli.py:cmd_validate` | Low |
| The dataset ID in cells uses `tau2-<domain>` (no SHA); `_find_dataset_dir` glob-matches the newest dir. If multiple ingests exist for the same domain, the latest wins — no explicit version pin in cell YAMLs. Mitigatable by using the full `tau2-<domain>@<sha>` ID in cells after ingesting. | `harness/datasets/tau2.py:_find_dataset_dir` | Low |

---

## Reproducing the comparison

```bash
# Full dev smoke (no official flag = 70% dev split):
tasting run --cell tau2-banking_knowledge-bash --limit 10
tasting run --cell tau2-banking_knowledge-brain --limit 10

# Sweep leaderboard:
tasting run-sweep \
  --cells tau2-banking_knowledge-bash,tau2-banking_knowledge-brain \
  --limit 10 \
  --reporter sweep-leaderboard
```

The sweep leaderboard segments by `corpus.kind=tool-env` and renders the
retrieval-vs-generation 2×2 (`retrieval_sufficient`) when the `tau2-pass`
evaluator emits `tau2_kb_recall > 0` (i.e., banking_knowledge tasks with
`required_documents`).
