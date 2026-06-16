"""MCPHttpEngine — JSON-RPC 2.0 over HTTP (MCP Streamable HTTP transport).

Implements only the subset of MCP needed for benchmarking:
  - initialize / initialized handshake
  - tools/list
  - tools/call
  - SSE notifications drained into a queue

Pure stdlib — urllib.request, json. No external deps.
"""
from __future__ import annotations

import collections
import json
import threading
from typing import Any
from urllib import error as urllib_error
from urllib import request as urllib_request

from tasting.core.placeholders import resolve
from tasting.core.engines.base import ContextEngine


class MCPError(RuntimeError):
    pass


class MCPHttpEngine(ContextEngine):
    def __init__(self, mcp_cfg: dict, cell_vars: dict) -> None:
        if mcp_cfg.get("transport") != "http":
            raise ValueError(f"MCPHttpEngine requires transport: http, got {mcp_cfg.get('transport')!r}")
        url = mcp_cfg.get("url")
        if not url:
            raise ValueError("MCPHttpEngine requires engine.mcp.url")

        self._url = resolve(str(url), cell_vars)
        self._headers: dict[str, str] = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        for k, v in (mcp_cfg.get("headers") or {}).items():
            self._headers[k] = resolve(str(v), cell_vars)

        auth = mcp_cfg.get("auth") or {}
        if auth.get("kind") == "bearer" and auth.get("token"):
            self._headers["Authorization"] = f"Bearer {resolve(str(auth['token']), cell_vars)}"

        self._seq = 0
        self._lock = threading.Lock()
        self._notifications: collections.deque[dict] = collections.deque()
        self._timeout_s = 30
        self._session_id: str | None = None

        self._do_initialize()

    def _next_id(self) -> int:
        with self._lock:
            self._seq += 1
            return self._seq

    def _post(self, payload: dict, expect_response: bool) -> tuple[dict | None, dict]:
        body = json.dumps(payload).encode("utf-8")
        headers = dict(self._headers)
        if self._session_id:
            headers["Mcp-Session-Id"] = self._session_id

        req = urllib_request.Request(self._url, data=body, headers=headers, method="POST")
        try:
            resp = urllib_request.urlopen(req, timeout=self._timeout_s)
        except urllib_error.HTTPError as e:
            detail = e.read().decode("utf-8", errors="replace") if e.fp else ""
            raise MCPError(f"HTTP {e.code} from MCP server: {detail!r}") from e
        except urllib_error.URLError as e:
            raise MCPError(f"MCP server unreachable at {self._url}: {e.reason!r}") from e

        with resp:
            content_type = (resp.headers.get("Content-Type") or "").lower()
            session_hdr = resp.headers.get("Mcp-Session-Id")
            if session_hdr and not self._session_id:
                self._session_id = session_hdr

            raw = resp.read()
            response_headers = {k: v for k, v in resp.headers.items()}

            if not expect_response:
                if raw:
                    self._absorb_payload(raw, content_type, match_id=None)
                return None, response_headers

            match_id = payload.get("id")
            matched = self._absorb_payload(raw, content_type, match_id=match_id)
            if matched is None:
                raise MCPError(
                    f"MCP HTTP server returned no response for id={match_id!r} "
                    f"(content-type={content_type!r}, body={raw[:200]!r})"
                )
            return matched, response_headers

    def _absorb_payload(self, raw: bytes, content_type: str, match_id: int | None) -> dict | None:
        if not raw:
            return None

        if "text/event-stream" in content_type:
            messages = _parse_sse(raw)
        else:
            try:
                obj = json.loads(raw)
            except json.JSONDecodeError as e:
                raise MCPError(f"MCP HTTP server returned malformed JSON: {raw[:200]!r}") from e
            messages = obj if isinstance(obj, list) else [obj]

        matched: dict | None = None
        for m in messages:
            if not isinstance(m, dict):
                continue
            if "id" not in m and m.get("method"):
                self._notifications.append(m)
                continue
            if matched is None and m.get("id") == match_id:
                if "error" in m:
                    raise MCPError(f"MCP error: {m['error']}")
                matched = m.get("result", {})
        return matched

    def _send(self, method: str, params: dict | None = None) -> dict:
        msg_id = self._next_id()
        payload: dict[str, Any] = {"jsonrpc": "2.0", "id": msg_id, "method": method}
        if params is not None:
            payload["params"] = params
        # urlopen enforces self._timeout_s via socket timeout; no separate deadline needed.
        result, _ = self._post(payload, expect_response=True)
        return result or {}

    def _notify(self, method: str, params: dict | None = None) -> None:
        payload: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        self._post(payload, expect_response=False)

    def _do_initialize(self) -> None:
        self._send("initialize", {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "tasting", "version": "1.0.0"},
        })
        self._notify("notifications/initialized")

    def set_call_timeout(self, timeout_s: int) -> None:
        self._timeout_s = max(1, int(timeout_s))

    def tools_list(self) -> list[dict]:
        result = self._send("tools/list")
        return result.get("tools") or []

    def call_tool(self, name: str, args: dict[str, Any]) -> Any:
        result = self._send("tools/call", {"name": name, "arguments": args})
        content = result.get("content") or []
        if content and isinstance(content, list):
            texts = [c.get("text", "") for c in content if c.get("type") == "text"]
            return "\n".join(texts)
        return result

    def drain_notifications(self) -> list[dict]:
        out = list(self._notifications)
        self._notifications.clear()
        return out

    def close(self) -> None:
        return None


def _parse_sse(raw: bytes) -> list[dict]:
    text = raw.decode("utf-8", errors="replace")
    messages: list[dict] = []
    buf: list[str] = []
    for line in text.split("\n"):
        line = line.rstrip("\r")
        if line == "":
            if buf:
                payload = "\n".join(buf)
                buf = []
                try:
                    messages.append(json.loads(payload))
                except json.JSONDecodeError:
                    pass
            continue
        if line.startswith(":"):
            continue
        if line.startswith("data:"):
            buf.append(line[5:].lstrip())
    if buf:
        try:
            messages.append(json.loads("\n".join(buf)))
        except json.JSONDecodeError:
            pass
    return messages
