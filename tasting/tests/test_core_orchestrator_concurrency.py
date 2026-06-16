"""Tests for task-level concurrency in cli_run via _run_one_task + ThreadPoolExecutor."""
import json
import sys
import time
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from tasting.core.orchestrator import cli_run
from tasting.core.runner import BudgetPolicy


def _fake_task(task_id: str, sleep_s: float = 0.0):
    task = MagicMock()
    task.task_id = task_id
    task.instructions = f"task {task_id}"
    task.metadata = {"external_knowledge": [], "num_ambiguities": 0}
    return task, sleep_s


def _make_trace(task_id: str) -> dict:
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "fake@1.0.0",
        "engine_declaration": {},
        "turns": [],
        "final_answer": "",
        "token_cost": {"model_id": "claude-opus-4-7", "input_tokens": 0, "output_tokens": 0, "cost_usd": 0.0},
        "duration_ms": 0,
    }


def _make_verdict(task_id: str, run_id: str) -> dict:
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "fake@1.0.0",
        "run_id": run_id,
        "status": "scored",
        "error_message": None,
        "benchmark_scores": {"exec_accuracy": 1.0},
        "tasting_scores": {"cost_usd": 0.0, "turn_count": 0, "latency_ms": 0},
        "variance": {"exec_accuracy": "deterministic"},
    }


def _cli_run_with_mocks(tmp_path, workers, num_tasks, failing_task_ids=None):
    """Drive cli_run with all infrastructure mocked. Returns (report_path, run_dir)."""
    failing_task_ids = failing_task_ids or set()
    task_ids = [f"task_{i}" for i in range(num_tasks)]

    mock_tasks = [_fake_task(tid)[0] for tid in task_ids]

    def fake_run_task(task, engine_decl, mcp_client, budget, run_id, benchmark, **kwargs):
        if task.task_id in failing_task_ids:
            raise RuntimeError(f"simulated failure for {task.task_id}")
        return _make_trace(task.task_id)

    def fake_run_evaluator(pkg, traces, tasks, run_dir):
        return [_make_verdict(t["task_id"], "run_test") for t in traces]

    engine_yaml = tmp_path / "engine.yaml"
    engine_yaml.write_text("engine:\n  name: test\n  version: 1.0\n  mcp_server_url: http://localhost:9999/mcp\n  tools: {}\n  allow_noop_baseline: true\n")

    with (
        patch("tasting.core.orchestrator.find_package", return_value=tmp_path),
        patch("tasting.core.orchestrator.load_contract", return_value={"required_roles": {}}),
        patch("tasting.core.orchestrator.validate_engine_against_contract", return_value=[]),
        patch("tasting.core.orchestrator.is_noop_engine", return_value=False),
        patch("tasting.core.orchestrator.load_benchmark_yaml", return_value={
            "budget_policy": {"max_turns": 5, "max_cost_usd": 1.0},
            "provided_tools": [],
        }),
        patch("tasting.core.orchestrator.load_slices", return_value={"slices": {
            "solar_panel": {"filter": {"selected_database": "solar_panel"}, "task_count": num_tasks},
        }}),
        patch("tasting.core.orchestrator.load_tasks", return_value=mock_tasks),
        patch("tasting.core.orchestrator._load_system_prompt", return_value=None),
        patch("tasting.core.orchestrator.bring_up"),
        patch("tasting.core.orchestrator.infra_state_hash", return_value="abc123"),
        patch("tasting.core.orchestrator.tear_down"),
        patch("tasting.core.orchestrator._make_primary_client", return_value=MagicMock()),
        patch("tasting.core.orchestrator.run_task", side_effect=fake_run_task),
        patch("tasting.core.orchestrator.run_evaluator", side_effect=fake_run_evaluator),
        patch("tasting.core.orchestrator.build_run_report") as mock_report,
        patch("tasting.core.orchestrator.print_summary_table"),
        patch("anthropic.Anthropic"),
    ):
        # build_run_report just needs to return something plausible and write the file
        def fake_build_report(**kwargs):
            run_dir = kwargs["run_dir"]
            report = {"run_id": "run_test", "aggregate": {}}
            (run_dir / "report.json").write_text(json.dumps(report))
            return report
        mock_report.side_effect = fake_build_report

        exit_code = cli_run(
            benchmark="fake@1.0.0",
            engine_path=engine_yaml,
            slice_name="solar_panel",
            tasks_limit=num_tasks,
            workers=workers,
            runner="anthropic-loop",  # pin to loop path — concurrency tests mock run_task
        )

    return exit_code, mock_report


# ── concurrency correctness ────────────────────────────────────────────────────

def test_workers_1_produces_same_result_as_default(tmp_path):
    """Workers=1 (default) completes all tasks and calls build_run_report."""
    exit_code, mock_report = _cli_run_with_mocks(tmp_path, workers=1, num_tasks=4)
    assert exit_code == 0
    assert mock_report.called
    kwargs = mock_report.call_args.kwargs
    assert len(kwargs["traces"]) == 4


def test_workers_4_completes_all_tasks(tmp_path):
    """Workers=4 also completes all tasks with correct count."""
    exit_code, mock_report = _cli_run_with_mocks(tmp_path, workers=4, num_tasks=8)
    assert exit_code == 0
    kwargs = mock_report.call_args.kwargs
    assert len(kwargs["traces"]) == 8


def test_one_failing_task_does_not_prevent_others(tmp_path):
    """A failing task produces an error verdict; sibling tasks still score."""
    exit_code, mock_report = _cli_run_with_mocks(
        tmp_path, workers=4, num_tasks=6, failing_task_ids={"task_2"}
    )
    assert exit_code == 0
    kwargs = mock_report.call_args.kwargs
    # 5 successful traces + 1 error verdict
    assert len(kwargs["traces"]) == 5
    error_vs = [v for v in kwargs["verdicts"] if v.get("status") == "error"]
    assert len(error_vs) == 1
    assert error_vs[0]["task_id"] == "task_2"


# ── SDK runner concurrency ─────────────────────────────────────────────────────

def _cli_run_sdk_with_mocks(tmp_path, workers, num_tasks, failing_task_ids=None):
    """Drive cli_run with claude-sdk runner, mocking run_task_claude."""
    failing_task_ids = failing_task_ids or set()
    task_ids = [f"task_{i}" for i in range(num_tasks)]
    mock_tasks = [_fake_task(tid)[0] for tid in task_ids]

    def fake_run_task_claude(task, engine_decl, mcp_servers, budget, run_id, benchmark, **kwargs):
        if task.task_id in failing_task_ids:
            raise RuntimeError(f"simulated failure for {task.task_id}")
        # Verify each task gets an INDEPENDENT mcp_servers dict copy
        fake_run_task_claude.seen_server_dicts.append(id(mcp_servers))
        return _make_trace(task.task_id)
    fake_run_task_claude.seen_server_dicts = []

    def fake_run_evaluator(pkg, traces, tasks, run_dir):
        return [_make_verdict(t["task_id"], "run_test") for t in traces]

    engine_yaml = tmp_path / "engine.yaml"
    engine_yaml.write_text(
        "engine:\n  name: test\n  version: 1.0\n"
        "  mcp_server_url: http://localhost:9999/mcp\n  tools: {}\n"
    )

    with (
        patch("tasting.core.orchestrator.find_package", return_value=tmp_path),
        patch("tasting.core.orchestrator.load_contract", return_value={"required_roles": {}}),
        patch("tasting.core.orchestrator.validate_engine_against_contract", return_value=[]),
        patch("tasting.core.orchestrator.is_noop_engine", return_value=False),
        patch("tasting.core.orchestrator.load_benchmark_yaml", return_value={
            "budget_policy": {"max_turns": 5, "max_cost_usd": 1.0},
            "provided_tools": [],
        }),
        patch("tasting.core.orchestrator.load_slices", return_value={"slices": {
            "solar_panel": {"filter": {"selected_database": "solar_panel"}, "task_count": num_tasks},
        }}),
        patch("tasting.core.orchestrator.load_tasks", return_value=mock_tasks),
        patch("tasting.core.orchestrator._load_system_prompt", return_value=None),
        patch("tasting.core.orchestrator.bring_up"),
        patch("tasting.core.orchestrator.infra_state_hash", return_value="abc123"),
        patch("tasting.core.orchestrator.tear_down"),
        patch("tasting.core.orchestrator.run_task_claude", side_effect=fake_run_task_claude),
        patch("tasting.core.orchestrator.run_evaluator", side_effect=fake_run_evaluator),
        patch("tasting.core.orchestrator.build_run_report") as mock_report,
        patch("tasting.core.orchestrator.print_summary_table"),
        patch.dict(sys.modules, {"claude_agent_sdk": MagicMock()}),
    ):
        def fake_build_report(**kwargs):
            run_dir = kwargs["run_dir"]
            report = {"run_id": "run_test", "aggregate": {}}
            (run_dir / "report.json").write_text(json.dumps(report))
            return report
        mock_report.side_effect = fake_build_report

        exit_code = cli_run(
            benchmark="fake@1.0.0",
            engine_path=engine_yaml,
            slice_name="solar_panel",
            tasks_limit=num_tasks,
            workers=workers,
            runner="claude-sdk",
        )

    return exit_code, mock_report, fake_run_task_claude


def test_sdk_workers_4_completes_all_tasks(tmp_path):
    """SDK runner with workers=4 completes all tasks."""
    exit_code, mock_report, _ = _cli_run_sdk_with_mocks(tmp_path, workers=4, num_tasks=6)
    assert exit_code == 0
    kwargs = mock_report.call_args.kwargs
    assert len(kwargs["traces"]) == 6


def test_sdk_per_task_server_dicts_are_independent(tmp_path):
    """Each task must receive a distinct mcp_servers dict (no shared-mutation under workers)."""
    _, _, fake_fn = _cli_run_sdk_with_mocks(tmp_path, workers=4, num_tasks=6)
    # All recorded dict ids must be unique — each task must have got its own copy
    seen = fake_fn.seen_server_dicts
    assert len(seen) == 6
    # dicts may share the same content but must be distinct objects
    assert len(set(seen)) == 6, "Shared mcp_servers dict between concurrent tasks"


def test_sdk_one_failing_task_does_not_prevent_others(tmp_path):
    """SDK runner: a failing task produces an error verdict; sibling tasks still score."""
    exit_code, mock_report, _ = _cli_run_sdk_with_mocks(
        tmp_path, workers=4, num_tasks=6, failing_task_ids={"task_3"}
    )
    assert exit_code == 0
    kwargs = mock_report.call_args.kwargs
    assert len(kwargs["traces"]) == 5
    error_vs = [v for v in kwargs["verdicts"] if v.get("status") == "error"]
    assert len(error_vs) == 1
    assert error_vs[0]["task_id"] == "task_3"
