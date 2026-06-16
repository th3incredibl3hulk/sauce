"""BIRD-Interact PostgreSQL MCP shim.

Exposes three tools matching the paper's a-Interact action space:
  - execute_sql(sql)             — run SQL; automatically rolled back
  - get_schema(table?)           — return CREATE TABLE DDL for all tables or one table
  - get_column_meanings(table?)  — return column descriptions from information_schema

Each execute_sql call uses a SAVEPOINT so the agent can trial-and-error without
polluting the evaluation state.

Env vars:
  TASTING_DB_DSN   — postgres connection string
  TASTING_DB_NAME  — database name to connect to (e.g. solar_panel)
"""
from __future__ import annotations

import datetime
import decimal
import json
import os
import sys
import uuid
from typing import Any

_DSN_BASE = os.environ.get("TASTING_DB_DSN", "")


def _json_default(o: Any) -> Any:
    """Encode DB values psycopg returns that json.dumps can't natively handle.

    Without this, any query selecting a NUMERIC column fails with
    'Object of type Decimal is not JSON serializable', forcing the agent to
    discover the limitation and CAST(... AS FLOAT) as a workaround (wasted
    turns, and a likely source of avoidable task failures).
    """
    if isinstance(o, decimal.Decimal):
        # Integral NUMERICs (counts) stay ints; fractional ones become floats.
        return int(o) if o == o.to_integral_value() else float(o)
    if isinstance(o, (datetime.datetime, datetime.date, datetime.time)):
        return o.isoformat()
    if isinstance(o, (bytes, bytearray, memoryview)):
        return bytes(o).decode("utf-8", "replace")
    return str(o)

TOOLS = [
    {
        "name": "execute_sql",
        "description": (
            "Execute a SQL statement against the target database and return the results. "
            "Each call is automatically rolled back so it does not affect the evaluation state. "
            "Use this to trial-and-error your SQL before submitting."
        ),
        "inputSchema": {
            "type": "object",
            "required": ["sql"],
            "properties": {
                "sql": {"type": "string", "description": "SQL statement to execute."},
            },
        },
    },
    {
        "name": "submit_sql",
        "description": (
            "Submit your final SQL answer. This is your definitive submission — "
            "the last call to submit_sql is captured as your answer. "
            "Call this only when you are confident in your SQL."
        ),
        "inputSchema": {
            "type": "object",
            "required": ["sql"],
            "properties": {
                "sql": {"type": "string", "description": "Your final SQL answer."},
            },
        },
    },
    {
        "name": "get_schema",
        "description": (
            "Return the CREATE TABLE DDL for all tables in the database, "
            "or for a specific table if table is provided."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "table": {
                    "type": "string",
                    "description": "Table name (optional). If omitted, returns DDL for all tables.",
                },
            },
        },
    },
    {
        "name": "get_column_meanings",
        "description": (
            "Return column names and descriptions for all tables or a specific table."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "table": {
                    "type": "string",
                    "description": "Table name (optional). If omitted, returns all tables.",
                },
            },
        },
    },
    {
        "name": "get_all_column_meanings",
        "description": "Return column names and descriptions for all tables in the database.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "get_column_meaning",
        "description": "Return the description for a specific column in a specific table.",
        "inputSchema": {
            "type": "object",
            "required": ["table", "column"],
            "properties": {
                "table": {"type": "string", "description": "Table name."},
                "column": {"type": "string", "description": "Column name."},
            },
        },
    },
]


def _get_conn():
    try:
        import psycopg2  # type: ignore
    except ImportError:
        raise RuntimeError("psycopg2 not installed. Run: pip install psycopg2-binary")

    dsn_base = os.environ.get("TASTING_DB_DSN", "") or _DSN_BASE
    if not dsn_base:
        raise RuntimeError("TASTING_DB_DSN not set.")

    db_name = os.environ.get("TASTING_DB_NAME", "")
    dsn = dsn_base
    if db_name:
        from urllib.parse import urlparse, urlunparse
        p = urlparse(dsn)
        dsn = urlunparse(p._replace(path=f"/{db_name}"))

    return psycopg2.connect(dsn)


def _execute_sql(sql: str) -> str:
    conn = _get_conn()
    try:
        sp = f"sp_{uuid.uuid4().hex[:16]}"
        with conn:
            with conn.cursor() as cur:
                cur.execute(f"SAVEPOINT {sp}")
                try:
                    cur.execute(sql)
                    if cur.description:
                        cols = [d[0] for d in cur.description]
                        rows = cur.fetchmany(50)
                        result = {"columns": cols, "rows": [list(r) for r in rows]}
                        if len(rows) == 50:
                            result["truncated"] = True
                    else:
                        result = {"rowcount": cur.rowcount}
                    cur.execute(f"ROLLBACK TO SAVEPOINT {sp}")
                    return json.dumps(result, default=_json_default)
                except Exception as exc:
                    cur.execute(f"ROLLBACK TO SAVEPOINT {sp}")
                    return json.dumps({"error": str(exc)})
    finally:
        conn.close()


def _get_schema(table: str | None = None) -> str:
    conn = _get_conn()
    try:
        with conn.cursor() as cur:
            if table:
                tables = [table]
            else:
                cur.execute(
                    "SELECT table_name FROM information_schema.tables "
                    "WHERE table_schema = 'public' ORDER BY table_name"
                )
                tables = [r[0] for r in cur.fetchall()]

            ddl_parts: list[str] = []
            for tbl in tables:
                cur.execute(
                    """
                    SELECT column_name, data_type, is_nullable, column_default
                    FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = %s
                    ORDER BY ordinal_position
                    """,
                    (tbl,),
                )
                cols = cur.fetchall()
                col_defs = []
                for cname, dtype, nullable, default in cols:
                    col_def = f"  {cname} {dtype}"
                    if default:
                        col_def += f" DEFAULT {default}"
                    if nullable == "NO":
                        col_def += " NOT NULL"
                    col_defs.append(col_def)
                ddl_parts.append(f"CREATE TABLE {tbl} (\n" + ",\n".join(col_defs) + "\n);")

            return "\n\n".join(ddl_parts) if ddl_parts else "No tables found."
    finally:
        conn.close()


def _get_column_meanings(table: str | None = None) -> str:
    conn = _get_conn()
    try:
        with conn.cursor() as cur:
            query = """
                SELECT c.table_name, c.column_name, c.data_type,
                       pgd.description
                FROM information_schema.columns c
                LEFT JOIN pg_catalog.pg_statio_all_tables st
                  ON st.schemaname = c.table_schema AND st.relname = c.table_name
                LEFT JOIN pg_catalog.pg_description pgd
                  ON pgd.objoid = st.relid AND pgd.objsubid = c.ordinal_position
                WHERE c.table_schema = 'public'
            """
            params: list = []
            if table:
                query += " AND c.table_name = %s"
                params.append(table)
            query += " ORDER BY c.table_name, c.ordinal_position"
            cur.execute(query, params)
            rows = cur.fetchall()

            result: dict[str, list] = {}
            for tbl, col, dtype, desc in rows:
                result.setdefault(tbl, []).append({
                    "column": col,
                    "type": dtype,
                    "description": desc or "",
                })
            return json.dumps(result, indent=2)
    finally:
        conn.close()


def _submit_sql(sql: str) -> str:
    """Run the submitted SQL (SAVEPOINT-wrapped so infra stays clean) and return result."""
    return _execute_sql(sql)


def _get_column_meaning(table: str, column: str) -> str:
    conn = _get_conn()
    try:
        with conn.cursor() as cur:
            query = """
                SELECT c.column_name, c.data_type, pgd.description
                FROM information_schema.columns c
                LEFT JOIN pg_catalog.pg_statio_all_tables st
                  ON st.schemaname = c.table_schema AND st.relname = c.table_name
                LEFT JOIN pg_catalog.pg_description pgd
                  ON pgd.objoid = st.relid AND pgd.objsubid = c.ordinal_position
                WHERE c.table_schema = 'public'
                  AND c.table_name = %s AND c.column_name = %s
            """
            cur.execute(query, (table, column))
            row = cur.fetchone()
            if not row:
                return json.dumps({"error": f"Column '{table}.{column}' not found."})
            return json.dumps({"column": row[0], "type": row[1], "description": row[2] or ""})
    finally:
        conn.close()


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
                "serverInfo": {"name": "db-exec", "version": "0.1.0"},
            })
        elif method == "notifications/initialized":
            pass
        elif method == "tools/list":
            _json_respond(req_id, {"tools": TOOLS})
        elif method == "tools/call":
            name = params.get("name")
            args = params.get("arguments", {})
            try:
                if name == "execute_sql":
                    text = _execute_sql(args.get("sql", ""))
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "submit_sql":
                    text = _submit_sql(args.get("sql", ""))
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "get_schema":
                    text = _get_schema(args.get("table"))
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "get_column_meanings":
                    text = _get_column_meanings(args.get("table"))
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "get_all_column_meanings":
                    text = _get_column_meanings(None)
                    _json_respond(req_id, {"content": [{"type": "text", "text": text}]})
                elif name == "get_column_meaning":
                    text = _get_column_meaning(args.get("table", ""), args.get("column", ""))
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
