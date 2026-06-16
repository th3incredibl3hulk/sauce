import json
from unittest.mock import MagicMock, patch

import pytest

from tasting.core.runner import BudgetPolicy, _extract_knowledge_ids, run_task
from tasting.core.task import TastingTask


_ENGINE = {
    "engine": {
        "name": "test",
        "version": "1.0",
        "mcp_server_url": "http://localhost/mcp",
        "tools": {
            "retrieval": {"tool_name": "search", "knowledge_id_field": "results[*].id"},
            "sql_execution": {"tool_name": "exec_sql"},
        },
    }
}
_TASK = TastingTask("t1", "What is the answer?", {"db": "test"}, {})


def test_extract_knowledge_ids_scalar():
    ids = _extract_knowledge_ids({"result": {"id": "kb1"}}, "result.id")
    assert ids == ["kb1"]


def test_extract_knowledge_ids_array():
    out = {"results": [{"id": "kb1"}, {"id": "kb2"}]}
    ids = _extract_knowledge_ids(out, "results[*].id")
    assert ids == ["kb1", "kb2"]


def test_extract_knowledge_ids_none():
    assert _extract_knowledge_ids({}, "result.id") == []


def test_extract_knowledge_ids_non_dict():
    assert _extract_knowledge_ids("not a dict", "x") == []


def _make_mock_response(text="answer", stop_reason="end_turn", tool_use=None):
    mock = MagicMock()
    mock.stop_reason = stop_reason
    mock.usage.input_tokens = 100
    mock.usage.output_tokens = 50
    content = []
    if tool_use:
        tb = MagicMock()
        tb.type = "tool_use"
        tb.name = tool_use["name"]
        tb.input = tool_use["input"]
        tb.id = "tu_1"
        content.append(tb)
    tb2 = MagicMock()
    tb2.type = "text"
    tb2.text = text
    content.append(tb2)
    mock.content = content
    return mock


@patch("tasting.core.runner.anthropic.Anthropic")
def test_run_task_structure(mock_anthropic):
    mock_client = MagicMock()
    mock_anthropic.return_value = mock_client
    mock_client.messages.create.return_value = _make_mock_response("final answer")

    mcp = MagicMock()
    mcp.tools_list.return_value = [{"name": "search", "description": ""}]
    mcp.call_tool.return_value = {"results": []}

    trace = run_task(_TASK, _ENGINE, mcp, BudgetPolicy(max_turns=5), "run1", "b@1.0")
    assert trace["schema_version"] == 1
    assert trace["task_id"] == "t1"
    assert trace["final_answer"] == "final answer"
    assert isinstance(trace["turns"], list)
    assert trace["token_cost"]["input_tokens"] == 100


@patch("tasting.core.runner.anthropic.Anthropic")
def test_run_task_budget_max_turns(mock_anthropic):
    mock_client = MagicMock()
    mock_anthropic.return_value = mock_client
    # Always return tool_use so loop continues
    def make_tool_response(*a, **kw):
        return _make_mock_response(stop_reason="tool_use", tool_use={"name": "search", "input": {}})
    mock_client.messages.create.side_effect = make_tool_response

    mcp = MagicMock()
    mcp.tools_list.return_value = [{"name": "search", "description": ""}]
    mcp.call_tool.return_value = {}

    trace = run_task(_TASK, _ENGINE, mcp, BudgetPolicy(max_turns=3), "run1", "b@1.0")
    assert len(trace["turns"]) <= 3
