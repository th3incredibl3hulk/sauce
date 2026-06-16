from __future__ import annotations

import json
import time
from dataclasses import dataclass, field
from typing import Any

import anthropic
import jmespath

from tasting.core.constants import MAX_TOOL_OUTPUT_BYTES
from tasting.core.pricing import compute_cost, get_pricing, _DEFAULT_MODEL


@dataclass
class BudgetPolicy:
    max_turns: int = 20
    max_cost_usd: float = 1.0


def _serialize_tool_output(obj: Any) -> tuple[str, bool]:
    """Serialize a tool output dict to JSON, truncating if over MAX_TOOL_OUTPUT_BYTES.

    Returns (serialized_str, was_truncated).
    """
    s = json.dumps(obj, default=str)
    if len(s.encode()) > MAX_TOOL_OUTPUT_BYTES:
        # Truncate on byte boundary to avoid splitting multi-byte chars mid-stream.
        truncated = s.encode()[:MAX_TOOL_OUTPUT_BYTES].decode("utf-8", errors="ignore")
        return truncated + "...[truncated]", True
    return s, False


def _extract_knowledge_ids(output: Any, id_field: str) -> list[str]:
    if not id_field or not isinstance(output, dict):
        return []
    result = jmespath.search(id_field, output)
    if result is None:
        return []
    if isinstance(result, list):
        return [str(r) for r in result if r is not None]
    return [str(result)]


def run_task(
    task,
    engine_decl: dict,
    mcp_client,
    budget: BudgetPolicy,
    run_id: str,
    benchmark: str,
    system_prompt: str | None = None,
    anthropic_client=None,
) -> dict:
    """Drive the MCP engine for one task. Returns a TastingTrace dict."""
    engine_cfg = engine_decl.get("engine", {})
    tools_cfg = engine_cfg.get("tools", {}) or {}
    retrieval_cfg = tools_cfg.get("retrieval") or {}
    retrieval_tool = retrieval_cfg.get("tool_name")
    knowledge_id_field = retrieval_cfg.get("knowledge_id_field", "")

    model_id = (engine_cfg.get("runtime") or {}).get("model") or _DEFAULT_MODEL
    input_per_m, output_per_m = get_pricing(model_id)

    turns: list[dict] = []
    turn_index = 0
    total_input_tokens = 0
    total_output_tokens = 0
    total_cost_usd = 0.0
    start_ms = int(time.time() * 1000)
    final_answer = ""

    client = anthropic_client or anthropic.Anthropic()
    available_tools = []
    tool_list = mcp_client.tools_list()
    for t in tool_list:
        available_tools.append({
            "name": t["name"],
            "description": t.get("description", ""),
            "input_schema": t.get("inputSchema", {"type": "object", "properties": {}}),
        })

    messages = [{"role": "user", "content": task.instructions}]

    api_kwargs: dict = {}
    if system_prompt:
        api_kwargs["system"] = system_prompt

    budget_exceeded = False

    while turn_index < budget.max_turns and total_cost_usd < budget.max_cost_usd:
        response = client.messages.create(
            model=model_id,
            max_tokens=4096,
            tools=available_tools,
            messages=messages,
            **api_kwargs,
        )

        usage = response.usage
        total_input_tokens += usage.input_tokens
        total_output_tokens += usage.output_tokens
        total_cost_usd += compute_cost(model_id, usage.input_tokens, usage.output_tokens)

        # Check cost immediately after the completion (before tool calls).
        # This prevents the full tool-call batch from running once budget is consumed.
        if total_cost_usd >= budget.max_cost_usd:
            budget_exceeded = True
            turns.append({
                "turn_index": turn_index,
                "role": "harness",
                "mcp_calls": [],
                "agent_output": "",
            })
            break

        mcp_calls: list[dict] = []
        assistant_text = ""
        tool_results = []

        for block in response.content:
            if block.type == "text":
                assistant_text = block.text
                final_answer = block.text
            elif block.type == "tool_use":
                tool_name = block.name
                tool_input = block.input or {}
                call_start = int(time.time() * 1000)
                try:
                    tool_output = mcp_client.call_tool(tool_name, tool_input)
                    if isinstance(tool_output, str):
                        try:
                            tool_output = json.loads(tool_output)
                        except (json.JSONDecodeError, ValueError):
                            pass
                    if not isinstance(tool_output, dict):
                        tool_output = {"result": tool_output}
                except Exception as exc:
                    tool_output = {"error": str(exc)}
                call_end = int(time.time() * 1000)

                knowledge_ids = []
                if tool_name == retrieval_tool and knowledge_id_field:
                    knowledge_ids = _extract_knowledge_ids(tool_output, knowledge_id_field)

                # Serialize before storing in trace and sending to Anthropic.
                # knowledge_ids extraction runs on the full output above, so truncation
                # here does not affect retrieval recall scoring.
                serialized, was_truncated = _serialize_tool_output(tool_output)
                call_entry: dict[str, Any] = {
                    "tool": tool_name,
                    "input": tool_input,
                    "output": tool_output,
                    "latency_ms": call_end - call_start,
                    "timestamp_ms": call_start,
                    "knowledge_ids_returned": knowledge_ids,
                }
                if was_truncated:
                    call_entry["output_truncated"] = True
                mcp_calls.append(call_entry)

                tool_results.append({
                    "type": "tool_result",
                    "tool_use_id": block.id,
                    "content": serialized,
                })

        turns.append({
            "turn_index": turn_index,
            "role": "harness",
            "mcp_calls": mcp_calls,
            "agent_output": assistant_text,
        })

        messages.append({"role": "assistant", "content": response.content})
        if response.stop_reason == "end_turn" or not tool_results:
            break
        messages.append({"role": "user", "content": tool_results})
        turn_index += 1

    end_ms = int(time.time() * 1000)

    trace: dict = {
        "schema_version": 1,
        "task_id": task.task_id,
        "benchmark": benchmark,
        "engine_declaration": engine_decl,
        "turns": turns,
        "final_answer": final_answer,
        "token_cost": {
            "model_id": model_id,
            "input_tokens": total_input_tokens,
            "output_tokens": total_output_tokens,
            "cost_usd": round(total_cost_usd, 6),
            "input_per_mtoken_usd": input_per_m,
            "output_per_mtoken_usd": output_per_m,
        },
        "duration_ms": end_ms - start_ms,
    }
    if budget_exceeded:
        trace["_budget_exceeded"] = True
    return trace
