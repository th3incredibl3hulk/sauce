"""Tests for MCPHttpEngine.

A stdlib BaseHTTPRequestHandler stands in for a real Brain MCP server.
The fake speaks both response shapes the spec allows: single JSON
response, and SSE stream that interleaves notifications with the response.
"""
from __future__ import annotations

import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest

from tasting.core.engines.mcp_http import MCPError, MCPHttpEngine


class FakeMCPHandler(BaseHTTPRequestHandler):
    """In-memory MCP server. Behavior is configured via class attributes."""

    mode = "json"            # "json" | "sse" | "401" | "malformed"
    progress_frames: int = 0  # number of progress notifications to interleave (sse mode only)
    notes: list[dict] = []
    received: list[dict] = []

    def log_message(self, *args, **kwargs):
        return  # silence test output

    def do_POST(self):  # noqa: N802 — http.server convention
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length).decode("utf-8") if length else ""
        try:
            req = json.loads(body) if body else {}
        except json.JSONDecodeError:
            req = {}
        type(self).received.append(req)

        method = req.get("method")
        rid = req.get("id")
        is_notification = "id" not in req

        if type(self).mode == "401":
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"error": "unauthorized"}')
            return

        if is_notification:
            # Spec allows 202 Accepted with no body.
            self.send_response(202)
            self.end_headers()
            return

        result = _result_for(method, req.get("params") or {})
        response = {"jsonrpc": "2.0", "id": rid, "result": result}

        if type(self).mode == "malformed":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b"{not valid json")
            return

        if type(self).mode == "sse":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for i in range(type(self).progress_frames):
                note = {
                    "jsonrpc": "2.0",
                    "method": "notifications/progress",
                    "params": {"stage": f"stage-{i}", "progress": i + 1, "total": type(self).progress_frames},
                }
                self.wfile.write(f"data: {json.dumps(note)}\n\n".encode("utf-8"))
            self.wfile.write(f"data: {json.dumps(response)}\n\n".encode("utf-8"))
            return

        # default: single JSON response
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(response).encode("utf-8"))


def _result_for(method: str, params: dict) -> dict:
    if method == "initialize":
        return {
            "protocolVersion": "2024-11-05",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "fake-brain", "version": "0.0.1"},
        }
    if method == "tools/list":
        return {"tools": [
            {"name": "search", "description": "Find concepts.", "inputSchema": {"type": "object"}},
            {"name": "get",    "description": "Fetch concept.", "inputSchema": {"type": "object"}},
        ]}
    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        if name == "search":
            hits = [{"id": f"node-{i}", "score": 1.0 - i * 0.1, "title": f"Hit {i}"} for i in range(int(args.get("k", 3)))]
            return {"content": [{"type": "text", "text": json.dumps(hits)}]}
        return {"content": [{"type": "text", "text": "{}"}]}
    return {}


@pytest.fixture
def fake_server():
    """Spin a fake MCP server on an ephemeral port; yield (url, handler_cls)."""
    FakeMCPHandler.mode = "json"
    FakeMCPHandler.progress_frames = 0
    FakeMCPHandler.received = []
    server = HTTPServer(("127.0.0.1", 0), FakeMCPHandler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{port}/mcp", FakeMCPHandler
    finally:
        server.shutdown()
        server.server_close()


def test_tools_list_json_response(fake_server):
    url, _ = fake_server
    eng = MCPHttpEngine({"transport": "http", "url": url}, {})
    tools = eng.tools_list()
    eng.close()
    assert {t["name"] for t in tools} == {"search", "get"}


def test_call_tool_returns_text_payload(fake_server):
    url, _ = fake_server
    eng = MCPHttpEngine({"transport": "http", "url": url}, {})
    raw = eng.call_tool("search", {"q": "test", "k": 3})
    eng.close()
    hits = json.loads(raw)
    assert hits[0]["id"] == "node-0"
    assert len(hits) == 3


def test_sse_progress_notifications_drained(fake_server):
    url, handler = fake_server
    eng = MCPHttpEngine({"transport": "http", "url": url}, {})  # init in json mode
    eng.drain_notifications()  # discard anything from init
    handler.mode = "sse"
    handler.progress_frames = 3
    eng.tools_list()  # only this call interleaves progress
    notes = eng.drain_notifications()
    eng.close()
    progress = [n for n in notes if n.get("method") == "notifications/progress"]
    assert len(progress) == 3
    assert progress[0]["params"]["stage"] == "stage-0"


def test_http_401_surfaces_as_mcp_error(fake_server):
    url, handler = fake_server
    handler.mode = "401"
    with pytest.raises(MCPError):
        MCPHttpEngine({"transport": "http", "url": url}, {})


def test_malformed_json_raises(fake_server):
    url, handler = fake_server
    handler.mode = "malformed"
    with pytest.raises(MCPError):
        MCPHttpEngine({"transport": "http", "url": url}, {})


def test_bearer_auth_header_set(fake_server, monkeypatch):
    url, handler = fake_server
    monkeypatch.setenv("BRAIN_TOKEN", "secret-xyz")
    eng = MCPHttpEngine({
        "transport": "http",
        "url": url,
        "auth": {"kind": "bearer", "token": "${BRAIN_TOKEN}"},
        "headers": {"X-Finch-Tenant": "tasting"},
    }, {})
    eng.tools_list()
    eng.close()
    # The init request comes first; check any received request had the header.
    seen = handler.received
    assert seen, "fake handler received no requests"
    # Headers aren't echoed in the body — separately verify by inspecting the
    # private headers dict the engine constructed.
    assert eng._headers["Authorization"] == "Bearer secret-xyz"
    assert eng._headers["X-Finch-Tenant"] == "tasting"


def test_missing_url_rejected():
    with pytest.raises(ValueError):
        MCPHttpEngine({"transport": "http"}, {})


def test_wrong_transport_rejected():
    with pytest.raises(ValueError):
        MCPHttpEngine({"transport": "stdio"}, {})


def test_unreachable_server_raises():
    with pytest.raises(MCPError):
        MCPHttpEngine({"transport": "http", "url": "http://127.0.0.1:1/no"}, {})
