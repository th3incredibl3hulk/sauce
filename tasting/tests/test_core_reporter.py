import json
from pathlib import Path

import pytest

from tasting.core.reporter import build_run_report, diff
from tasting.core.schemas import validate


def _make_verdict(task_id, status="scored", exec_acc=1.0):
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "b@1.0",
        "run_id": "run1",
        "status": status,
        "error_message": None,
        "benchmark_scores": {"exec_accuracy": exec_acc},
        "tasting_scores": {"cost_usd": 0.01, "turn_count": 2, "latency_ms": 200},
        "variance": {"exec_accuracy": "deterministic"},
    }


def _make_trace(task_id):
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "b@1.0",
        "engine_declaration": {},
        "turns": [{"turn_index": 0, "role": "harness", "mcp_calls": [
            {"tool": "search", "input": {}, "output": {}, "latency_ms": 100,
             "knowledge_ids_returned": []}
        ]}],
        "final_answer": "ans",
        "token_cost": {
            "model_id": "claude-opus-4-7",
            "input_tokens": 100,
            "output_tokens": 50,
            "cost_usd": 0.01,
        },
        "duration_ms": 200,
    }


def test_report_validates_against_schema(tmp_path):
    verdicts = [_make_verdict("t1"), _make_verdict("t2", exec_acc=0.0)]
    traces = [_make_trace("t1"), _make_trace("t2")]
    engine = {"engine": {"name": "e", "version": "1.0", "mcp_server_url": "http://x/mcp", "tools": {}}}
    report = build_run_report(
        run_id="run1",
        benchmark="b@1.0",
        slice_name="all",
        engine_decl=engine,
        infra_state_hash="abc123",
        verdicts=verdicts,
        traces=traces,
        run_dir=tmp_path,
    )
    errors = validate("run_report", report)
    assert errors == [], [str(e) for e in errors]


def test_report_aggregate_math(tmp_path):
    verdicts = [_make_verdict("t1", exec_acc=1.0), _make_verdict("t2", exec_acc=0.0)]
    traces = [_make_trace("t1"), _make_trace("t2")]
    engine = {"engine": {"name": "e", "version": "1.0", "mcp_server_url": "http://x/mcp", "tools": {}}}
    report = build_run_report(
        run_id="run1",
        benchmark="b@1.0",
        slice_name="all",
        engine_decl=engine,
        infra_state_hash="abc123",
        verdicts=verdicts,
        traces=traces,
        run_dir=tmp_path,
    )
    assert report["aggregate"]["benchmark_scores"]["exec_accuracy"] == 0.5


def test_duplicate_task_id_raises(tmp_path):
    """Two traces with the same task_id must raise, not silently overwrite."""
    verdicts = [_make_verdict("t1")]
    traces = [_make_trace("t1"), _make_trace("t1")]  # duplicate!
    engine = {"engine": {"name": "e", "version": "1.0", "mcp_server_url": "http://x/mcp", "tools": {}}}
    with pytest.raises(ValueError, match="Duplicate trace task_id"):
        build_run_report(
            run_id="run1",
            benchmark="b@1.0",
            slice_name="all",
            engine_decl=engine,
            infra_state_hash="abc123",
            verdicts=verdicts,
            traces=traces,
            run_dir=tmp_path,
        )


def test_schema_violation_writes_raw_report(tmp_path, monkeypatch):
    """A run report schema violation must write raw_report.json before raising."""
    import collections
    import tasting.core.reporter as reporter_mod
    from unittest.mock import MagicMock

    # Build a fake error that satisfies format_errors: needs .absolute_path and .message.
    fake_error = MagicMock()
    fake_error.absolute_path = collections.deque()
    fake_error.message = "test schema violation"

    original_validate = reporter_mod.validate

    def patched_validate(name, instance):
        if name == "run_report":
            return [fake_error]
        return original_validate(name, instance)

    monkeypatch.setattr(reporter_mod, "validate", patched_validate)

    verdicts = [_make_verdict("t1")]
    traces = [_make_trace("t1")]
    engine = {"engine": {"name": "e", "version": "1.0", "mcp_server_url": "http://x/mcp", "tools": {}}}

    with pytest.raises(ValueError, match="schema violation"):
        build_run_report(
            run_id="run1",
            benchmark="b@1.0",
            slice_name="all",
            engine_decl=engine,
            infra_state_hash="abc123",
            verdicts=verdicts,
            traces=traces,
            run_dir=tmp_path,
        )

    assert (tmp_path / "raw_report.json").exists(), "raw_report.json must be written on schema failure"


def test_diff_output_format():
    def _rep(run_id, exec_acc):
        return {
            "run_id": run_id, "benchmark": "b@1.0", "slice": "all",
            "infra_state_hash": "abc123",
            "aggregate": {
                "benchmark_scores": {"exec_accuracy": exec_acc},
                "tasting_scores": {},
            },
            "variance_declaration": {"exec_accuracy": "deterministic"},
        }
    out = diff(_rep("run-a", 0.5), _rep("run-b", 0.7))
    assert "exec_accuracy" in out
    assert "+0.2" in out or "+0.20" in out


def test_disabled_tools_recorded_in_runtime(tmp_path):
    """build_run_report must record disabled_tools under runtime when provided."""
    verdicts = [_make_verdict("t1")]
    traces = [_make_trace("t1")]
    engine = {"engine": {"name": "e", "version": "1.0", "mcp_server_url": "http://x/mcp", "tools": {}}}
    report = build_run_report(
        run_id="run1",
        benchmark="b@1.0",
        slice_name="all",
        engine_decl=engine,
        infra_state_hash="abc123",
        verdicts=verdicts,
        traces=traces,
        run_dir=tmp_path,
        disabled_tools=["get_schema", "get_column_meanings"],
    )
    assert "runtime" in report
    assert report["runtime"]["disabled_tools"] == ["get_column_meanings", "get_schema"]  # sorted


def test_no_disabled_tools_no_runtime_key_added(tmp_path):
    """When disabled_tools is None, runtime.disabled_tools must not appear."""
    verdicts = [_make_verdict("t1")]
    traces = [_make_trace("t1")]
    engine = {"engine": {"name": "e", "version": "1.0", "mcp_server_url": "http://x/mcp", "tools": {}}}
    report = build_run_report(
        run_id="run1",
        benchmark="b@1.0",
        slice_name="all",
        engine_decl=engine,
        infra_state_hash="abc123",
        verdicts=verdicts,
        traces=traces,
        run_dir=tmp_path,
    )
    # runtime may or may not exist (depends on trace model_id), but if it does
    # it must not have a disabled_tools key when none were disabled.
    if "runtime" in report:
        assert "disabled_tools" not in report["runtime"]
