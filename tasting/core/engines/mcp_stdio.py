"""MCPStdioEngine — JSON-RPC 2.0 over stdio to an MCP server subprocess.

Implements only the subset of MCP needed for benchmarking:
  - initialize / initialized handshake
  - tools/list
  - tools/call
  - notifications drained into a queue

No MCP SDK dependency — pure stdlib.
"""
from __future__ import annotations

import collections
import json
import os
import queue
import subprocess
import threading
import time
from pathlib import Path
from typing import Any

from tasting.core.placeholders import resolve
from tasting.core.engines.base import ContextEngine

# Repo root: core/ → tasting/ → sauce/
_REPO_ROOT = Path(__file__).parent.parent.parent.parent


class MCPError(RuntimeError):
    pass


class MCPStdioEngine(ContextEngine):
    def __init__(self, mcp_cfg: dict, cell_vars: dict, cwd: Path | None = None) -> None:
        self._cfg = mcp_cfg
        self._seq = 0
        # RLock so _send (which holds the lock) can call _next_id (which also acquires it).
        self._lock = threading.RLock()
        self._notifications: collections.deque[dict] = collections.deque()
        self._timeout_s = 30
        # Queue for lines read from the subprocess stdout by a background thread.
        self._stdout_queue: queue.Queue[str | None] = queue.Queue()
        # Bounded deque for stderr lines — draining prevents OS pipe-buffer deadlock.
        self._stderr_lines: collections.deque[str] = collections.deque(maxlen=1000)

        command = resolve(mcp_cfg["command"], cell_vars)
        env = dict(os.environ)
        for k, v in (mcp_cfg.get("env") or {}).items():
            env[k] = resolve(str(v), cell_vars)

        self._proc = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            text=True,
            bufsize=1,
            cwd=str(cwd or _REPO_ROOT),
        )

        # Background thread reads stdout lines and puts them on the queue so
        # that _send() can enforce a real deadline without readline() blocking forever.
        self._stdout_reader = threading.Thread(target=self._read_stdout, daemon=True)
        self._stdout_reader.start()
        # Background thread drains stderr to prevent the OS pipe buffer (~64KB) from
        # filling up and deadlocking a verbose sidecar on its next write.
        self._stderr_drainer = threading.Thread(target=self._drain_stderr, daemon=True)
        self._stderr_drainer.start()

        self._do_initialize()

    def _read_stdout(self) -> None:
        try:
            assert self._proc.stdout
            for line in self._proc.stdout:
                self._stdout_queue.put(line)
        except Exception:
            pass
        self._stdout_queue.put(None)  # EOF sentinel

    def _drain_stderr(self) -> None:
        try:
            assert self._proc.stderr
            for line in self._proc.stderr:
                self._stderr_lines.append(line.rstrip("\n"))
        except Exception:
            pass

    def _next_id(self) -> int:
        with self._lock:
            self._seq += 1
            return self._seq

    def _send(self, method: str, params: dict | None = None) -> dict:
        # Hold the RLock for the entire send/receive cycle so concurrent workers sharing
        # this sidecar cannot interleave writes to stdin or cross-consume stdout responses.
        with self._lock:
            msg_id = self._next_id()
            request = {"jsonrpc": "2.0", "id": msg_id, "method": method}
            if params is not None:
                request["params"] = params

            line = json.dumps(request) + "\n"
            assert self._proc.stdin
            self._proc.stdin.write(line)
            self._proc.stdin.flush()

            deadline = time.monotonic() + self._timeout_s
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise MCPError(f"MCP server timed out after {self._timeout_s}s for method {method!r}")
                try:
                    raw = self._stdout_queue.get(timeout=min(1.0, remaining))
                except queue.Empty:
                    continue
                if raw is None:
                    raise MCPError("MCP server closed stdout unexpectedly")
                raw = raw.strip()
                if not raw:
                    continue
                try:
                    obj = json.loads(raw)
                except json.JSONDecodeError:
                    continue

                if "id" not in obj and obj.get("method"):
                    self._notifications.append(obj)
                    continue

                if obj.get("id") == msg_id:
                    if "error" in obj:
                        raise MCPError(f"MCP error: {obj['error']}")
                    return obj.get("result", {})

    def _notify(self, method: str, params: dict | None = None) -> None:
        msg = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            msg["params"] = params
        assert self._proc.stdin
        self._proc.stdin.write(json.dumps(msg) + "\n")
        self._proc.stdin.flush()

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
        try:
            if self._proc.stdin:
                self._proc.stdin.close()
            self._proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self._proc.kill()
            try:
                self._proc.wait(timeout=2)
            except Exception:
                pass
        except Exception:
            self._proc.kill()
