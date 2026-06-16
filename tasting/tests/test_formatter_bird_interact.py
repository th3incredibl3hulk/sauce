"""Tests for bird-interact formatter.py — submit_sql precedence over execute_sql."""
import sys
from pathlib import Path

import pytest

# Load the formatter directly (it's not a package module).
_PKG = Path(__file__).parent.parent / "benchmarks" / "bird-interact@1.0.0"
sys.path.insert(0, str(_PKG))
from formatter import format_submission  # noqa: E402


_METADATA = {
    "instance_id": "solar_panel_1",
    "selected_database": "solar_panel",
    "sol_sql": ["SELECT 1"],
    "test_cases": [],
    "preprocess_sql": [],
    "clean_up_sqls": [],
    "conditions": None,
    "external_knowledge": [],
}


def _trace(calls: list[dict]) -> dict:
    return {
        "schema_version": 1,
        "task_id": "solar_panel_1",
        "benchmark": "bird-interact@1.0.0",
        "engine_declaration": {},
        "turns": [
            {
                "turn_index": 0,
                "role": "harness",
                "mcp_calls": calls,
                "agent_output": "",
            }
        ],
        "final_answer": "",
        "token_cost": {"model_id": "m", "input_tokens": 0, "output_tokens": 0, "cost_usd": 0.0},
        "duration_ms": 100,
    }


def test_submit_sql_takes_precedence_over_execute_sql():
    calls = [
        {"tool": "execute_sql", "input": {"sql": "SELECT wrong FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 0, "knowledge_ids_returned": []},
        {"tool": "submit_sql", "input": {"sql": "SELECT correct FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 1, "knowledge_ids_returned": []},
        # A trailing execute_sql after submit_sql must NOT overwrite the submission.
        {"tool": "execute_sql", "input": {"sql": "SELECT trailing FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 2, "knowledge_ids_returned": []},
    ]
    result = format_submission(_trace(calls), _METADATA)
    assert result["pred_sqls"] == ["SELECT correct FROM t"]


def test_last_submit_sql_wins_when_multiple():
    calls = [
        {"tool": "submit_sql", "input": {"sql": "SELECT first FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 0, "knowledge_ids_returned": []},
        {"tool": "submit_sql", "input": {"sql": "SELECT final FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 1, "knowledge_ids_returned": []},
    ]
    result = format_submission(_trace(calls), _METADATA)
    assert result["pred_sqls"] == ["SELECT final FROM t"]


def test_fallback_to_last_execute_sql_when_no_submit_sql():
    calls = [
        {"tool": "execute_sql", "input": {"sql": "SELECT first FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 0, "knowledge_ids_returned": []},
        {"tool": "execute_sql", "input": {"sql": "SELECT last FROM t"}, "output": {}, "latency_ms": 10, "timestamp_ms": 1, "knowledge_ids_returned": []},
    ]
    result = format_submission(_trace(calls), _METADATA)
    assert result["pred_sqls"] == ["SELECT last FROM t"]


def test_empty_pred_sqls_when_no_sql_calls():
    calls = [
        {"tool": "search_knowledge", "input": {"query": "something"}, "output": {}, "latency_ms": 10, "timestamp_ms": 0, "knowledge_ids_returned": ["1"]},
    ]
    result = format_submission(_trace(calls), _METADATA)
    assert result["pred_sqls"] == []


def test_task_metadata_fields_passed_through():
    result = format_submission(_trace([]), _METADATA)
    assert result["instance_id"] == "solar_panel_1"
    assert result["selected_database"] == "solar_panel"
    assert result["sol_sql"] == ["SELECT 1"]
