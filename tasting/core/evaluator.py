from __future__ import annotations

import importlib.util
import json
import subprocess
import sys
from pathlib import Path
from types import ModuleType

from tasting.core.schemas import validate, format_errors
from tasting.core.task import TastingTask

# Cache loaded formatter modules by benchmark package name to avoid re-executing
# the file across multiple run_evaluator calls in the same process.
_formatter_cache: dict[str, ModuleType] = {}


def _load_formatter(pkg: Path) -> ModuleType:
    key = str(pkg.resolve())
    if key not in _formatter_cache:
        formatter_path = pkg / "formatter.py"
        module_name = f"_tasting_formatter_{pkg.name}"
        spec = importlib.util.spec_from_file_location(module_name, formatter_path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _formatter_cache[key] = mod
    return _formatter_cache[key]


def run_evaluator(
    pkg: Path,
    traces: list[dict],
    tasks: list[TastingTask],
    run_dir: Path,
) -> list[dict]:
    """
    For each trace, call the package formatter to build a submission, then run
    the vendored evaluator. Returns a list of Verdict dicts.
    """
    formatter_mod = _load_formatter(pkg)
    task_by_id: dict[str, TastingTask] = {t.task_id: t for t in tasks}

    submission_path = run_dir / "submission.jsonl"
    # Tasks whose formatter failed — they get error verdicts without going through the evaluator.
    formatter_errors: dict[str, str] = {}
    empty_sql_task_ids: list[str] = []
    with submission_path.open("w") as fout:
        for trace in traces:
            task_id = trace.get("task_id", "")
            task = task_by_id.get(task_id)
            metadata = task.metadata if task else {}
            try:
                submission = formatter_mod.format_submission(trace, metadata)
            except Exception as exc:
                formatter_errors[task_id] = str(exc)
                # Write a minimal stub so the evaluator row count stays correct,
                # but mark this task for an error verdict below.
                submission = {
                    "instance_id": task_id,
                    "pred_sqls": [],
                    "selected_database": metadata.get("selected_database", ""),
                    "sol_sql": metadata.get("sol_sql", []),
                    "test_cases": metadata.get("test_cases", []),
                    "preprocess_sql": metadata.get("preprocess_sql", []),
                    "clean_up_sqls": metadata.get("clean_up_sqls", []),
                    "conditions": metadata.get("conditions"),
                }
            if not submission.get("pred_sqls"):
                empty_sql_task_ids.append(task_id)
            fout.write(json.dumps(submission) + "\n")

    if empty_sql_task_ids:
        pct = 100 * len(empty_sql_task_ids) // len(traces)
        ids_preview = ", ".join(empty_sql_task_ids[:5])
        if len(empty_sql_task_ids) > 5:
            ids_preview += f" … (+{len(empty_sql_task_ids) - 5} more)"
        print(
            f"[warn] {len(empty_sql_task_ids)}/{len(traces)} task(s) produced no SQL ({pct}%). "
            f"The agent may have asked a clarification question instead of calling execute_sql/submit_sql "
            f"(e.g. ask_user disabled but system prompt requires it before writing SQL). "
            f"Tasks: {ids_preview}",
            file=sys.stderr,
        )

    eval_output_path = run_dir / "eval_output.json"
    eval_log_path = run_dir / "eval.log"
    eval_dir = pkg / "eval"

    try:
        result = subprocess.run(
            [
                "uv", "run", "--project", str(eval_dir),
                "python", "-m", "eval",
                "--submission", str(submission_path),
                "--output", str(eval_output_path),
            ],
            capture_output=True,
            text=True,
            cwd=str(pkg),
            timeout=1800,
        )
    except FileNotFoundError:
        msg = (
            "uv not found on PATH. "
            f"Run: tasting benchmark setup {pkg.name}"
        )
        return [_error_verdict(t.get("task_id", ""), pkg.name, run_dir.name, msg) for t in traces]
    except subprocess.TimeoutExpired:
        msg = "Evaluator subprocess timed out after 1800s"
        return [_error_verdict(t.get("task_id", ""), pkg.name, run_dir.name, msg) for t in traces]

    eval_log_path.write_text(result.stdout + "\n---STDERR---\n" + result.stderr)

    run_id = run_dir.name
    bm_name = pkg.name

    if result.returncode != 0 or not eval_output_path.exists():
        stderr_tail = "\n".join(result.stderr.splitlines()[-40:])
        return [_error_verdict(t.get("task_id", ""), bm_name, run_id, stderr_tail) for t in traces]

    eval_output = json.loads(eval_output_path.read_text())
    per_task = eval_output.get("per_task", {})

    verdicts = []
    for trace in traces:
        task_id = trace.get("task_id", "")

        if task_id in formatter_errors:
            verdict = _error_verdict(task_id, bm_name, run_id, f"formatter error: {formatter_errors[task_id]}")
            verdicts.append(verdict)
            continue

        task_result = per_task.get(task_id, {})
        status_str = task_result.get("status", "")

        if status_str == "success":
            verdict = {
                "schema_version": 1,
                "task_id": task_id,
                "benchmark": bm_name,
                "run_id": run_id,
                "status": "scored",
                "benchmark_scores": {"exec_accuracy": 1.0},
                "tasting_scores": {},
                "variance": {"exec_accuracy": "deterministic"},
            }
        elif status_str == "failed":
            verdict = {
                "schema_version": 1,
                "task_id": task_id,
                "benchmark": bm_name,
                "run_id": run_id,
                "status": "scored",
                "benchmark_scores": {"exec_accuracy": 0.0},
                "tasting_scores": {},
                "variance": {"exec_accuracy": "deterministic"},
            }
        elif not status_str:
            # task_id not found in evaluator output — treat as 0.0 not error,
            # so it doesn't deflate the scored task count.
            verdict = {
                "schema_version": 1,
                "task_id": task_id,
                "benchmark": bm_name,
                "run_id": run_id,
                "status": "scored",
                "benchmark_scores": {"exec_accuracy": 0.0},
                "tasting_scores": {},
                "variance": {"exec_accuracy": "deterministic"},
            }
        else:
            error_msg = task_result.get("error_msg") or f"evaluator returned status={status_str!r}"
            verdict = _error_verdict(task_id, bm_name, run_id, error_msg)

        errs = validate("verdict", verdict)
        if errs:
            raise ValueError(f"Verdict schema violation for {task_id}:\n{format_errors(errs)}")
        verdicts.append(verdict)

    return verdicts


def _error_verdict(task_id: str, benchmark: str, run_id: str, error_message: str) -> dict:
    verdict = {
        "schema_version": 1,
        "task_id": task_id,
        "benchmark": benchmark,
        "run_id": run_id,
        "status": "error",
        "error_message": error_message,
        "benchmark_scores": {},
        "tasting_scores": {},
        "variance": {},
    }
    errs = validate("verdict", verdict)
    if errs:
        raise ValueError(f"Verdict schema violation:\n{format_errors(errs)}")
    return verdict
