"""BIRD-Interact KB Oracle MCP shim.

Serves the vendored BIRD-Interact knowledge base (data/kb/<db>/) directly,
exposing three actions from the upstream a-Interact action space:
  - get_all_external_knowledge_names()
  - get_knowledge_definition(knowledge_name)
  - get_all_knowledge_definitions()

Used by the noop baseline engine (and optionally by any engine run in paper mode)
so that all evaluation runs share the same KB surface regardless of which context
engine is attached.

Env vars:
  TASTING_DB_NAME           — database name; drives which <db>_kb.jsonl is loaded
  TASTING_KB_DIR            — directory containing <db>_kb.jsonl files (default: benchmark data/kb/<db>/)
  TASTING_KB_ORACLE_DEBUG   — set "1" to log to stderr
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Any

_DB_NAME = os.environ.get("TASTING_DB_NAME", "")
_KB_DIR = os.environ.get("TASTING_KB_DIR", "")
_DEBUG = os.environ.get("TASTING_KB_ORACLE_DEBUG", "0") == "1"

TOOLS = [
    {
        "name": "get_all_external_knowledge_names",
        "description": (
            "Return the names of all entries in the external knowledge base. "
            "Use this to discover what domain concepts, formulas, and definitions are available "
            "before deciding which to retrieve in full."
        ),
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "get_knowledge_definition",
        "description": (
            "Return the full definition and description for a knowledge base entry by name. "
            "Use this to get the formula, explanation, or mapping for a specific concept."
        ),
        "inputSchema": {
            "type": "object",
            "required": ["knowledge_name"],
            "properties": {
                "knowledge_name": {
                    "type": "string",
                    "description": "The exact name of the knowledge entry (from get_all_external_knowledge_names).",
                },
            },
        },
    },
    {
        "name": "get_all_knowledge_definitions",
        "description": (
            "Return all knowledge base entries with their full definitions. "
            "This is expensive — prefer get_knowledge_definition for targeted lookups."
        ),
        "inputSchema": {"type": "object", "properties": {}},
    },
]


def _resolve_kb_path() -> Path | None:
    if _KB_DIR:
        p = Path(_KB_DIR) / f"{_DB_NAME}_kb.jsonl"
        if p.exists():
            return p
        p = Path(_KB_DIR) / f"{_DB_NAME}.jsonl"
        if p.exists():
            return p
        return None

    # Default: relative to this script → benchmark root → data/kb/<db>/<db>_kb.jsonl
    script_dir = Path(__file__).parent
    benchmark_root = script_dir.parent.parent
    p = benchmark_root / "data" / "kb" / _DB_NAME / f"{_DB_NAME}_kb.jsonl"
    if p.exists():
        return p
    return None


def _load_kb() -> dict[str, dict]:
    """Load KB JSONL into a dict keyed by knowledge name (case-preserving)."""
    kb_path = _resolve_kb_path()
    if not kb_path:
        if _DEBUG:
            print(f"[kb_oracle] No KB file found for db={_DB_NAME!r}", file=sys.stderr, flush=True)
        return {}
    result: dict[str, dict] = {}
    with open(kb_path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
                name = entry.get("knowledge", "")
                if name:
                    result[name] = entry
            except json.JSONDecodeError:
                pass
    if _DEBUG:
        print(f"[kb_oracle] Loaded {len(result)} entries from {kb_path}", file=sys.stderr, flush=True)
    return result


_KB: dict[str, dict] | None = None


def _get_kb() -> dict[str, dict]:
    global _KB
    if _KB is None:
        _KB = _load_kb()
    return _KB


def _get_all_names() -> str:
    kb = _get_kb()
    if not kb:
        return json.dumps([])
    return json.dumps(list(kb.keys()))


def _get_definition(knowledge_name: str) -> str:
    kb = _get_kb()
    entry = kb.get(knowledge_name)
    if entry is None:
        # Case-insensitive fallback
        for k, v in kb.items():
            if k.lower() == knowledge_name.lower():
                entry = v
                break
    if entry is None:
        return json.dumps({"error": f"No knowledge entry found for '{knowledge_name}'."})
    return json.dumps({
        "knowledge": entry.get("knowledge", ""),
        "description": entry.get("description", ""),
        "definition": entry.get("definition", ""),
    }, indent=2)


def _get_all_definitions() -> str:
    kb = _get_kb()
    if not kb:
        return "No knowledge base available."
    parts: list[str] = []
    for name, entry in kb.items():
        parts.append(
            f"### {name}\n"
            f"{entry.get('description', '')}\n"
            f"Definition: {entry.get('definition', '')}"
        )
    return "\n\n".join(parts)


def _json_respond(req_id: Any, result: Any = None, error: str | None = None) -> None:
    obj: dict = {"jsonrpc": "2.0", "id": req_id}
    if error is not None:
        obj["error"] = {"code": -32000, "message": error}
    else:
        obj["result"] = result
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main() -> None:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        method = req.get("method")
        req_id = req.get("id")
        params = req.get("params", {})

        if method == "initialize":
            _json_respond(req_id, {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "kb-oracle", "version": "0.1.0"},
            })
        elif method == "notifications/initialized":
            pass
        elif method == "tools/list":
            _json_respond(req_id, {"tools": TOOLS})
        elif method == "tools/call":
            name = params.get("name")
            args = params.get("arguments", {})
            try:
                if name == "get_all_external_knowledge_names":
                    text = _get_all_names()
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "get_knowledge_definition":
                    text = _get_definition(args.get("knowledge_name", ""))
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "get_all_knowledge_definitions":
                    text = _get_all_definitions()
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                else:
                    _json_respond(req_id, error=f"Unknown tool: {name}")
            except Exception as exc:
                _json_respond(req_id, error=str(exc))
        else:
            if req_id is not None:
                _json_respond(req_id, error=f"Unknown method: {method}")


if __name__ == "__main__":
    main()
