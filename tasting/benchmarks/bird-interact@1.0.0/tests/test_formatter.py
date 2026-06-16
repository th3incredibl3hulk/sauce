import sys
from pathlib import Path

import pytest

# Make the benchmark package importable
sys.path.insert(0, str(Path(__file__).parent.parent))

from formatter import format_submission


def _trace(sql_calls=None, task_id="solar_panel_1"):
    calls = []
    for sql in (sql_calls or []):
        calls.append({
            "tool": "execute_sql",
            "input": {"sql": sql},
            "output": {"rows": []},
            "latency_ms": 100,
            "knowledge_ids_returned": [],
        })
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "bird-interact@1.0.0",
        "engine_declaration": {},
        "turns": [{"turn_index": 0, "role": "harness", "mcp_calls": calls}],
        "final_answer": "done",
        "token_cost": {"input_tokens": 10, "output_tokens": 5, "cost_usd": 0.001},
        "duration_ms": 100,
    }


_META = {
    "instance_id": "solar_panel_1",
    "selected_database": "solar_panel",
    "sol_sql": ["SELECT 1"],
    "test_cases": [],
    "preprocess_sql": [],
    "clean_up_sqls": [],
    "conditions": {"decimal": 4, "distinct": False, "order": False},
}


def test_last_sql_wins():
    trace = _trace(["SELECT 1", "SELECT 2"])
    sub = format_submission(trace, _META)
    assert sub["pred_sqls"] == ["SELECT 2"]


def test_no_sql_call_emits_empty():
    trace = _trace([])
    sub = format_submission(trace, _META)
    assert sub["pred_sqls"] == []


def test_single_sql():
    trace = _trace(["SELECT 42"])
    sub = format_submission(trace, _META)
    assert sub["pred_sqls"] == ["SELECT 42"]


def test_missing_metadata_raises():
    with pytest.raises(ValueError, match="task_metadata"):
        format_submission(_trace(["SELECT 1"]), {})


def test_output_fields():
    sub = format_submission(_trace(["SELECT 1"]), _META)
    required = {"instance_id", "selected_database", "pred_sqls", "sol_sql",
                "test_cases", "preprocess_sql", "clean_up_sqls", "conditions"}
    assert required.issubset(sub.keys())


def test_pure_function():
    t = _trace(["SELECT 1"])
    r1 = format_submission(t, _META)
    r2 = format_submission(t, _META)
    assert r1 == r2
