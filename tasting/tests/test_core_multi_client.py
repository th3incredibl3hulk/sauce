"""Tests for MultiMCPClient: collision detection, constructor cleanup, close robustness."""
import sys
import pytest
from unittest.mock import MagicMock

from tasting.core.multi_client import MultiMCPClient


def _stub_client(tools: list[str]):
    """Return a mock MCP client that advertises the given tool names."""
    client = MagicMock()
    client.tools_list.return_value = [{"name": t, "description": ""} for t in tools]
    return client


# ── collision detection ────────────────────────────────────────────────────────

def test_collision_warns_and_first_wins(capsys):
    primary = _stub_client(["search", "submit"])
    sidecar = _stub_client(["execute_sql", "search"])  # "search" collides

    mc = MultiMCPClient(primary, [sidecar])

    captured = capsys.readouterr()
    assert "search" in captured.err
    assert "shadowed" in captured.err

    # First client wins: "search" routes to primary, not sidecar
    assert mc._tool_map["search"] is primary
    assert len(mc.collisions()) == 1
    collision = mc.collisions()[0]
    assert collision[0] == "search"


def test_no_collision_no_warning(capsys):
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql"])

    MultiMCPClient(primary, [sidecar])
    assert capsys.readouterr().err == ""


# ── partial-failure constructor cleanup ────────────────────────────────────────

def test_constructor_closes_built_clients_on_failure():
    primary = _stub_client(["search"])
    bad_sidecar = MagicMock()
    bad_sidecar.tools_list.side_effect = RuntimeError("sidecar init failed")

    with pytest.raises(RuntimeError, match="sidecar init failed"):
        MultiMCPClient(primary, [bad_sidecar])

    # primary was successfully contacted; it should be closed on failure
    primary.close.assert_called_once()
    # bad_sidecar was tracked before tools_list(); it should also be closed
    bad_sidecar.close.assert_called_once()


# ── close robustness ───────────────────────────────────────────────────────────

def test_close_logs_per_client_error(capsys):
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql"])

    mc = MultiMCPClient(primary, [sidecar])

    primary.close.side_effect = RuntimeError("primary close failed")
    sidecar.close.side_effect = RuntimeError("sidecar close failed")

    mc.close()  # should not raise

    err = capsys.readouterr().err
    assert "primary close failed" in err
    assert "sidecar close failed" in err


def test_close_all_clients_even_if_one_fails():
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql"])
    mc = MultiMCPClient(primary, [sidecar])

    primary.close.side_effect = RuntimeError("oops")
    mc.close()

    # sidecar.close must still be called despite primary.close raising
    sidecar.close.assert_called_once()


# ── disabled_tools filtering ───────────────────────────────────────────────────

def test_disabled_tool_absent_from_tools_list(capsys):
    """A disabled tool must not appear in tools_list()."""
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql", "get_schema", "get_column_meanings"])

    mc = MultiMCPClient(primary, [sidecar], disabled_tools={"get_schema"})

    tool_names = [t["name"] for t in mc.tools_list()]
    assert "get_schema" not in tool_names
    # Other tools still present
    assert "execute_sql" in tool_names
    assert "search" in tool_names
    # Info log emitted
    assert "get_schema" in capsys.readouterr().err


def test_multiple_disabled_tools_all_absent(capsys):
    """All tools in the denylist must be suppressed from tools_list()."""
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql", "get_schema", "get_column_meanings"])

    mc = MultiMCPClient(primary, [sidecar], disabled_tools={"get_schema", "get_column_meanings"})

    tool_names = [t["name"] for t in mc.tools_list()]
    assert "get_schema" not in tool_names
    assert "get_column_meanings" not in tool_names
    assert "execute_sql" in tool_names


def test_disabled_tool_raises_on_call_tool():
    """Calling a disabled tool must raise RuntimeError with a helpful message."""
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql", "get_schema"])

    mc = MultiMCPClient(primary, [sidecar], disabled_tools={"get_schema"})

    with pytest.raises(RuntimeError, match="get_schema.*disabled"):
        mc.call_tool("get_schema", {})


def test_disabled_tools_does_not_affect_other_tools():
    """call_tool for a non-disabled tool must still route correctly."""
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql", "get_schema"])

    mc = MultiMCPClient(primary, [sidecar], disabled_tools={"get_schema"})

    # execute_sql should still reach the sidecar
    mc.call_tool("execute_sql", {"sql": "SELECT 1"})
    sidecar.call_tool.assert_called_once_with("execute_sql", {"sql": "SELECT 1"})


def test_no_disabled_tools_default_behavior():
    """Omitting disabled_tools (default=None) must leave all tools available."""
    primary = _stub_client(["search"])
    sidecar = _stub_client(["execute_sql", "get_schema"])

    mc = MultiMCPClient(primary, [sidecar])

    tool_names = [t["name"] for t in mc.tools_list()]
    assert "get_schema" in tool_names
    assert "execute_sql" in tool_names
