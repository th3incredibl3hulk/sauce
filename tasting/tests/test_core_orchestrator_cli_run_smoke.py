"""Smoke test for cli_run: mocks infra + engine, exercises the full lifecycle."""
import json
import sys
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
import yaml

from tasting.core.task import TastingTask


# ── helpers ───────────────────────────────────────────────────────────────────

def _make_fake_pkg(tmp_path: Path) -> Path:
    pkg = tmp_path / "fake-bench@1.0.0"
    pkg.mkdir()
    (pkg / "benchmark.yaml").write_text(
        "name: fake-bench\nversion: '1.0.0'\nfamily: test\n"
        "description: 'Smoke test bench'\neval_commit: 'abc1234'\n"
        "supported_slices:\n  - all\nrequired_engine_roles:\n  - retrieval\n"
        "budget_policy:\n  max_turns: 5\n  max_cost_usd: 1.0\n"
    )
    (pkg / "contract.yaml").write_text(
        "required_roles:\n  retrieval:\n    required_output_fields: [knowledge_id_field]\n"
    )
    (pkg / "slices.yaml").write_text(
        "slices:\n  all:\n    description: all\n    filter: null\n"
    )
    (pkg / "system_prompt.txt").write_text("You are a helpful assistant.")
    infra = pkg / "infra"
    infra.mkdir()
    (infra / "docker-compose.yml").write_text("services: {}\n")
    (infra / "seed.sh").write_text("#!/bin/bash\necho ok\n")
    (pkg / "eval").mkdir()
    (pkg / "eval" / "pyproject.toml").write_text("[project]\nname='e'\nversion='1.0'\n")
    return pkg


def _make_engine_yaml(tmp_path: Path) -> Path:
    p = tmp_path / "engine.yaml"
    p.write_text(
        "engine:\n"
        "  name: test-engine\n"
        "  version: '1.0'\n"
        "  mcp_server_url: 'http://localhost:3000/mcp'\n"
        "  tools:\n"
        "    retrieval:\n"
        "      tool_name: search\n"
        "      knowledge_id_field: 'result.id'\n"
    )
    return p


def _make_verdict(task_id: str, run_id: str) -> dict:
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "fake-bench@1.0.0",
        "run_id": run_id,
        "status": "scored",
        "benchmark_scores": {"exec_accuracy": 1.0},
        "tasting_scores": {},
        "variance": {"exec_accuracy": "deterministic"},
    }


def _make_trace(task_id: str, run_id: str) -> dict:
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "fake-bench@1.0.0",
        "engine_declaration": {},
        "turns": [],
        "final_answer": "done",
        "token_cost": {"model_id": "m", "input_tokens": 10, "output_tokens": 5, "cost_usd": 0.001},
        "duration_ms": 200,
    }


# ── smoke test ─────────────────────────────────────────────────────────────────

@patch("tasting.core.orchestrator.tear_down")
@patch("tasting.core.orchestrator.bring_up")
@patch("tasting.core.orchestrator.infra_state_hash", return_value="aabbcc")
@patch("tasting.core.orchestrator.run_task")
@patch("tasting.core.orchestrator.run_evaluator")
@patch("tasting.core.orchestrator.MultiMCPClient")
@patch("tasting.core.orchestrator.MCPHttpEngine")
def test_cli_run_happy_path(
    mock_http_engine,
    mock_multi_client,
    mock_run_evaluator,
    mock_run_task,
    mock_infra_hash,
    mock_bring_up,
    mock_tear_down,
    tmp_path,
    monkeypatch,
):
    pkg = _make_fake_pkg(tmp_path)
    engine_yaml = _make_engine_yaml(tmp_path)

    tasks = [
        TastingTask("t1", "q1", {}, {"instance_id": "t1"}),
        TastingTask("t2", "q2", {}, {"instance_id": "t2"}),
    ]

    # Patch find_package to return our fake pkg
    monkeypatch.setattr("tasting.core.orchestrator.find_package", lambda _: pkg)
    # Patch load_tasks to return controlled tasks
    monkeypatch.setattr("tasting.core.orchestrator.load_tasks", lambda *a, **kw: tasks)
    # Patch RUNS_DIR to tmp
    monkeypatch.setattr("tasting.core.orchestrator.RUNS_DIR", tmp_path / "runs")

    def fake_run_task(task, *args, **kwargs):
        return _make_trace(task.task_id, "run_xxx")

    mock_run_task.side_effect = fake_run_task

    # run_evaluator returns verdicts keyed by run_id from run_dir
    def fake_run_evaluator(pkg, traces, tasks, run_dir):
        run_id = run_dir.name
        return [_make_verdict(t["task_id"], run_id) for t in traces]

    mock_run_evaluator.side_effect = fake_run_evaluator

    # Stub the MCP client
    stub_client = MagicMock()
    stub_client.tools_list.return_value = [{"name": "search", "description": ""}]
    mock_http_engine.return_value = stub_client
    mock_multi_client.return_value = stub_client

    from tasting.core.orchestrator import cli_run

    exit_code = cli_run(
        benchmark="fake-bench@1.0.0",
        engine_path=engine_yaml,
        slice_name="all",
        tasks_limit=2,
        runner="anthropic-loop",  # explicit loop path so test stays independent of SDK
    )

    assert exit_code == 0
    mock_bring_up.assert_called_once()
    mock_tear_down.assert_called_once()

    # report.json should be on disk
    runs_dir = tmp_path / "runs"
    run_dirs = list(runs_dir.iterdir()) if runs_dir.exists() else []
    assert run_dirs, "No run directory created"
    report_path = run_dirs[0] / "report.json"
    assert report_path.exists(), "report.json not written"

    report = json.loads(report_path.read_text())
    assert report["tasks_completed"] == 2
    assert report["tasks_errored"] == 0


@patch("tasting.core.orchestrator.tear_down")
@patch("tasting.core.orchestrator.bring_up")
@patch("tasting.core.orchestrator.infra_state_hash", return_value="aabbcc")
@patch("tasting.core.orchestrator.run_task")
@patch("tasting.core.orchestrator.run_evaluator")
@patch("tasting.core.orchestrator.MultiMCPClient")
@patch("tasting.core.orchestrator.MCPHttpEngine")
def test_cli_run_one_task_error_lands_in_tasks_errored(
    mock_http_engine,
    mock_multi_client,
    mock_run_evaluator,
    mock_run_task,
    mock_infra_hash,
    mock_bring_up,
    mock_tear_down,
    tmp_path,
    monkeypatch,
):
    pkg = _make_fake_pkg(tmp_path)
    engine_yaml = _make_engine_yaml(tmp_path)

    tasks = [
        TastingTask("t1", "q1", {}, {"instance_id": "t1"}),
        TastingTask("t2", "q2", {}, {"instance_id": "t2"}),
    ]

    monkeypatch.setattr("tasting.core.orchestrator.find_package", lambda _: pkg)
    monkeypatch.setattr("tasting.core.orchestrator.load_tasks", lambda *a, **kw: tasks)
    monkeypatch.setattr("tasting.core.orchestrator.RUNS_DIR", tmp_path / "runs")

    call_count = [0]

    def fake_run_task(task, *args, **kwargs):
        call_count[0] += 1
        if task.task_id == "t1":
            raise RuntimeError("simulated task failure")
        return _make_trace(task.task_id, "run_xxx")

    mock_run_task.side_effect = fake_run_task

    def fake_run_evaluator(pkg, traces, tasks, run_dir):
        run_id = run_dir.name
        return [_make_verdict(t["task_id"], run_id) for t in traces]

    mock_run_evaluator.side_effect = fake_run_evaluator

    stub_client = MagicMock()
    stub_client.tools_list.return_value = []
    mock_http_engine.return_value = stub_client
    mock_multi_client.return_value = stub_client

    from tasting.core.orchestrator import cli_run

    exit_code = cli_run(
        benchmark="fake-bench@1.0.0",
        engine_path=engine_yaml,
        slice_name="all",
        tasks_limit=2,
        runner="anthropic-loop",  # explicit loop path
    )

    assert exit_code == 0
    mock_tear_down.assert_called_once()

    runs_dir = tmp_path / "runs"
    report = json.loads(list(runs_dir.iterdir())[0].joinpath("report.json").read_text())
    assert report["tasks_errored"] == 1
    assert report["tasks_completed"] == 1


@patch("tasting.core.orchestrator.bring_up", side_effect=RuntimeError("port conflict"))
def test_cli_run_infra_failure_writes_stub_report(mock_bring_up, tmp_path, monkeypatch):
    pkg = _make_fake_pkg(tmp_path)
    engine_yaml = _make_engine_yaml(tmp_path)

    tasks = [TastingTask("t1", "q1", {}, {})]
    monkeypatch.setattr("tasting.core.orchestrator.find_package", lambda _: pkg)
    monkeypatch.setattr("tasting.core.orchestrator.load_tasks", lambda *a, **kw: tasks)
    monkeypatch.setattr("tasting.core.orchestrator.RUNS_DIR", tmp_path / "runs")

    from tasting.core.orchestrator import cli_run

    exit_code = cli_run(benchmark="fake-bench@1.0.0", engine_path=engine_yaml, slice_name="all", runner="anthropic-loop")

    assert exit_code == 1
    runs_dir = tmp_path / "runs"
    run_dirs = list(runs_dir.iterdir()) if runs_dir.exists() else []
    assert run_dirs, "No run directory created even for failed infra"
    report = json.loads((run_dirs[0] / "report.json").read_text())
    assert report["status"] == "infra_failed"
    assert "port conflict" in report["error"]


# ── SDK runner path ────────────────────────────────────────────────────────────

@patch("tasting.core.orchestrator.tear_down")
@patch("tasting.core.orchestrator.bring_up")
@patch("tasting.core.orchestrator.infra_state_hash", return_value="aabbcc")
@patch("tasting.core.orchestrator.run_task_claude")
@patch("tasting.core.orchestrator.run_evaluator")
def test_cli_run_sdk_path_happy(
    mock_run_evaluator,
    mock_run_task_claude,
    mock_infra_hash,
    mock_bring_up,
    mock_tear_down,
    tmp_path,
    monkeypatch,
):
    """claude-sdk path: run_task_claude called; MCPHttpEngine and MultiMCPClient NOT constructed."""
    pkg = _make_fake_pkg(tmp_path)
    engine_yaml = _make_engine_yaml(tmp_path)

    tasks = [
        TastingTask("t1", "q1", {}, {"instance_id": "t1"}),
    ]

    monkeypatch.setattr("tasting.core.orchestrator.find_package", lambda _: pkg)
    monkeypatch.setattr("tasting.core.orchestrator.load_tasks", lambda *a, **kw: tasks)
    monkeypatch.setattr("tasting.core.orchestrator.RUNS_DIR", tmp_path / "runs")

    def fake_run_task_claude(task, *args, **kwargs):
        return _make_trace(task.task_id, "run_sdk")

    mock_run_task_claude.side_effect = fake_run_task_claude

    def fake_run_evaluator(pkg, traces, tasks, run_dir):
        return [_make_verdict(t["task_id"], run_dir.name) for t in traces]

    mock_run_evaluator.side_effect = fake_run_evaluator

    from tasting.core.orchestrator import cli_run

    with patch("tasting.core.orchestrator.MCPHttpEngine") as mock_http_eng, \
         patch("tasting.core.orchestrator.MultiMCPClient") as mock_multi, \
         patch.dict(sys.modules, {"claude_agent_sdk": MagicMock()}):

        exit_code = cli_run(
            benchmark="fake-bench@1.0.0",
            engine_path=engine_yaml,
            slice_name="all",
            tasks_limit=1,
            runner="claude-sdk",
        )

        # SDK path must NOT build in-process MCP clients
        mock_http_eng.assert_not_called()
        mock_multi.assert_not_called()

    assert exit_code == 0
    mock_bring_up.assert_called_once()
    mock_tear_down.assert_called_once()

    # Verify run_task_claude was called with mcp_servers dict and cwd
    mock_run_task_claude.assert_called_once()
    call_args = mock_run_task_claude.call_args
    assert "mcp_servers" in call_args.kwargs or len(call_args.args) >= 3, (
        "run_task_claude must receive mcp_servers"
    )
    assert call_args.kwargs.get("cwd") == str(pkg), "cwd must be benchmark package dir"

    # report.json must be produced
    runs_dir = tmp_path / "runs"
    run_dirs = list(runs_dir.iterdir())
    assert run_dirs
    report = json.loads((run_dirs[0] / "report.json").read_text())
    assert report["tasks_completed"] == 1


def test_cli_run_invalid_runner_returns_error(tmp_path, monkeypatch):
    """An unrecognised runner value must return exit code 1 without starting infra."""
    pkg = _make_fake_pkg(tmp_path)
    engine_yaml = _make_engine_yaml(tmp_path)

    monkeypatch.setattr("tasting.core.orchestrator.find_package", lambda _: pkg)
    monkeypatch.setattr("tasting.core.orchestrator.load_tasks", lambda *a, **kw: [])
    monkeypatch.setattr("tasting.core.orchestrator.RUNS_DIR", tmp_path / "runs")

    from tasting.core.orchestrator import cli_run

    with patch("tasting.core.orchestrator.bring_up") as mock_bring_up:
        exit_code = cli_run(
            benchmark="fake-bench@1.0.0",
            engine_path=engine_yaml,
            runner="nonsense-runner",
        )
        assert exit_code == 1
        mock_bring_up.assert_not_called()


def test_cli_run_sdk_engine_server_entry_is_http(tmp_path, monkeypatch):
    """SDK path must produce a type:http mcp_servers entry for an HTTP engine."""
    import os
    from tasting.core.orchestrator import _engine_server_entry_sdk

    engine_decl = {
        "engine": {
            "name": "brain",
            "version": "1.0",
            "mcp_server_url": "http://localhost:8080/mcp/explore/proj-123",
            "mcp_headers": {"X-Finch-Tenant": "acme"},
            "mcp_auth": {"kind": "bearer", "token": "tok-abc"},
            "tools": {
                "retrieval": {
                    "tool_name": "search_notes",
                    "knowledge_id_field": "result[*].source_document.body.id",
                }
            },
        }
    }
    entry = _engine_server_entry_sdk(engine_decl)
    assert entry is not None
    server_name, cfg = next(iter(entry.items()))
    assert server_name == "brain"
    assert cfg["type"] == "http"
    assert "8080" in cfg["url"]
    assert cfg.get("headers", {}).get("X-Finch-Tenant") == "acme"
    assert cfg["headers"]["Authorization"] == "Bearer tok-abc"


def test_cli_run_sdk_sidecar_entries(tmp_path):
    """_sidecar_server_entries_sdk must produce stdio entries with correct command/args/env."""
    from tasting.core.orchestrator import _sidecar_server_entries_sdk

    bm_yaml = {
        "provided_tools": [
            {
                "id": "db_exec",
                "command": ["uv", "run", "--project", "eval", "python", "infra/db_exec/shim.py"],
                "env": {"TASTING_DB_NAME": "solar_panel"},
            },
            {
                "id": "user_sim",
                "command": ["python3", "infra/user_sim/shim.py"],
                "task_data_path_env": "TASTING_USERSIM_TASK_FILE",
            },
        ]
    }

    entries = _sidecar_server_entries_sdk(bm_yaml, tmp_path)
    # user_sim has task_data_path_env so it must NOT appear in persistent entries
    assert "user_sim" not in entries
    assert "db_exec" in entries

    db_entry = entries["db_exec"]
    assert db_entry["command"] == "uv"
    assert db_entry["args"] == ["run", "--project", "eval", "python", "infra/db_exec/shim.py"]
    assert db_entry["env"]["TASTING_DB_NAME"] == "solar_panel"


def test_cli_run_sdk_per_task_entries(tmp_path):
    """_per_task_server_entries_sdk must inject task file path into env."""
    from tasting.core.orchestrator import _per_task_server_entries_sdk

    bm_yaml = {
        "provided_tools": [
            {
                "id": "user_sim",
                "command": ["python3", "infra/user_sim/shim.py"],
                "task_data_path_env": "TASTING_USERSIM_TASK_FILE",
            },
        ]
    }
    task_file = tmp_path / "task_0_t1.json"
    entries = _per_task_server_entries_sdk(bm_yaml, tmp_path, task_file)

    assert "user_sim" in entries
    assert entries["user_sim"]["env"]["TASTING_USERSIM_TASK_FILE"] == str(task_file)
    assert entries["user_sim"]["command"] == "python3"
    assert entries["user_sim"]["args"] == ["infra/user_sim/shim.py"]
