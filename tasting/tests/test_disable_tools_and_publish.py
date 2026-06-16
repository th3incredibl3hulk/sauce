"""Tests for --disable-tool expansion and `tasting run publish`."""
from __future__ import annotations

import json
import shutil
from pathlib import Path
from unittest.mock import patch

import pytest
from typer.testing import CliRunner

from tasting.core.cli import app
from tasting.core.orchestrator import _expand_disabled_tools_for_sdk


# ── _expand_disabled_tools_for_sdk ────────────────────────────────────────────

def test_expand_produces_namespaced_names():
    result = _expand_disabled_tools_for_sdk(
        bare_names=["get_schema"],
        server_names=["db_exec", "user_sim", "brain"],
    )
    assert "mcp__db_exec__get_schema" in result
    assert "mcp__user_sim__get_schema" in result
    assert "mcp__brain__get_schema" in result
    assert len(result) == 3


def test_expand_multiple_tools():
    result = _expand_disabled_tools_for_sdk(
        bare_names=["get_schema", "get_column_meanings"],
        server_names=["db_exec"],
    )
    assert "mcp__db_exec__get_schema" in result
    assert "mcp__db_exec__get_column_meanings" in result
    assert len(result) == 2


def test_expand_empty_bare_names():
    result = _expand_disabled_tools_for_sdk(bare_names=[], server_names=["db_exec"])
    assert result == []


def test_expand_empty_server_names():
    result = _expand_disabled_tools_for_sdk(bare_names=["get_schema"], server_names=[])
    assert result == []


def test_expand_includes_per_task_sidecar_names():
    """Per-task sidecar IDs (e.g. user_sim) must appear in server_names so their
    tools are namespaced correctly. This guards against the bug where user_sim was
    excluded from base_servers (persistent only) and ask_user slipped through."""
    result = _expand_disabled_tools_for_sdk(
        bare_names=["ask_user"],
        server_names=["db_exec", "brain", "user_sim"],
    )
    assert "mcp__user_sim__ask_user" in result
    assert "mcp__db_exec__ask_user" in result
    assert "mcp__brain__ask_user" in result


# ── tasting run publish ────────────────────────────────────────────────────────

runner = CliRunner()


def _make_run_dir(base: Path, run_id: str = "run_abc123def456") -> Path:
    """Create a minimal run directory with report.json and a trace."""
    run_dir = base / run_id
    run_dir.mkdir(parents=True)
    report = {
        "schema_version": 1,
        "run_id": run_id,
        "timestamp": "2026-06-02T00:00:00+00:00",
        "benchmark": "bird-interact@1.0.0",
        "slice": "solar_panel",
        "tasks_requested": 2,
        "tasks_completed": 2,
        "tasks_errored": 0,
        "engine_declaration": {},
        "infra_state_hash": "aabbcc",
        "aggregate": {
            "benchmark_scores": {"exec_accuracy": 0.75},
            "tasting_scores": {},
        },
        "variance_declaration": {"exec_accuracy": "deterministic"},
        "artifacts": {"verdicts": str(run_dir / "verdicts.jsonl"), "traces": str(run_dir / "traces")},
    }
    (run_dir / "report.json").write_text(json.dumps(report))
    (run_dir / "verdicts.jsonl").write_text(json.dumps({"task_id": "t1"}) + "\n")
    traces_dir = run_dir / "traces"
    traces_dir.mkdir()
    (traces_dir / "t1.json").write_text(json.dumps({"task_id": "t1"}))
    return run_dir


def test_publish_copies_run(tmp_path):
    run_id = "run_abc123def456"
    runs_dir = tmp_path / "runs"
    published_dir = tmp_path / "published"
    _make_run_dir(runs_dir, run_id)

    with (
        patch("tasting.core.cli.RUNS_DIR", runs_dir),
        patch("tasting.core.cli.PUBLISHED_RUNS_DIR", published_dir),
    ):
        result = runner.invoke(app, ["run", "publish", run_id])

    assert result.exit_code == 0, result.output
    dst = published_dir / run_id
    assert (dst / "report.json").exists()
    assert (dst / "verdicts.jsonl").exists()
    assert (dst / "traces" / "t1.json").exists()
    assert (dst / "_published.json").exists()

    manifest = json.loads((dst / "_published.json").read_text())
    assert manifest["run_id"] == run_id
    assert manifest["benchmark"] == "bird-interact@1.0.0"
    assert manifest["no_traces"] is False


def test_publish_no_traces(tmp_path):
    run_id = "run_notrace123456"
    runs_dir = tmp_path / "runs"
    published_dir = tmp_path / "published"
    _make_run_dir(runs_dir, run_id)

    with (
        patch("tasting.core.cli.RUNS_DIR", runs_dir),
        patch("tasting.core.cli.PUBLISHED_RUNS_DIR", published_dir),
    ):
        result = runner.invoke(app, ["run", "publish", run_id, "--no-traces"])

    assert result.exit_code == 0, result.output
    dst = published_dir / run_id
    assert (dst / "report.json").exists()
    # traces dir must NOT be present
    assert not (dst / "traces").exists()
    manifest = json.loads((dst / "_published.json").read_text())
    assert manifest["no_traces"] is True


def test_publish_fails_if_run_not_found(tmp_path):
    runs_dir = tmp_path / "runs"
    published_dir = tmp_path / "published"
    runs_dir.mkdir(parents=True)

    with (
        patch("tasting.core.cli.RUNS_DIR", runs_dir),
        patch("tasting.core.cli.PUBLISHED_RUNS_DIR", published_dir),
    ):
        result = runner.invoke(app, ["run", "publish", "run_notexist"])

    assert result.exit_code != 0


def test_publish_fails_if_already_published_without_force(tmp_path):
    run_id = "run_dupcheck123456"
    runs_dir = tmp_path / "runs"
    published_dir = tmp_path / "published"
    _make_run_dir(runs_dir, run_id)

    with (
        patch("tasting.core.cli.RUNS_DIR", runs_dir),
        patch("tasting.core.cli.PUBLISHED_RUNS_DIR", published_dir),
    ):
        # First publish — should succeed
        result = runner.invoke(app, ["run", "publish", run_id])
        assert result.exit_code == 0, result.output

        # Second publish without --force — should fail
        result = runner.invoke(app, ["run", "publish", run_id])
        assert result.exit_code != 0
        assert "force" in result.output.lower() or "already published" in result.output.lower()


def test_publish_force_overwrites(tmp_path):
    run_id = "run_forcetest123456"
    runs_dir = tmp_path / "runs"
    published_dir = tmp_path / "published"
    _make_run_dir(runs_dir, run_id)

    with (
        patch("tasting.core.cli.RUNS_DIR", runs_dir),
        patch("tasting.core.cli.PUBLISHED_RUNS_DIR", published_dir),
    ):
        # First publish
        runner.invoke(app, ["run", "publish", run_id])
        # Corrupt the published copy
        dst = published_dir / run_id
        (dst / "report.json").write_text("{}")
        # Force overwrite
        result = runner.invoke(app, ["run", "publish", run_id, "--force"])
        assert result.exit_code == 0, result.output
        # report.json restored to original
        restored = json.loads((dst / "report.json").read_text())
        assert restored.get("benchmark") == "bird-interact@1.0.0"
