import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from tasting.core.task import TastingTask


_TRACE = {
    "schema_version": 1,
    "task_id": "solar_panel_1",
    "benchmark": "b@1.0",
    "engine_declaration": {},
    "turns": [],
    "final_answer": "",
    "token_cost": {
        "model_id": "claude-opus-4-7",
        "input_tokens": 100,
        "output_tokens": 50,
        "cost_usd": 0.01,
    },
    "duration_ms": 500,
}
_TASK = TastingTask(
    "solar_panel_1",
    "q",
    {"selected_database": "solar_panel"},
    {
        "instance_id": "solar_panel_1",
        "selected_database": "solar_panel",
        "sol_sql": ["SELECT 1"],
        "test_cases": [],
        "preprocess_sql": [],
        "clean_up_sqls": [],
        "conditions": None,
    },
)


@pytest.fixture
def fake_pkg(tmp_path):
    pkg = tmp_path / "bird-interact@1.0.0"
    pkg.mkdir()
    # Write a dummy formatter
    (pkg / "formatter.py").write_text(
        "def format_submission(trace, task_metadata):\n"
        "    return {'instance_id': trace['task_id'], 'pred_sqls': [],"
        " 'selected_database': 'solar_panel', 'sol_sql': [], 'test_cases': [],"
        " 'preprocess_sql': [], 'clean_up_sqls': [], 'conditions': None}\n"
    )
    (pkg / "eval").mkdir()
    (pkg / "eval" / "pyproject.toml").write_text("[project]\nname='e'\nversion='1.0'\n")
    return pkg


def test_evaluator_formatter_called(fake_pkg, tmp_path):
    from tasting.core import evaluator
    run_dir = tmp_path / "run1"
    run_dir.mkdir()

    eval_output = {
        "per_task": {"solar_panel_1": {"status": "success", "error_msg": ""}},
        "aggregate": {"success_rate": 1.0},
    }

    with patch("tasting.core.evaluator.subprocess.run") as mock_run:
        mock_run.return_value = MagicMock(returncode=0, stdout="ok", stderr="")
        # Write eval_output.json as if evaluator produced it
        def side_effect(*args, **kwargs):
            out_path = None
            cmd_args = args[0]
            for i, a in enumerate(cmd_args):
                if a == "--output" and i + 1 < len(cmd_args):
                    out_path = cmd_args[i + 1]
                    break
            if out_path:
                Path(out_path).write_text(json.dumps(eval_output))
            return MagicMock(returncode=0, stdout="ok", stderr="")
        mock_run.side_effect = side_effect

        verdicts = evaluator.run_evaluator(fake_pkg, [_TRACE], [_TASK], run_dir)

    assert len(verdicts) == 1
    v = verdicts[0]
    assert v["status"] == "scored"
    assert v["benchmark_scores"]["exec_accuracy"] == 1.0


def test_empty_pred_sqls_warns_to_stderr(fake_pkg, tmp_path, capsys):
    """When all tasks produce no SQL, a [warn] must be emitted to stderr."""
    from tasting.core import evaluator
    run_dir = tmp_path / "run_empty"
    run_dir.mkdir()

    eval_output = {
        "per_task": {"solar_panel_1": {"status": "failed", "error_msg": "ex_base returned 0 but expected 1."}},
        "aggregate": {"success_rate": 0.0},
    }

    with patch("tasting.core.evaluator.subprocess.run") as mock_run:
        def side_effect(*args, **kwargs):
            cmd_args = args[0]
            for i, a in enumerate(cmd_args):
                if a == "--output" and i + 1 < len(cmd_args):
                    Path(cmd_args[i + 1]).write_text(json.dumps(eval_output))
                    break
            return MagicMock(returncode=0, stdout="", stderr="")
        mock_run.side_effect = side_effect

        evaluator.run_evaluator(fake_pkg, [_TRACE], [_TASK], run_dir)

    err = capsys.readouterr().err
    assert "[warn]" in err
    assert "no SQL" in err
    assert "solar_panel_1" in err


def test_evaluator_subprocess_crash(fake_pkg, tmp_path):
    from tasting.core import evaluator
    run_dir = tmp_path / "run2"
    run_dir.mkdir()

    with patch("tasting.core.evaluator.subprocess.run") as mock_run:
        mock_run.return_value = MagicMock(returncode=1, stdout="", stderr="crash\ndetail")
        verdicts = evaluator.run_evaluator(fake_pkg, [_TRACE], [_TASK], run_dir)

    assert len(verdicts) == 1
    assert verdicts[0]["status"] == "error"
    assert "crash" in (verdicts[0]["error_message"] or "")
