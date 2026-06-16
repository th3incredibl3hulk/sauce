"""ClaudeAgentSDKRunner — drives each task with a fresh sandboxed Claude Code instance.

Uses the Claude Agent SDK (claude_agent_sdk ≥ 0.2) to run the real agent loop
per task. The SDK manages the full MCP connection lifecycle — the harness only
builds server config dicts.

Key design invariants
---------------------
* Produces the exact same TastingTrace v1 dict shape as core/runner.py:run_task
  so all downstream consumers (formatter, tasting_evaluators, reporter) are
  unaffected.
* Tool names stored BARE (e.g. ``execute_sql``), not SDK-namespaced
  (``mcp__db_exec__execute_sql``), matching what formatter.py pattern-matches.
* Engine MCP server connected as-is — no description rewriting, no proxy.
* Built-in Claude Code tools (Bash, Read, Write, …) are disabled via
  ``tools=[]`` so the agent's only surface is the configured MCP tools (engine
  + benchmark sidecars). ``disallowed_tools`` is a belt-and-suspenders guard.
* **Budget is cost-only** (``max_budget_usd``). No turn limit is passed to the
  SDK; the per-task cost ceiling is the only hard stop.
* **Token counting** uses ``ResultMessage.usage`` (SDK's own cumulative total)
  rather than accumulating per-message counts. Per-message usage requires
  deduplication by ``message_id`` (parallel tool calls share a message ID);
  the SDK's cumulative total avoids that complexity.
* **Recall tracking** works on this runner. Brain's ``mcp.NewToolResultStructured``
  places the results JSON in the text content list, so the SDK surfaces it via
  ``ToolResultBlock.content``. ``_extract_knowledge_ids`` / ``retrieval_recall@k``
  work correctly.
"""
from __future__ import annotations

import asyncio
import json
import time
from typing import Any

from tasting.core.pricing import _DEFAULT_MODEL, get_pricing
from tasting.core.runner import BudgetPolicy, _extract_knowledge_ids, _serialize_tool_output

# All Claude Code built-in tools are disabled via tools=[], so this denylist
# is belt-and-suspenders against any tool that slips through that mechanism.
# Keep as a named constant so tests can assert coverage.
_DISALLOWED_BUILTINS: list[str] = [
    "WebSearch", "WebFetch", "ToolSearch", "AskUserQuestion", "Agent",
    "Task", "Bash", "Read", "Write", "Edit", "MultiEdit",
    "NotebookEdit", "Glob", "Grep", "TodoWrite",
]


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _bare_tool_name(name: str) -> str:
    """Strip the ``mcp__<server>__`` prefix from an SDK-namespaced tool name.

    >>> _bare_tool_name("mcp__db_exec__execute_sql")
    'execute_sql'
    >>> _bare_tool_name("search_notes")
    'search_notes'
    >>> _bare_tool_name("mcp__engine__tool__with__underscores")
    'tool__with__underscores'
    """
    if name.startswith("mcp__"):
        return name.split("__", 2)[-1]
    return name


def _extract_tool_result_text(block: Any) -> str:
    """Extract text from a ToolResultBlock whose content is str|list[dict]|None.

    When Brain's search_context returns results, the JSON lands in
    ToolResultBlock.content and is parseable here, allowing jmespath extraction
    of ``results[*].source_document.body.id`` for retrieval_recall@k scoring.

    Precondition: the ``source_document`` branch must be live in Brain (the
    merge conflict in mcp_output.go must be resolved in its favour). Verify:
      jq '.results[0].source_document.body.id' from a live search response
    must return an integer, not null.
    """
    content = getattr(block, "content", None)
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, dict):
                parts.append(item.get("text", ""))
            elif hasattr(item, "text"):
                parts.append(getattr(item, "text") or "")
        return "\n".join(p for p in parts if p)
    return str(content)


def _extract_result_tokens(msg: Any) -> tuple[int, int]:
    """Return (input_tokens, output_tokens) from a ResultMessage.

    Prefers ``ResultMessage.usage`` (SDK's own cumulative total across all
    steps) over the per-model ``model_usage`` breakdown. This avoids the
    per-message deduplication issue: parallel tool calls produce multiple
    ``AssistantMessage`` objects with the same ``message_id`` and identical
    per-step usage, which would inflate counts if summed naively.

    Falls back to summing ``model_usage`` entries if ``usage`` is absent.
    """
    # ResultMessage.usage is the SDK-maintained cumulative total
    usage = getattr(msg, "usage", None)
    if isinstance(usage, dict):
        # Prompt caching splits input tokens across three fields; sum all three.
        inp = (
            int(usage.get("input_tokens", 0) or 0)
            + int(usage.get("cache_read_input_tokens", 0) or 0)
            + int(usage.get("cache_creation_input_tokens", 0) or 0)
        )
        out = int(usage.get("output_tokens", 0) or 0)
        if inp or out:
            return inp, out

    # Fallback: sum per-model breakdown from ResultMessage.model_usage
    mu = getattr(msg, "model_usage", None)
    if isinstance(mu, dict):
        inp = out = 0
        for entry in mu.values():
            if isinstance(entry, dict):
                inp += int(entry.get("input_tokens", 0) or 0)
                inp += int(entry.get("cache_read_input_tokens", 0) or 0)
                inp += int(entry.get("cache_creation_input_tokens", 0) or 0)
                out += int(entry.get("output_tokens", 0) or 0)
        if inp or out:
            return inp, out

    return 0, 0


# ---------------------------------------------------------------------------
# Core async driver
# ---------------------------------------------------------------------------

async def _drive(
    sdk: Any,
    prompt: str,
    options: Any,
    retrieval_tool: str | None,
    knowledge_id_field: str,
) -> dict:
    """Consume sdk.query stream and accumulate TastingTrace-compatible data.

    Returns a dict with: turns, final_answer, cost_usd, input_tokens,
    output_tokens, duration_ms, budget_exceeded.
    """
    turns: list[dict] = []
    final_answer = ""
    cost_usd = 0.0
    duration_ms = 0
    input_tokens = 0
    output_tokens = 0
    budget_exceeded = False

    # pending[tool_use_id] = (turn_idx, call_idx, start_ms)
    pending: dict[str, tuple[int, int, int]] = {}
    turn_index = 0

    async for msg in sdk.query(prompt=prompt, options=options):
        if isinstance(msg, sdk.AssistantMessage):
            assistant_text_parts: list[str] = []
            tool_blocks: list[Any] = []

            for block in (msg.content or []):
                if isinstance(block, sdk.TextBlock):
                    assistant_text_parts.append(block.text)
                elif isinstance(block, sdk.ToolUseBlock):
                    tool_blocks.append(block)
                # ThinkingBlock and ServerToolUseBlock silently skipped

            agent_output = "\n".join(assistant_text_parts)
            if agent_output:
                final_answer = agent_output  # last non-empty wins (mirrors runner.py:124)

            # One turn per AssistantMessage (assistant reasoning + tool calls).
            # Token counts are NOT accumulated here — the SDK's cumulative total
            # on ResultMessage.usage is authoritative and avoids dedup issues.
            now_ms = int(time.time() * 1000)
            mcp_calls: list[dict] = []
            for block in tool_blocks:
                bare = _bare_tool_name(block.name)
                call_idx = len(mcp_calls)
                call_entry: dict[str, Any] = {
                    "tool": bare,
                    "input": dict(block.input) if block.input else {},
                    "output": {},
                    "latency_ms": 0,
                    "timestamp_ms": now_ms,
                    "knowledge_ids_returned": [],
                }
                mcp_calls.append(call_entry)
                pending[block.id] = (turn_index, call_idx, now_ms)

            turns.append({
                "turn_index": turn_index,
                "role": "harness",
                "mcp_calls": mcp_calls,
                "agent_output": agent_output,
            })
            turn_index += 1

        elif isinstance(msg, sdk.UserMessage):
            # Tool results arrive in UserMessage (not AssistantMessage) per SDK spec.
            content = msg.content
            if not isinstance(content, list):
                continue
            now_ms = int(time.time() * 1000)
            for block in content:
                if not isinstance(block, sdk.ToolResultBlock):
                    continue
                raw = _extract_tool_result_text(block)

                # Reproduce runner.py:131-137: json.loads then wrap non-dict
                # as {"result": ...} so jmespath paths like
                # result[*].source_document.body.id resolve correctly.
                try:
                    parsed: Any = json.loads(raw)
                except (json.JSONDecodeError, ValueError):
                    parsed = raw
                if not isinstance(parsed, dict):
                    output: dict = {"result": parsed}
                else:
                    output = parsed

                loc = pending.pop(block.tool_use_id, None)
                if loc is None:
                    continue
                t_idx, c_idx, start_ms = loc

                call_entry = turns[t_idx]["mcp_calls"][c_idx]
                _, was_truncated = _serialize_tool_output(output)
                call_entry["output"] = output
                call_entry["latency_ms"] = now_ms - start_ms
                if was_truncated:
                    call_entry["output_truncated"] = True

                # Knowledge ID extraction (retrieval tool only)
                if retrieval_tool and call_entry["tool"] == retrieval_tool and knowledge_id_field:
                    call_entry["knowledge_ids_returned"] = _extract_knowledge_ids(
                        output, knowledge_id_field
                    )

        elif isinstance(msg, sdk.ResultMessage):
            final_answer = msg.result or final_answer
            cost_usd = float(getattr(msg, "total_cost_usd", None) or 0.0)
            duration_ms = int(getattr(msg, "duration_ms", 0) or 0)

            # Use ResultMessage.usage (SDK cumulative) for authoritative token counts.
            input_tokens, output_tokens = _extract_result_tokens(msg)

            # Budget stop: the SDK emits a stop_reason when it halts due to budget.
            stop_reason = (getattr(msg, "stop_reason", None) or "").lower()
            if "budget" in stop_reason or "max_turns" in stop_reason:
                budget_exceeded = True

    return {
        "turns": turns,
        "final_answer": final_answer,
        "cost_usd": round(cost_usd, 6),
        "input_tokens": input_tokens,
        "output_tokens": output_tokens,
        "duration_ms": duration_ms,
        "budget_exceeded": budget_exceeded,
    }


# ---------------------------------------------------------------------------
# Public entrypoint
# ---------------------------------------------------------------------------

def run_task_claude(
    task: Any,
    engine_decl: dict,
    mcp_servers: dict,
    budget: BudgetPolicy,
    _run_id: str,  # unused here; in signature for API symmetry with run_task
    benchmark: str,
    system_prompt: str | None = None,
    cwd: str | None = None,
    disallowed_tools: list[str] | None = None,
) -> dict:
    """Drive one task with a sandboxed Claude Code instance.

    Returns a TastingTrace v1 dict with the same shape as core/runner.py:run_task.

    Budget is **cost-only**: ``max_budget_usd`` is passed to the SDK as the sole
    hard stop. No turn limit is imposed — the agent runs until the task completes
    or the cost ceiling is hit.

    Parameters
    ----------
    task:
        TastingTask — must have ``task_id`` and ``instructions`` attributes.
    engine_decl:
        Full parsed tasting.engine.yaml dict.
    mcp_servers:
        SDK mcp_servers config dict: ``{server_name: McpServerConfig}``.
        Built by orchestrator._engine_server_entry_sdk +
        _sidecar_server_entries_sdk + _per_task_server_entries_sdk.
    budget:
        ``max_cost_usd`` is passed to the SDK. ``max_turns`` is ignored by
        the SDK runner (cost is the only budget control).
    _run_id:
        Unused in this runner; present for API symmetry with run_task.
    benchmark:
        Stored verbatim in the produced TastingTrace.
    system_prompt:
        Optional system prompt string (loaded from package by orchestrator).
    cwd:
        Working directory for the Claude Code process (typically the benchmark
        package directory so relative sidecar paths resolve correctly).
    disallowed_tools:
        Optional list of fully-namespaced tool names to add to the SDK denylist,
        in addition to ``_DISALLOWED_BUILTINS``.  Typically expanded from bare
        names by the orchestrator (e.g. ``["mcp__db_exec__get_schema"]``).
    """
    try:
        import claude_agent_sdk as sdk
    except ImportError as exc:
        raise RuntimeError(
            "claude-agent-sdk not installed. "
            "Run: uv pip install 'tasting[agent-sdk]'"
        ) from exc

    engine_cfg = engine_decl.get("engine", {})
    tools_cfg = engine_cfg.get("tools") or {}
    retrieval_cfg = tools_cfg.get("retrieval") or {}
    retrieval_tool: str | None = retrieval_cfg.get("tool_name")
    knowledge_id_field: str = retrieval_cfg.get("knowledge_id_field", "")
    model_id: str = (engine_cfg.get("runtime") or {}).get("model") or _DEFAULT_MODEL
    input_per_m, output_per_m = get_pricing(model_id)

    start_ms = int(time.time() * 1000)

    options = sdk.ClaudeAgentOptions(
        system_prompt=system_prompt,
        model=model_id,
        # Cost-only budget: max_turns is NOT passed to the SDK so it does not
        # artificially stop a task that's within budget. The agent runs until
        # the task completes naturally or max_budget_usd is hit.
        max_budget_usd=budget.max_cost_usd,
        mcp_servers=mcp_servers,
        strict_mcp_config=True,          # ignore project .mcp.json + user settings
        permission_mode="bypassPermissions",
        setting_sources=[],              # prevent ~/.claude settings from leaking in
        tools=[],                        # disable ALL built-in Claude Code tools
        disallowed_tools=_DISALLOWED_BUILTINS + (disallowed_tools or []),  # belt-and-suspenders
        cwd=cwd,                         # benchmark package dir so sidecar paths resolve
    )

    result = asyncio.run(
        _drive(sdk, task.instructions, options, retrieval_tool, knowledge_id_field)
    )

    end_ms = int(time.time() * 1000)
    # Prefer the SDK's own duration (it accounts for the full CLI runtime).
    duration_ms = result["duration_ms"] or (end_ms - start_ms)

    trace: dict = {
        "schema_version": 1,
        "task_id": task.task_id,
        "benchmark": benchmark,
        "engine_declaration": engine_decl,
        "turns": result["turns"],
        "final_answer": result["final_answer"],
        "token_cost": {
            "model_id": model_id,
            "input_tokens": result["input_tokens"],
            "output_tokens": result["output_tokens"],
            "cost_usd": result["cost_usd"],
            "input_per_mtoken_usd": input_per_m,
            "output_per_mtoken_usd": output_per_m,
        },
        "duration_ms": duration_ms,
    }
    # _budget_exceeded: cost-based only. Stop-reason from SDK is authoritative;
    # cost-at-limit is the heuristic fallback for when stop_reason isn't emitted.
    if result["budget_exceeded"] or result["cost_usd"] >= budget.max_cost_usd:
        trace["_budget_exceeded"] = True
    return trace
