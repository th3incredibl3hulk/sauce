"""Test MCPStdioEngine against a minimal inline MCP stdio server."""
import json
import sys
import textwrap

import pytest


_SHIM = textwrap.dedent("""
import json
import sys

TOOLS = [
    {"name": "search", "description": "Find items.", "inputSchema": {"type": "object", "properties": {"q": {"type": "string"}}}},
]

def _send(obj):
    print(json.dumps(obj), flush=True)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    req = json.loads(line)
    method = req.get("method", "")
    rid = req.get("id")
    if "id" not in req:
        continue  # notification — no response
    if method == "initialize":
        _send({"jsonrpc": "2.0", "id": rid, "result": {
            "protocolVersion": "2024-11-05",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "test-shim", "version": "0.1"},
        }})
    elif method == "tools/list":
        _send({"jsonrpc": "2.0", "id": rid, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        name = (req.get("params") or {}).get("name", "")
        args = (req.get("params") or {}).get("arguments") or {}
        if name == "search":
            hits = [{"id": f"result-{i}", "score": 1.0 - i * 0.1} for i in range(3)]
            _send({"jsonrpc": "2.0", "id": rid, "result": {
                "content": [{"type": "text", "text": json.dumps(hits)}]
            }})
        else:
            _send({"jsonrpc": "2.0", "id": rid, "result": {"content": [{"type": "text", "text": "{}"}]}})
    else:
        _send({"jsonrpc": "2.0", "id": rid, "result": {}})
""")


@pytest.fixture(scope="module")
def shim_path(tmp_path_factory):
    tmp = tmp_path_factory.mktemp("shim")
    p = tmp / "test_shim.py"
    p.write_text(_SHIM)
    return p


def test_tools_list(shim_path):
    from tasting.core.engines.mcp_stdio import MCPStdioEngine
    eng = MCPStdioEngine(
        {"transport": "stdio", "command": [sys.executable, str(shim_path)]},
        {},
    )
    tools = eng.tools_list()
    eng.close()
    assert {t["name"] for t in tools} == {"search"}


def test_call_tool_search(shim_path):
    from tasting.core.engines.mcp_stdio import MCPStdioEngine
    eng = MCPStdioEngine(
        {"transport": "stdio", "command": [sys.executable, str(shim_path)]},
        {},
    )
    raw = eng.call_tool("search", {"q": "test query"})
    eng.close()
    hits = json.loads(raw)
    assert isinstance(hits, list)
    assert len(hits) > 0
    assert "id" in hits[0]
