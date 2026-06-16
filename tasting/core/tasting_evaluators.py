from __future__ import annotations

from typing import Any

# Bound the number of unique IDs tracked across all retrieval calls in a trace.
# A misbehaving MCP server returning thousands of IDs per call cannot skew memory
# or recall scores. Since k ∈ {1, 5, 10} in all current benchmarks, 1000 is generous.
_MAX_RETRIEVED_IDS_TRACKED = 1000


def retrieval_recall_at_k(
    trace: dict,
    gold_ids: list[str],
    k: int,
) -> float | None:
    """
    Compute recall@k for retrieval calls in a trace.
    Returns None if gold_ids is empty (metric undefined).
    """
    if not gold_ids:
        return None
    gold_set = set(gold_ids)
    seen_order: list[str] = []
    seen_set: set[str] = set()
    for turn in trace.get("turns", []):
        for call in turn.get("mcp_calls", []):
            if len(seen_set) >= _MAX_RETRIEVED_IDS_TRACKED:
                break
            for kid in call.get("knowledge_ids_returned", []):
                if kid not in seen_set:
                    seen_order.append(kid)
                    seen_set.add(kid)
                    if len(seen_set) >= _MAX_RETRIEVED_IDS_TRACKED:
                        break
    top_k = seen_order[:k]
    hits = sum(1 for kid in top_k if kid in gold_set)
    return hits / len(gold_set)


def cost_and_turns(trace: dict) -> dict[str, Any]:
    token_cost = trace.get("token_cost") or {}
    cost_usd = token_cost.get("cost_usd", 0.0)
    turn_count = len(trace.get("turns", []))
    total_latency = sum(
        call.get("latency_ms", 0)
        for turn in trace.get("turns", [])
        for call in turn.get("mcp_calls", [])
    )
    return {
        "cost_usd": cost_usd,
        "turn_count": turn_count,
        "latency_ms": total_latency or trace.get("duration_ms", 0),
    }


def retrieval_invocations(trace: dict, retrieval_tool: str | None) -> int:
    """Count how many times the retrieval tool was called in a trace.

    This is the primary guard against the "CE was never queried" confound:
    a null accuracy delta between a Brain run and a noop run is only
    meaningful if retrieval_invocations > 0. When this is 0, the context
    engine had no chance to contribute and the comparison is uninformative.

    NOTE: on the claude-sdk runner, the SDK's ToolResultBlock does not
    expose MCP structuredContent — Brain emits knowledge IDs only there —
    so recall@k cannot be extracted. retrieval_invocations (a simple call
    count from mcp_calls) works correctly regardless of structuredContent.
    """
    if not retrieval_tool:
        return 0
    return sum(
        1
        for turn in trace.get("turns", [])
        for call in turn.get("mcp_calls", [])
        if call.get("tool") == retrieval_tool
    )
