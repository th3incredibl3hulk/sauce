"""Tests for core/runner_claude.py — no live Claude Code or SDK install required.

Uses sys.modules injection to fake the claude_agent_sdk import so the runner
can be exercised without a real API call or SDK installation.
"""
from __future__ import annotations

import dataclasses
import json
import sys
import types
from typing import Any
from unittest.mock import patch

import pytest

from tasting.core.runner import BudgetPolicy
from tasting.core.runner_claude import (
    _DISALLOWED_BUILTINS,
    _bare_tool_name,
    _extract_tool_result_text,
    _extract_result_tokens,
    run_task_claude,
)


# ---------------------------------------------------------------------------
# Fake SDK types and helpers
# ---------------------------------------------------------------------------

@dataclasses.dataclass
class FakeTextBlock:
    text: str


@dataclasses.dataclass
class FakeToolUseBlock:
    id: str
    name: str
    input: dict


@dataclasses.dataclass
class FakeToolResultBlock:
    tool_use_id: str
    content: Any


@dataclasses.dataclass
class FakeAssistantMessage:
    content: list
    model: str = "claude-test"
    usage: dict | None = None


@dataclasses.dataclass
class FakeUserMessage:
    content: Any


@dataclasses.dataclass
class FakeResultMessage:
    result: str | None = None
    total_cost_usd: float = 0.05
    duration_ms: int = 1000
    num_turns: int = 1
    model_usage: dict | None = None
    stop_reason: str | None = None
    is_error: bool = False
    subtype: str = "success"


def _make_fake_sdk(scripted_messages: list):
    """Build a fake claude_agent_sdk module that yields scripted_messages from query()."""
    fake = types.ModuleType("claude_agent_sdk")

    # Attach block/message types
    fake.TextBlock = FakeTextBlock
    fake.ToolUseBlock = FakeToolUseBlock
    fake.ToolResultBlock = FakeToolResultBlock
    fake.AssistantMessage = FakeAssistantMessage
    fake.UserMessage = FakeUserMessage
    fake.ResultMessage = FakeResultMessage
    fake.ThinkingBlock = type("ThinkingBlock", (), {})
    fake.ServerToolUseBlock = type("ServerToolUseBlock", (), {})
    fake.ServerToolResultBlock = type("ServerToolResultBlock", (), {})

    # ClaudeAgentOptions as a simple dict-like
    fake.ClaudeAgentOptions = lambda **kw: kw

    async def _async_query(*, prompt, options):
        for msg in scripted_messages:
            yield msg

    fake.query = _async_query
    return fake


def _make_task(task_id="t1", instructions="Do something"):
    """Create a minimal task-like object."""
    task = types.SimpleNamespace(task_id=task_id, instructions=instructions)
    return task


def _minimal_engine_decl(retrieval_tool="search", knowledge_id_field="result[*].id"):
    return {
        "engine": {
            "name": "test-engine",
            "version": "1.0",
            "mcp_server_url": "http://localhost:9999/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": retrieval_tool,
                    "knowledge_id_field": knowledge_id_field,
                }
            },
        }
    }


def _run(engine_decl, messages, budget=None, mcp_servers=None) -> dict:
    """Install fake SDK and call run_task_claude."""
    fake_sdk = _make_fake_sdk(messages)
    budget = budget or BudgetPolicy(max_turns=10, max_cost_usd=1.0)
    mcp_servers = mcp_servers or {}
    with patch.dict(sys.modules, {"claude_agent_sdk": fake_sdk}):
        return run_task_claude(
            _make_task(), engine_decl, mcp_servers, budget, "run_test", "bench_test"
        )


# ---------------------------------------------------------------------------
# Tests: _bare_tool_name
# ---------------------------------------------------------------------------

def test_bare_tool_name_strips_prefix():
    assert _bare_tool_name("mcp__db_exec__execute_sql") == "execute_sql"


def test_bare_tool_name_strips_engine_prefix():
    assert _bare_tool_name("mcp__engine__search_notes") == "search_notes"


def test_bare_tool_name_passthrough():
    assert _bare_tool_name("search_notes") == "search_notes"


def test_bare_tool_name_double_underscore_in_tool_name():
    """Tool names that contain __ internally must survive stripping."""
    assert _bare_tool_name("mcp__engine__tool__with__underscores") == "tool__with__underscores"


# ---------------------------------------------------------------------------
# Tests: _extract_tool_result_text
# ---------------------------------------------------------------------------

def test_extract_tool_result_text_string():
    block = FakeToolResultBlock(tool_use_id="x", content='{"rows":[]}')
    assert _extract_tool_result_text(block) == '{"rows":[]}'


def test_extract_tool_result_text_none():
    block = FakeToolResultBlock(tool_use_id="x", content=None)
    assert _extract_tool_result_text(block) == ""


def test_extract_tool_result_text_list_of_dict():
    block = FakeToolResultBlock(tool_use_id="x", content=[{"type": "text", "text": "hello"}])
    assert _extract_tool_result_text(block) == "hello"


# ---------------------------------------------------------------------------
# Tests: _extract_model_usage
# ---------------------------------------------------------------------------

def test_extract_result_tokens_prefers_usage_field():
    """ResultMessage.usage (cumulative) takes priority over model_usage breakdown."""
    msg = FakeResultMessage(
        model_usage={
            "claude-opus": {"input_tokens": 100, "output_tokens": 50},
        }
    )
    # Inject a .usage attribute with higher values to confirm priority
    msg.usage = {"input_tokens": 500, "output_tokens": 200}
    inp, out = _extract_result_tokens(msg)
    assert inp == 500
    assert out == 200


def test_extract_result_tokens_includes_cache_tokens_in_usage():
    """cache_read and cache_creation tokens are summed into inp when present."""
    msg = FakeResultMessage(model_usage=None)
    msg.usage = {
        "input_tokens": 18,
        "cache_read_input_tokens": 9000,
        "cache_creation_input_tokens": 500,
        "output_tokens": 1284,
    }
    inp, out = _extract_result_tokens(msg)
    assert inp == 18 + 9000 + 500
    assert out == 1284


def test_extract_result_tokens_falls_back_to_model_usage():
    """Falls back to model_usage when usage is absent."""
    msg = FakeResultMessage(
        model_usage={
            "claude-opus": {"input_tokens": 100, "output_tokens": 50},
            "claude-sonnet": {"input_tokens": 200, "output_tokens": 80},
        }
    )
    # No .usage attribute on FakeResultMessage by default
    inp, out = _extract_result_tokens(msg)
    assert inp == 300
    assert out == 130


def test_extract_result_tokens_model_usage_includes_cache_tokens():
    """model_usage fallback also sums cache tokens per model entry."""
    msg = FakeResultMessage(
        model_usage={
            "claude-sonnet": {
                "input_tokens": 18,
                "cache_read_input_tokens": 5000,
                "cache_creation_input_tokens": 200,
                "output_tokens": 800,
            },
        }
    )
    inp, out = _extract_result_tokens(msg)
    assert inp == 18 + 5000 + 200
    assert out == 800


def test_extract_result_tokens_none():
    msg = FakeResultMessage(model_usage=None)
    assert _extract_result_tokens(msg) == (0, 0)


# ---------------------------------------------------------------------------
# Tests: _DISALLOWED_BUILTINS
# ---------------------------------------------------------------------------

def test_disallowed_builtins_non_empty():
    assert len(_DISALLOWED_BUILTINS) > 0


def test_disallowed_builtins_contains_core_tools():
    for tool in ("Bash", "Read", "Write", "WebSearch", "WebFetch", "Agent"):
        assert tool in _DISALLOWED_BUILTINS, f"{tool} missing from _DISALLOWED_BUILTINS"


# ---------------------------------------------------------------------------
# Tests: SDK not installed
# ---------------------------------------------------------------------------

def test_sdk_not_installed_raises():
    """Blacklisting the SDK in sys.modules must raise RuntimeError with install hint."""
    # sys.modules[key] = None causes `import key` to raise ImportError (Python blacklist sentinel).
    saved = sys.modules.get("claude_agent_sdk", _MISSING)
    sys.modules["claude_agent_sdk"] = None  # type: ignore[assignment]
    try:
        with pytest.raises(RuntimeError, match="tasting\\[agent-sdk\\]"):
            run_task_claude(
                _make_task(), _minimal_engine_decl(), {}, BudgetPolicy(), "r", "b"
            )
    finally:
        if saved is _MISSING:
            sys.modules.pop("claude_agent_sdk", None)
        else:
            sys.modules["claude_agent_sdk"] = saved


_MISSING = object()  # sentinel for sys.modules test


# ---------------------------------------------------------------------------
# Tests: event → trace mapping
# ---------------------------------------------------------------------------

def test_single_tool_call_maps_to_turn():
    """One AssistantMessage(ToolUseBlock) + UserMessage(ToolResultBlock) → 1 turn."""
    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__db_exec__execute_sql", input={"sql": "SELECT 1"}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content='{"rows":[["1"]]}'),
        ]),
        FakeResultMessage(result="done", total_cost_usd=0.01, duration_ms=500),
    ]
    trace = _run(_minimal_engine_decl(), messages)

    assert trace["schema_version"] == 1
    assert trace["task_id"] == "t1"
    assert trace["final_answer"] == "done"
    assert trace["token_cost"]["cost_usd"] == pytest.approx(0.01)
    assert "input_per_mtoken_usd" in trace["token_cost"]
    assert "output_per_mtoken_usd" in trace["token_cost"]

    assert len(trace["turns"]) == 1
    turn = trace["turns"][0]
    assert turn["turn_index"] == 0
    assert turn["role"] == "harness"
    assert len(turn["mcp_calls"]) == 1

    call = turn["mcp_calls"][0]
    assert call["tool"] == "execute_sql"          # bare name, not mcp__db_exec__execute_sql
    assert call["input"] == {"sql": "SELECT 1"}
    assert call["output"] == {"rows": [["1"]]}
    assert call["latency_ms"] >= 0
    assert call["knowledge_ids_returned"] == []    # not retrieval tool


def test_text_only_turn_recorded():
    """An AssistantMessage with only text (no tools) must still produce a turn."""
    messages = [
        FakeAssistantMessage(content=[FakeTextBlock(text="I'll help you.")]),
        FakeResultMessage(result="I'll help you.", total_cost_usd=0.002),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    assert len(trace["turns"]) == 1
    assert trace["turns"][0]["agent_output"] == "I'll help you."
    assert trace["turns"][0]["mcp_calls"] == []


def test_retrieval_knowledge_ids_extracted():
    """Retrieval tool results should populate knowledge_ids_returned via knowledge_id_field."""
    engine_decl = _minimal_engine_decl(
        retrieval_tool="search",
        knowledge_id_field="result[*].id",
    )
    # Tool result: bare JSON array — runner wraps as {"result": [...]}
    tool_result_text = json.dumps([{"id": "kb-4"}, {"id": "kb-11"}])
    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__engine__search", input={"q": "revenue"}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content=tool_result_text),
        ]),
        FakeResultMessage(result="Found results."),
    ]
    trace = _run(engine_decl, messages)
    call = trace["turns"][0]["mcp_calls"][0]
    assert call["tool"] == "search"
    assert set(call["knowledge_ids_returned"]) == {"kb-4", "kb-11"}


def test_tool_results_arrive_in_user_message():
    """Tool results MUST come via UserMessage, not AssistantMessage."""
    engine_decl = _minimal_engine_decl(retrieval_tool="search", knowledge_id_field="result[*].id")
    tool_result_text = json.dumps([{"id": "kb-99"}])
    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__engine__search", input={"q": "x"}),
        ]),
        # Result in UserMessage (correct SDK behaviour)
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content=tool_result_text),
        ]),
        FakeResultMessage(result="Done."),
    ]
    trace = _run(engine_decl, messages)
    call = trace["turns"][0]["mcp_calls"][0]
    assert call["output"] == {"result": [{"id": "kb-99"}]}
    assert "kb-99" in call["knowledge_ids_returned"]


def test_multiple_turns():
    """Multiple AssistantMessages → multiple turns with correct turn_index."""
    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__db__execute_sql", input={"sql": "SELECT 1"}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content='{"rows":[]}'),
        ]),
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u2", name="mcp__db__execute_sql", input={"sql": "SELECT 2"}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u2", content='{"rows":[]}'),
        ]),
        FakeResultMessage(result="Done after 2 turns."),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    assert len(trace["turns"]) == 2
    assert trace["turns"][0]["turn_index"] == 0
    assert trace["turns"][1]["turn_index"] == 1


def test_formatter_compat_bare_tool_name():
    """The produced trace must work with bird-interact formatter.py.

    formatter.py checks call["tool"] == "submit_sql" and reads call["input"]["sql"].
    """
    import importlib.util
    from pathlib import Path

    # formatter.py lives in benchmarks/bird-interact@1.0.0/ (dir name has hyphens/@)
    formatter_path = (
        Path(__file__).parent.parent
        / "benchmarks"
        / "bird-interact@1.0.0"
        / "formatter.py"
    )
    spec = importlib.util.spec_from_file_location("bird_interact_formatter", formatter_path)
    assert spec and spec.loader, f"Could not load formatter from {formatter_path}"
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    format_submission = mod.format_submission

    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__db_exec__execute_sql", input={"sql": "SELECT a FROM b"}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content='{"rows":[]}'),
        ]),
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u2", name="mcp__db_exec__submit_sql", input={"sql": "SELECT final FROM t"}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u2", content='{"status":"ok"}'),
        ]),
        FakeResultMessage(result="Done."),
    ]
    trace = _run(_minimal_engine_decl(), messages)

    task_metadata = {
        "instance_id": "test_task",
        "db_id": "solar_panel",
        "sol_sql": "SELECT 1",
        "conditions": [],
        "test_cases": [],
        "num_ambiguities": 0,
        "external_knowledge": [],
        "question": "What?",
        "evidence": "",
    }

    submission = format_submission(trace, task_metadata)
    # submit_sql wins over execute_sql per formatter logic
    assert submission["pred_sqls"] == ["SELECT final FROM t"]


def test_budget_exceeded_flag_on_cost():
    """_budget_exceeded must be True when cost_usd >= max_cost_usd."""
    budget = BudgetPolicy(max_turns=20, max_cost_usd=0.01)
    messages = [
        FakeAssistantMessage(content=[FakeTextBlock(text="hi")]),
        FakeResultMessage(result="hi", total_cost_usd=0.05, stop_reason=None),
    ]
    trace = _run(_minimal_engine_decl(), messages, budget=budget)
    assert trace.get("_budget_exceeded") is True


def test_no_budget_exceeded_flag_when_within_budget():
    budget = BudgetPolicy(max_turns=20, max_cost_usd=1.0)
    messages = [
        FakeAssistantMessage(content=[FakeTextBlock(text="hi")]),
        FakeResultMessage(result="hi", total_cost_usd=0.001),
    ]
    trace = _run(_minimal_engine_decl(), messages, budget=budget)
    assert "_budget_exceeded" not in trace


def test_budget_exceeded_via_stop_reason():
    """SDK stop_reason containing 'budget' should set _budget_exceeded."""
    budget = BudgetPolicy(max_turns=20, max_cost_usd=10.0)
    messages = [
        FakeAssistantMessage(content=[FakeTextBlock(text="turn1")]),
        FakeResultMessage(result="turn1", total_cost_usd=0.001, stop_reason="max_budget"),
    ]
    trace = _run(_minimal_engine_decl(), messages, budget=budget)
    assert trace.get("_budget_exceeded") is True


def test_many_turns_within_budget_not_flagged():
    """Many AssistantMessages within cost budget must NOT set _budget_exceeded.

    This is the fix for the false-positive in the smoke run: tasks with many
    AssistantMessages (> old max_turns=20) were being flagged even when cost
    was well under the limit. Turn count is no longer part of the heuristic.
    """
    budget = BudgetPolicy(max_turns=20, max_cost_usd=1.0)
    # 30 "turns" (AssistantMessages) but only $0.05 cost
    messages = (
        [FakeAssistantMessage(content=[FakeTextBlock(text=f"step {i}")]) for i in range(30)]
        + [FakeResultMessage(result="done", total_cost_usd=0.05)]
    )
    trace = _run(_minimal_engine_decl(), messages, budget=budget)
    assert "_budget_exceeded" not in trace


def test_token_cost_has_pricing_fields():
    """reporter.py reads input_per_mtoken_usd / output_per_mtoken_usd."""
    messages = [
        FakeAssistantMessage(content=[FakeTextBlock(text="ok")]),
        FakeResultMessage(result="ok"),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    tc = trace["token_cost"]
    assert "input_per_mtoken_usd" in tc
    assert "output_per_mtoken_usd" in tc
    assert isinstance(tc["input_per_mtoken_usd"], (int, float))
    assert isinstance(tc["output_per_mtoken_usd"], (int, float))


def test_dict_tool_output_not_wrapped():
    """If the tool result is already a dict, it must NOT be wrapped in {"result":...}."""
    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__db__get_schema", input={}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content='{"tables":["t1","t2"]}'),
        ]),
        FakeResultMessage(result="done"),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    assert trace["turns"][0]["mcp_calls"][0]["output"] == {"tables": ["t1", "t2"]}


def test_non_json_output_wrapped():
    """Plain-text (non-JSON) tool output must be wrapped as {"result": ...}."""
    messages = [
        FakeAssistantMessage(content=[
            FakeToolUseBlock(id="u1", name="mcp__db__ping", input={}),
        ]),
        FakeUserMessage(content=[
            FakeToolResultBlock(tool_use_id="u1", content="pong"),
        ]),
        FakeResultMessage(result="done"),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    assert trace["turns"][0]["mcp_calls"][0]["output"] == {"result": "pong"}


def test_final_answer_from_result_message():
    messages = [
        FakeResultMessage(result="The answer is 42."),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    assert trace["final_answer"] == "The answer is 42."


def test_final_answer_fallback_to_last_assistant_text():
    """If ResultMessage.result is empty, use the last assistant text block."""
    messages = [
        FakeAssistantMessage(content=[FakeTextBlock(text="I think the answer is 42.")]),
        FakeResultMessage(result=None),
    ]
    trace = _run(_minimal_engine_decl(), messages)
    assert trace["final_answer"] == "I think the answer is 42."


def test_trace_has_correct_schema_version():
    messages = [FakeResultMessage(result="x")]
    trace = _run(_minimal_engine_decl(), messages)
    assert trace["schema_version"] == 1


def test_trace_stores_engine_declaration():
    engine_decl = _minimal_engine_decl()
    messages = [FakeResultMessage(result="x")]
    trace = _run(engine_decl, messages)
    assert trace["engine_declaration"] == engine_decl
