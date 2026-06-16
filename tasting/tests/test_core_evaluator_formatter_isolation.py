"""Test that a single formatter failure doesn't poison verdicts for other tasks."""
import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from tasting.core.task import TastingTask


def _make_trace(task_id: str) -> dict:
    return {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": "b@1.0",
        "engine_declaration": {},
        "turns": [],
        "final_answer": "",
        "token_cost": {"model_id": "m", "input_tokens": 0, "output_tokens": 0, "cost_usd": 0.0},
        "duration_ms": 100,
    }


def _make_task(task_id: str) -> TastingTask:
    return TastingTask(
        task_id,
        "q",
        {"selected_database": "solar_panel"},
        {
            "instance_id": task_id,
            "selected_database": "solar_panel",
            "sol_sql": ["SELECT 1"],
            "test_cases": [],
            "preprocess_sql": [],
            "clean_up_sqls": [],
            "conditions": None,
        },
    )


@pytest.fixture
def fake_pkg_with_bad_formatter(tmp_path):
    pkg = tmp_path / "bird-interact@1.0.0"
    pkg.mkdir()
    # formatter raises on task_id == "bad_task"
    (pkg / "formatter.py").write_text(
        "def format_submission(trace, task_metadata):\n"
        "    if trace['task_id'] == 'bad_task':\n"
        "        raise ValueError('formatter exploded')\n"
        "    return {\n"
        "        'instance_id': trace['task_id'],\n"
        "        'pred_sqls': ['SELECT 1'],\n"
        "        'selected_database': 'solar_panel',\n"
        "        'sol_sql': [],\n"
        "        'test_cases': [],\n"
        "        'preprocess_sql': [],\n"
        "        'clean_up_sqls': [],\n"
        "        'conditions': None,\n"
        "    }\n"
    )
    (pkg / "eval").mkdir()
    (pkg / "eval" / "pyproject.toml").write_text("[project]\nname='e'\nversion='1.0'\n")
    return pkg


def test_one_bad_formatter_does_not_poison_others(fake_pkg_with_bad_formatter, tmp_path):
    from tasting.core import evaluator
    # Clear the module cache so the new formatter is loaded fresh.
    evaluator._formatter_cache.clear()

    pkg = fake_pkg_with_bad_formatter
    run_dir = tmp_path / "run1"
    run_dir.mkdir()

    traces = [_make_trace("good_task"), _make_trace("bad_task")]
    tasks = [_make_task("good_task"), _make_task("bad_task")]

    eval_output = {
        "per_task": {
            "good_task": {"status": "success", "error_msg": ""},
        },
        "aggregate": {"success_rate": 1.0},
    }

    def side_effect(*args, **kwargs):
        cmd_args = args[0]
        out_path = None
        for i, a in enumerate(cmd_args):
            if a == "--output" and i + 1 < len(cmd_args):
                out_path = cmd_args[i + 1]
                break
        if out_path:
            Path(out_path).write_text(json.dumps(eval_output))
        return MagicMock(returncode=0, stdout="ok", stderr="")

    with patch("tasting.core.evaluator.subprocess.run", side_effect=side_effect):
        verdicts = evaluator.run_evaluator(pkg, traces, tasks, run_dir)

    assert len(verdicts) == 2

    good = next(v for v in verdicts if v["task_id"] == "good_task")
    bad = next(v for v in verdicts if v["task_id"] == "bad_task")

    assert good["status"] == "scored"
    assert good["benchmark_scores"]["exec_accuracy"] == 1.0

    assert bad["status"] == "error"
    assert "formatter exploded" in (bad["error_message"] or "")
