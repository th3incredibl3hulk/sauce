# Claude Agent SDK Runner — Implementation Journal

**Date:** 2026-05-31
**Branch:** `tasting_V1_on_leo_branch`
**Plan ref:** `docs/plan_V1.md` (§6.2 Harness Runner)
**Status doc ref:** `docs/status_v1.md`

---

## Context

Tasting V1 shipped with a hand-rolled Anthropic API agent loop in `core/runner.py`
(`run_task`). That loop re-implements the full agent lifecycle — managing MCP
connections, dispatching tool calls, tracking tokens — which is exactly the kind of
harness-owned machinery the V1 philosophy set out to avoid.

The approach used in V0 (on `main:tasting/harness/runners/claude_agent_sdk.py`) drives
each task with the real Claude Code agent loop via the **Claude Agent SDK**
(`claude_agent_sdk`). Each task runs in a fresh, isolated `claude` CLI subprocess with
MCP servers managed by the SDK, and all built-in Claude Code tools disabled so the
agent's only surface is the configured MCP tools (engine + benchmark sidecars).

This session ported the proven V0 runner to V1, adapted to emit the existing
**TastingTrace v1 dict shape** so all downstream consumers (formatter, evaluators,
reporter) keep working unchanged.

---

## Decisions made

| Decision | Rationale |
|---|---|
| **Mechanism: Agent SDK + capability lockdown, no `srt`** | Real Claude Code loop per task; agent gets only MCP tools; `tools=[]` disables all built-ins; no OS sandbox needed because no shell/fs surface is exposed |
| **`claude-sdk` is the default runner** | Loop runner moves to `--runner anthropic-loop` for offline/CI fallback |
| **No canonical proxy** | V1 philosophy: connect the engine MCP server as-is. No description rewriting, no shim subprocess between SDK and engine |
| **Cost-only budget** | `max_turns` is NOT passed to the SDK. `max_budget_usd` is the sole hard stop. The user's exact words: "i don't care about number of loop turn as soon as it respect given budget" |
| **No turn limit** | The SDK's "turn" ≠ one `AssistantMessage`. Parallel tool calls produce multiple `AssistantMessage` objects per SDK turn, making our internal turn count meaningless for budget purposes |

---

## Files created / modified

| File | Change |
|---|---|
| `core/runner_claude.py` | **New.** Full SDK runner implementation |
| `core/orchestrator.py` | SDK server-config builders + runner selection branch |
| `core/cli.py` | `--runner` flag added to `tasting run` |
| `schemas/engine_declaration.json` | `engine.runtime.runner` enum + `engine.runtime.max_turns` integer added |
| `pyproject.toml` | `agent-sdk = ["claude-agent-sdk>=0.2"]` optional dep |
| `tests/test_core_runner_claude.py` | **New.** 25+ unit tests, no live SDK/network required |
| `tests/test_core_orchestrator_cli_run_smoke.py` | Added SDK-path smoke tests; pinned existing tests to `runner="anthropic-loop"` |
| `tests/test_core_orchestrator_concurrency.py` | Added SDK-path concurrency tests; pinned existing to loop path |
| `tests/test_v1_schemas.py` | Schema tests for `runtime.runner` valid/invalid, `runtime.max_turns` |

**Test count:** 102 → 160 passing.

---

## Architecture: `core/runner_claude.py`

### Public entrypoint

```python
def run_task_claude(
    task,           # TastingTask — needs .task_id and .instructions
    engine_decl,    # full parsed tasting.engine.yaml dict
    mcp_servers,    # {server_name: McpServerConfig} — built by orchestrator
    budget,         # BudgetPolicy — only max_cost_usd is used (no max_turns)
    _run_id,        # unused; kept for API symmetry with run_task
    benchmark,
    system_prompt=None,
    cwd=None,       # benchmark package dir for relative sidecar path resolution
) -> dict           # TastingTrace v1
```

### SDK options

```python
sdk.ClaudeAgentOptions(
    system_prompt=system_prompt,
    model=model_id,
    max_budget_usd=budget.max_cost_usd,   # cost-only budget; no max_turns
    mcp_servers=mcp_servers,
    strict_mcp_config=True,               # ignore project .mcp.json + user settings
    permission_mode="bypassPermissions",
    setting_sources=[],                   # prevent ~/.claude settings from leaking in
    tools=[],                             # disable ALL built-in Claude Code tools
    disallowed_tools=_DISALLOWED_BUILTINS, # belt-and-suspenders
    cwd=cwd,
)
```

`_DISALLOWED_BUILTINS` is a module-level constant containing Bash, Read, Write, Edit,
WebSearch, WebFetch, Agent, Task, etc. Asserted on in tests so drift is caught.

### Event → TastingTrace v1 mapping

The SDK stream emits three relevant message types:

| SDK message | What we do |
|---|---|
| `AssistantMessage` | Collect `TextBlock`s → `agent_output`/`final_answer`. Collect `ToolUseBlock`s → new turn in `turns[]`, each tool call appended to `mcp_calls[]` with bare tool name and pending lookup keyed by `block.id`. Tokens NOT accumulated here (see §Token counting below). |
| `UserMessage` | Tool results arrive HERE (not in AssistantMessage). For each `ToolResultBlock`: extract text, `json.loads`, wrap non-dict as `{"result": parsed}` (so jmespath paths like `result[*].source_document.body.id` resolve), backfill the pending `call_entry` with `output` and `latency_ms`. Run knowledge ID extraction if this is the retrieval tool. |
| `ResultMessage` | `final_answer = msg.result or final_answer`. `cost_usd = msg.total_cost_usd`. Tokens from `msg.usage` (see §Token counting). Budget stop from `msg.stop_reason`. |

### Bare tool names

The SDK namespaces MCP tools as `mcp__<server>__<tool>`. We strip the prefix so the
trace stores `execute_sql`, not `mcp__db_exec__execute_sql`:

```python
def _bare_tool_name(name: str) -> str:
    if name.startswith("mcp__"):
        return name.split("__", 2)[-1]  # maxsplit=2 preserves __ in tool names
    return name
```

This is required because `formatter.py` pattern-matches `call["tool"] == "submit_sql"`.

### Token counting

**Problem (discovered in smoke run):** My original code accumulated `AssistantMessage.usage`
per message. The SDK docs warn: parallel tool calls produce multiple `AssistantMessage`
objects sharing the same `message_id` and identical usage data — naively summing
them double-counts. The smoke run traces showed `input_tokens: 48` for a task that
cost $0.053 (those token counts imply ~$0.0018, not $0.053). The accumulation was
wildly wrong.

**Fix:** Use `ResultMessage.usage` (the SDK's own cumulative total across all steps)
instead. Fallback to `ResultMessage.model_usage` (per-model breakdown) if `usage` is
absent.

```python
def _extract_result_tokens(msg) -> tuple[int, int]:
    usage = getattr(msg, "usage", None)       # cumulative, SDK-maintained
    if isinstance(usage, dict):
        inp = int(usage.get("input_tokens", 0) or 0)
        out = int(usage.get("output_tokens", 0) or 0)
        if inp or out:
            return inp, out
    # fallback: sum per-model breakdown
    mu = getattr(msg, "model_usage", None)
    if isinstance(mu, dict):
        inp = out = 0
        for entry in mu.values():
            if isinstance(entry, dict):
                inp += int(entry.get("input_tokens", 0) or 0)
                out += int(entry.get("output_tokens", 0) or 0)
        if inp or out:
            return inp, out
    return 0, 0
```

The `cost_usd` field is always from `ResultMessage.total_cost_usd` (SDK's own estimate).

### `_budget_exceeded` flag

**Problem (discovered in smoke run):** Original heuristic included
`len(turns) >= budget.max_turns`. Since our "turn" is a single `AssistantMessage` and
the SDK's "turn" is a full user+assistant round-trip (which can produce many
AssistantMessages), a 16-turn BIRD-Interact task produced 48 AssistantMessages. The
flag fired on tasks 2 and 3 ($0.218 and $0.116 / $1.00 budget) — completely wrong.

**Fix:** Cost-only heuristic. The SDK's own `stop_reason` is checked first; the cost
comparison is the fallback for when the SDK doesn't emit a machine-readable reason:

```python
if result["budget_exceeded"] or result["cost_usd"] >= budget.max_cost_usd:
    trace["_budget_exceeded"] = True
```

No turn-count check. A task with 100 AssistantMessages that costs $0.10 on a $1.00
budget is NOT budget-exceeded.

---

## Architecture: `core/orchestrator.py` changes

### MCP ownership inverted

The SDK owns MCP connections. Instead of building in-process `MCPHttpEngine` /
`MCPStdioEngine` / `MultiMCPClient`, the orchestrator builds **config dicts**:

```python
# HTTP engine (Brain, etc.):
{server_name: {"type": "http", "url": ..., "headers": {...}}}

# Stdio sidecar (db_exec, user_sim, kb_oracle):
{tool_id: {"command": cmd[0], "args": cmd[1:], "env": {**os.environ, **resolved_env}}}
```

Three new helpers alongside the existing client builders (which stay for the loop fallback):

- `_engine_server_entry_sdk(engine_decl) -> dict | None` — HTTP or stdio; `None` for noop
- `_sidecar_server_entries_sdk(bm_yaml, pkg, include_optional) -> dict` — persistent sidecars
- `_per_task_server_entries_sdk(bm_yaml, pkg, task_file) -> dict` — per-task sidecars

**Relative path resolution:** Sidecar commands like
`["uv", "run", "--project", "eval", "python", "infra/db_exec/shim.py"]` contain paths
relative to the benchmark package directory. The SDK cannot be given a per-server cwd,
so `ClaudeAgentOptions.cwd = str(pkg)` is set for the whole query — Claude Code runs
from the benchmark package dir and spawns MCP servers from there.

**Per-task sidecar correctness under workers:** Each `run_task_claude` call gets its
own `mcp_servers` dict via `{**base_servers, **per_task_entries}`. The per-task entry
contains the task-specific temp file path in its env. No shared mutable state between
concurrent workers.

### Runner selection

Resolution order: `--runner` CLI flag > `engine.runtime.runner` YAML field > default `"claude-sdk"`.

The loop fallback path (`anthropic-loop`) is entirely unchanged — `_make_primary_client`,
`_make_persistent_sidecars`, `MultiMCPClient`, `run_task`, `anthropic.Anthropic()` all
stay exactly as they were.

Fail-fast: on the SDK path, `import claude_agent_sdk` is attempted in `cli_run` BEFORE
`bring_up` so Docker containers are not started for a missing dep.

---

## SDK version

`claude-agent-sdk==0.2.87` (installed at implementation time). Key types used:

| Type | Where |
|---|---|
| `ClaudeAgentOptions` | Options dataclass — `tools=[]` disables all built-ins, `setting_sources=[]` isolates from user settings |
| `McpHttpServerConfig` | `{"type": "http", "url": ..., "headers": {...}}` |
| `McpStdioServerConfig` | `{"command": ..., "args": [...], "env": {...}}` — no `cwd` field |
| `AssistantMessage` | Has `.content: list[ContentBlock]`, `.usage: dict\|None`, `.message_id: str\|None` |
| `UserMessage` | Has `.content: str\|list[ContentBlock]` — tool results arrive here |
| `ResultMessage` | Has `.result`, `.total_cost_usd`, `.usage` (cumulative), `.model_usage` (per-model), `.stop_reason`, `.duration_ms` |
| `ToolUseBlock` | `.id`, `.name` (namespaced), `.input` |
| `ToolResultBlock` | `.tool_use_id`, `.content: str\|list[dict]\|None` |

---

## Smoke run findings and fixes

Run: `run_e28ac73b9c0a` (3 tasks, solar_panel slice, Brain HTTP engine)

| Finding | Root cause | Fix |
|---|---|---|
| `input_tokens: 48` for a $0.053 task | Accumulated per-`AssistantMessage` without dedup by `message_id` | Use `ResultMessage.usage` (SDK cumulative) |
| `_budget_exceeded: True` on tasks 2–3 ($0.218 and $0.116 / $1.00) | Heuristic `len(turns) >= budget.max_turns` fired on AssistantMessage count (48, 31) vs SDK turn count | Remove turn-count check; cost-only |
| HTTP MCP path works | Brain HTTP engine (`type: "http"`) connects successfully | No fix needed — confirmed working |
| exec_accuracy: 0.333, retrieval_recall populated | Trace shape correct; formatter and evaluators unaffected by runner change | — |

---

## Test strategy

All tests run without network, Docker, or SDK install. Fake SDK is injected via
`sys.modules`:

```python
fake = types.ModuleType("claude_agent_sdk")
fake.AssistantMessage = FakeAssistantMessage
# ... attach all types ...
async def _async_query(*, prompt, options):
    for msg in scripted_messages:
        yield msg
fake.query = _async_query
with patch.dict(sys.modules, {"claude_agent_sdk": fake}):
    trace = run_task_claude(...)
```

Key test assertions:
- Bare tool names in trace (not namespaced)
- Knowledge IDs extracted from retrieval tool only, via jmespath + `{"result": ...}` wrap
- `format_submission(trace, ...)` from bird-interact produces correct `pred_sqls` (formatter compat)
- `ResultMessage.usage` preferred over `model_usage` for token counts
- 30 AssistantMessages with $0.05 cost → no `_budget_exceeded` (validates the turn-count fix)
- `_budget_exceeded` set when cost ≥ limit or SDK stop_reason contains "budget"
- SDK not installed → `RuntimeError` mentioning `tasting[agent-sdk]`

---

## Open issues for next iteration

### 1. HTTP MCP — verify token counts end-to-end

The `ResultMessage.usage` fix resolves the structural bug, but the actual values
depend on the SDK correctly populating the field. The next smoke run should check:
- `input_tokens` is plausible (thousands for a multi-turn BIRD-Interact task)
- `token_cost.cost_usd` ≈ `input_tokens/1M * 3.0 + output_tokens/1M * 15.0` for Sonnet

If `usage` is still 0 in `ResultMessage`, fall back to per-message accumulation
**with deduplication by `message_id`**:

```python
seen_ids: set[str] = set()
# In AssistantMessage handler:
msg_id = getattr(msg, "message_id", None)
if msg_id and msg_id not in seen_ids:
    seen_ids.add(msg_id)
    usage = getattr(msg, "usage", None)
    if isinstance(usage, dict):
        input_tokens += int(usage.get("input_tokens", 0) or 0)
        output_tokens += int(usage.get("output_tokens", 0) or 0)
```

### 2. `max_turns` safety net

No turn limit is passed to the SDK (cost-only budget). For well-priced models and
reasonable tasks this is fine. Consider adding `engine.runtime.max_turns` support as
an optional engine-level override if runaway loops become a concern:

```python
engine_max_turns = (engine_cfg.get("runtime") or {}).get("max_turns")
options = sdk.ClaudeAgentOptions(
    max_turns=engine_max_turns,  # None = no limit
    max_budget_usd=budget.max_cost_usd,
    ...
)
```

The schema already supports `engine.runtime.max_turns` (integer ≥ 1).

### 3. Canonical tool descriptions (deferred by design)

V0 wrapped the engine in a proxy that rewrote tool descriptions to harness-controlled
neutral text, preventing engine authors from winning via persuasive descriptions. This
was explicitly deferred for V1 ("connect the engine MCP server as-is"). If description
neutrality becomes a fairness requirement, `mcp_canonical_proxy.py`
(`main:tasting/harness/engines/mcp_canonical_proxy.py`) is the reference implementation.

### 4. `allowed_tools` for stricter MCP isolation

The MCP docs note: "MCP tools require explicit permission before Claude can use them."
With `permission_mode="bypassPermissions"` this is bypassed, so all MCP tools are
callable without an explicit allowlist. If `bypassPermissions` is ever tightened, add:

```python
allowed_tools=[f"mcp__{server}__*" for server in mcp_servers.keys()],
```

This allowlists only tools from our configured servers.

### 5. `cost_usd` is a client-side SDK estimate

From the SDK docs:
> The `total_cost_usd` field is a client-side estimate computed locally from a price
> table bundled at build time. It can drift when pricing changes or the SDK version
> doesn't recognize a model. Use for development insight only.

For authoritative billing, use the Anthropic Usage and Cost API or the Console Usage
page. The `_budget_exceeded` flag uses this estimate as the cutoff — small overshoot
is acceptable; don't make financial decisions from it.

---

## Key invariants to preserve

Any future iteration on `core/runner_claude.py` must keep these properties:

1. **TastingTrace v1 shape is byte-identical to `runner.py:run_task` output.** The
   formatter, recall evaluator, and reporter read specific keys — do not rename or
   restructure `turns[].mcp_calls[]`, `token_cost`, `final_answer`.

2. **Tool names are bare.** `call["tool"]` must be `"execute_sql"`, not
   `"mcp__db_exec__execute_sql"`. `formatter.py` does string equality on these.

3. **Tool results in UserMessage, not AssistantMessage.** The SDK delivers
   `ToolResultBlock` inside `UserMessage.content`. Do not look for them in
   `AssistantMessage`.

4. **Non-dict tool results wrapped as `{"result": parsed}`.** `brain.engine.yaml` uses
   `knowledge_id_field: "result[*].source_document.body.id"` — the `result[*]` path
   requires wrapping. This mirrors `runner.py:131-137` exactly.

5. **`_budget_exceeded` is cost-only.** Turn count is NOT a budget signal.

6. **The loop fallback (`anthropic-loop`) is untouched.** All existing tests that mock
   `run_task` must keep passing. Any change to the SDK path must not touch the loop
   path code paths.
