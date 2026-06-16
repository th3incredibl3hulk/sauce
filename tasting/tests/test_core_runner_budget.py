"""Tests for post-turn budget enforcement in runner.py."""
from unittest.mock import MagicMock, patch

from tasting.core.runner import BudgetPolicy, run_task
from tasting.core.task import TastingTask

_ENGINE = {
    "engine": {
        "name": "test",
        "mcp_server_url": "http://localhost/mcp",
        "tools": {"retrieval": {"tool_name": "search", "knowledge_id_field": ""}},
    }
}
_TASK = TastingTask("t1", "Query?", {}, {})


def _make_response(cost_tokens=1_000_000, stop_reason="end_turn", tool_use=None):
    mock = MagicMock()
    mock.stop_reason = stop_reason
    mock.usage.input_tokens = cost_tokens
    mock.usage.output_tokens = cost_tokens
    content = []
    if tool_use:
        tb = MagicMock()
        tb.type = "tool_use"
        tb.name = tool_use
        tb.input = {}
        tb.id = "tu_1"
        content.append(tb)
    text = MagicMock()
    text.type = "text"
    text.text = "answer"
    content.append(text)
    mock.content = content
    return mock


@patch("tasting.core.runner.compute_cost")
@patch("tasting.core.runner.anthropic.Anthropic")
def test_budget_exceeded_flag_set(mock_anthropic, mock_cost):
    """When a completion pushes cost past max_cost_usd, trace gets _budget_exceeded=True."""
    mock_cost.return_value = 999.0
    mock_client = MagicMock()
    mock_anthropic.return_value = mock_client
    mock_client.messages.create.return_value = _make_response()

    mcp = MagicMock()
    mcp.tools_list.return_value = []

    trace = run_task(_TASK, _ENGINE, mcp, BudgetPolicy(max_turns=10, max_cost_usd=1.0), "r1", "b@1")
    assert trace.get("_budget_exceeded") is True


@patch("tasting.core.runner.compute_cost")
@patch("tasting.core.runner.anthropic.Anthropic")
def test_budget_not_exceeded_flag_absent(mock_anthropic, mock_cost):
    """When cost stays under budget, _budget_exceeded is absent from trace."""
    mock_cost.return_value = 0.001
    mock_client = MagicMock()
    mock_anthropic.return_value = mock_client
    mock_client.messages.create.return_value = _make_response()

    mcp = MagicMock()
    mcp.tools_list.return_value = []

    trace = run_task(_TASK, _ENGINE, mcp, BudgetPolicy(max_turns=5, max_cost_usd=100.0), "r1", "b@1")
    assert "_budget_exceeded" not in trace


@patch("tasting.core.runner.compute_cost")
@patch("tasting.core.runner.anthropic.Anthropic")
def test_budget_exceeded_no_tool_calls_dispatched(mock_anthropic, mock_cost):
    """When budget is exceeded after LLM completion, no tool calls are made."""
    mock_cost.return_value = 999.0
    mock_client = MagicMock()
    mock_anthropic.return_value = mock_client
    mock_client.messages.create.return_value = _make_response(tool_use="search")

    mcp = MagicMock()
    mcp.tools_list.return_value = [{"name": "search", "description": ""}]

    run_task(_TASK, _ENGINE, mcp, BudgetPolicy(max_turns=10, max_cost_usd=1.0), "r1", "b@1")
    mcp.call_tool.assert_not_called()
