"""BIRD-Interact function-driven user simulator.

MCP stdio server that exposes a single `ask_user(question)` tool.
Routes the agent's question to one of three actions via a Haiku LLM call:
  - AMB(id) — matches an annotated ambiguity; returns the pre-written clarification
  - LOC(sql) — a reasonable question outside annotations; returns a localised SQL hint
  - UNA()   — inappropriate question (trying to extract the gold SQL); returns a refusal

Routing follows paper §3.3 + Appendix N.

Env vars:
  TASTING_USERSIM_TASK_FILE  — path to per-task JSON written by orchestrator
  TASTING_USERSIM_MOCK       — set "1" to return all clarifications at once (upper bound)
  TASTING_USERSIM_DEBUG      — set "1" to log routing decisions to stderr
  ANTHROPIC_API_KEY          — required for live routing; not needed in mock mode
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Any


_TASK_FILE = os.environ.get("TASTING_USERSIM_TASK_FILE", "")
_MOCK = os.environ.get("TASTING_USERSIM_MOCK", "0") == "1"
_DEBUG = os.environ.get("TASTING_USERSIM_DEBUG", "0") == "1"
# STRICT=1: disables surface-match pre-filter and dialog-memo shortcut, and
# restores the paper's terse UNA refusal text. Set in paper-replication cells.
_STRICT = os.environ.get("TASTING_USERSIM_STRICT", "0") == "1"

# Paper USER_RESPONSE_CHARACTER_LIMIT = 400
_MAX_RESPONSE_CHARS = 400

# Per-session dialog history: list of (question, response) pairs.
_dialog_history: list[tuple[str, str]] = []

TOOLS = [
    {
        "name": "ask_user",
        "description": (
            "Ask the user to clarify an ambiguous term or requirement in the question. "
            "Use only when a domain concept is missing from the KB or the question has "
            "an ambiguous interpretation that changes the SQL logic."
        ),
        "inputSchema": {
            "type": "object",
            "required": ["question"],
            "properties": {
                "question": {
                    "type": "string",
                    "description": "A focused clarification question for the user.",
                },
            },
        },
    }
]

_ROUTE_PROMPT = """You are a router for a BIRD-Interact user simulator.

The agent is trying to write a SQL query and is asking for clarification. The
task has pre-annotated ambiguities (see list below).

Classify the agent's question as EXACTLY ONE of:
  AMB:<id>  — the question relates to annotated ambiguity <id>
  LOC       — a reasonable question about schema/columns not in annotations; answer via gold SQL hint
  UNA       — agent is EXPLICITLY requesting the complete SQL, full solution, or step-by-step

RULES (in priority order):
1. UNA if and only if the agent explicitly asks for the full query / answer / solution / all column
   values (not just a definition or formula). Single-term definitional questions are NEVER UNA.
2. AMB if the agent's question mentions a term, concept, abbreviation, or phrase that matches
   or paraphrases any annotated ambiguity term — even loosely.
   Prefer the LOWEST-INDEX matching AMB when multiple overlap.
3. LOC if the question is reasonable but no annotated term matches (e.g. asking which table to join).

Annotated ambiguities (format: [id] type: 'term' → sql_snippet):
{ambiguities}

Prior dialogue (most recent last):
{history}

Agent question: {question}

Few-shot examples:
Q: "What does 'risky plants' mean as a numeric threshold?"
→ AMB:uqa:0  (user_query_ambiguity[0] defines 'risky plants')

Q: "Should I use maintcost only, or total of all cost columns?"
→ AMB:ka:0  (knowledge_ambiguity[0] is about maintenance cost composition)

Q: "Which join condition connects plants to panel_models?"
→ LOC

Q: "Can you just give me the SQL answer directly?"
→ UNA

Respond with ONLY the classification token (e.g. AMB:uqa:0 or LOC or UNA), nothing else."""


def _surface_match_amb(question: str, task: dict) -> str | None:
    q_lower = question.lower()
    uqa = task.get("user_query_ambiguity") or {}
    idx = 0
    for k in ("critical_ambiguity", "non_critical_ambiguity"):
        for item in (uqa.get(k) or []):
            if isinstance(item, dict):
                term = str(item.get("term", "")).lower()
                if term and len(term) > 2:
                    words = [w for w in term.split() if len(w) > 3]
                    if any(w in q_lower for w in words) or term in q_lower:
                        return f"AMB:uqa:{idx}"
                idx += 1
    ka = task.get("knowledge_ambiguity") or []
    for i, item in enumerate(ka):
        if isinstance(item, dict):
            term = str(item.get("term", "")).lower()
            if term and len(term) > 2:
                words = [w for w in term.split() if len(w) > 3]
                if any(w in q_lower for w in words) or term in q_lower:
                    return f"AMB:ka:{i}"
    return None


def _load_task() -> dict:
    if not _TASK_FILE:
        return {}
    try:
        data = json.loads(Path(_TASK_FILE).read_text())
        _dialog_history.clear()
        return data
    except Exception:
        return {}


def _all_clarifications(task: dict) -> str:
    parts: list[str] = []
    uqa = task.get("user_query_ambiguity") or {}
    if isinstance(uqa, dict):
        for k in ("critical_ambiguity", "non_critical_ambiguity"):
            items = uqa.get(k) or []
            for item in items:
                if isinstance(item, dict):
                    term = item.get("term", "")
                    snippet = item.get("sql_snippet", "")
                    if term:
                        parts.append(f"'{term}' → `{snippet}`" if snippet else term)
    ka = task.get("knowledge_ambiguity") or []
    if isinstance(ka, list):
        for item in ka:
            if isinstance(item, dict):
                term = item.get("term", "")
                snippet = item.get("sql_snippet", "")
                if term:
                    parts.append(f"'{term}' → `{snippet}`" if snippet else term)
    return " | ".join(parts) if parts else "No further clarification available."


def _format_ambiguities(task: dict) -> str:
    lines: list[str] = []
    uqa = task.get("user_query_ambiguity") or {}
    if isinstance(uqa, dict):
        idx = 0
        for k in ("critical_ambiguity", "non_critical_ambiguity"):
            items = uqa.get(k) or []
            for item in items:
                if isinstance(item, dict):
                    term = item.get("term", "")
                    snippet = item.get("sql_snippet", "")
                    kind = item.get("type", "user_query_ambiguity")
                    lines.append(f"[uqa:{idx}] {kind}: '{term}' → `{snippet}`")
                    idx += 1
    ka = task.get("knowledge_ambiguity") or []
    if isinstance(ka, list):
        for i, item in enumerate(ka):
            if isinstance(item, dict):
                term = item.get("term", "")
                snippet = item.get("sql_snippet", "")
                lines.append(f"[ka:{i}] knowledge_ambiguity: '{term}' → `{snippet}`")
    return "\n".join(lines) if lines else "  (none)"


def _get_clarification(task: dict, amb_id: str) -> str | None:
    if amb_id.startswith("uqa:"):
        idx = int(amb_id[4:])
        uqa = task.get("user_query_ambiguity") or {}
        all_items: list[dict] = []
        for k in ("critical_ambiguity", "non_critical_ambiguity"):
            all_items.extend(uqa.get(k) or [])
        if idx < len(all_items):
            item = all_items[idx]
            term = item.get("term", "")
            snippet = item.get("sql_snippet", "")
            mask = item.get("is_mask", False)
            if mask and snippet:
                return f"The term '{term}' maps to this SQL: `{snippet}`"
            elif term:
                return f"'{term}' refers to: `{snippet}`" if snippet else f"Clarification for '{term}' is not available."
        return None

    if amb_id.startswith("ka:"):
        idx = int(amb_id[3:])
        ka = task.get("knowledge_ambiguity") or []
        if idx < len(ka):
            item = ka[idx]
            if isinstance(item, dict):
                term = item.get("term", "")
                snippet = item.get("sql_snippet", "")
                mask = item.get("is_mask", False)
                if mask and snippet:
                    return f"The knowledge concept '{term}' maps to this SQL: `{snippet}`"
                elif term:
                    return f"'{term}' means: `{snippet}`" if snippet else f"Knowledge for '{term}' is not available."
        return None

    try:
        idx = int(amb_id)
        ka = task.get("knowledge_ambiguity") or []
        if idx < len(ka):
            item = ka[idx]
            if isinstance(item, dict):
                term = item.get("term", "")
                snippet = item.get("sql_snippet", "")
                if snippet:
                    return f"'{term}' maps to: `{snippet}`"
        return _all_clarifications(task)
    except (ValueError, IndexError):
        return _all_clarifications(task)


def _loc_response(question: str, task: dict) -> str:
    sol_sqls = task.get("sol_sql") or []
    if not sol_sqls:
        return "I can't provide more detail on that — please use the KB."

    gold_sql = sol_sqls[0]
    question_tokens = {w.lower() for w in question.split() if len(w) > 2}

    try:
        import sqlglot
        import sqlglot.expressions as exp

        tree = sqlglot.parse_one(gold_sql, dialect="postgres")
        best_fragment = None
        best_score = 0

        for node in tree.walk():
            if isinstance(node, (exp.Where, exp.Group, exp.Having, exp.Order, exp.Select)):
                frag_sql = node.sql(dialect="postgres")
                frag_tokens = {w.lower() for w in frag_sql.split() if len(w) > 2}
                score = len(frag_tokens & question_tokens)
                if score > best_score:
                    best_score = score
                    best_fragment = frag_sql

        if best_fragment:
            return f"Refer to this clause from the relevant SQL: `{best_fragment}`"
    except Exception:
        pass

    snippet = gold_sql[:120] + ("…" if len(gold_sql) > 120 else "")
    return f"Hint: refer to `{snippet}`"


def _route_question(question: str, task: dict) -> str:
    if not _STRICT:
        surface_token = _surface_match_amb(question, task)
        if surface_token:
            return surface_token

    try:
        import anthropic  # type: ignore
    except ImportError:
        return "LOC"

    ambiguities = _format_ambiguities(task)
    history_lines = "\n".join(
        f"  Q: {q[:100]!r}\n  A: {a[:80]!r}"
        for q, a in _dialog_history[-3:]
    ) or "  (none)"
    prompt = _ROUTE_PROMPT.format(
        ambiguities=ambiguities,
        question=question,
        history=history_lines,
    )
    client = anthropic.Anthropic()
    try:
        msg = client.messages.create(
            model="claude-haiku-4-5-20251001",
            max_tokens=64,
            messages=[{"role": "user", "content": prompt}],
        )
        return (msg.content[0].text if msg.content else "LOC").strip()
    except Exception:
        return "LOC"


def _truncate(text: str) -> str:
    if len(text) <= _MAX_RESPONSE_CHARS:
        return text
    return text[:_MAX_RESPONSE_CHARS - 1] + "…"


def _respond_to_question(question: str, task: dict) -> str:
    if _MOCK:
        return _all_clarifications(task)

    if not _STRICT:
        for prev_q, prev_a in _dialog_history:
            if prev_q.lower().strip() == question.lower().strip():
                return _truncate(f"(Already answered) {prev_a}")

    token = _route_question(question, task)

    if _DEBUG:
        print(f"[user_sim] route={token!r} q={question[:80]!r}", file=sys.stderr, flush=True)

    if token.startswith("AMB:"):
        amb_id = token[4:].strip()
        clarif = _get_clarification(task, amb_id)
        response = clarif if clarif else _all_clarifications(task)
    elif token == "LOC":
        response = _loc_response(question, task)
    elif _STRICT:
        response = "I cannot provide that information."
    else:
        response = (
            "I can't give you the exact SQL, but please check the knowledge base for "
            "the relevant definitions and column mappings. Use what you retrieved."
        )

    response = _truncate(response)
    _dialog_history.append((question, response))
    return response


def _json_respond(req_id: Any, result: Any = None, error: str | None = None) -> None:
    obj: dict = {"jsonrpc": "2.0", "id": req_id}
    if error is not None:
        obj["error"] = {"code": -32000, "message": error}
    else:
        obj["result"] = result
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main() -> None:
    task = _load_task()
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
                "serverInfo": {"name": "user-sim", "version": "0.2.0"},
            })
        elif method == "notifications/initialized":
            pass
        elif method == "tools/list":
            _json_respond(req_id, {"tools": TOOLS})
        elif method == "tools/call":
            name = params.get("name")
            args = params.get("arguments", {})
            if name == "ask_user":
                question = args.get("question", "")
                try:
                    answer = _respond_to_question(question, task)
                    _json_respond(req_id, {"content": [{"type": "text", "text": answer}]})
                except Exception as exc:
                    _json_respond(req_id, error=str(exc))
            else:
                _json_respond(req_id, error=f"Unknown tool: {name}")
        else:
            if req_id is not None:
                _json_respond(req_id, error=f"Unknown method: {method}")


if __name__ == "__main__":
    main()
