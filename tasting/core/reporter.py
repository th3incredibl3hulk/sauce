from __future__ import annotations

import json
import statistics
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from tasting.core.schemas import validate, format_errors


def _mean(values: list[float]) -> float:
    return statistics.mean(values) if values else 0.0


def _percentile(values: list[float], p: int) -> float:
    if not values:
        return 0.0
    sorted_v = sorted(values)
    idx = max(0, int(len(sorted_v) * p / 100) - 1)
    return sorted_v[idx]


def build_run_report(
    run_id: str,
    benchmark: str,
    slice_name: str,
    engine_decl: dict,
    infra_state_hash: str,
    verdicts: list[dict],
    traces: list[dict],
    run_dir: Path,
    disabled_tools: list[str] | None = None,
) -> dict:
    tasks_requested = len(verdicts)
    tasks_errored = sum(1 for v in verdicts if v.get("status") == "error")
    tasks_completed = tasks_requested - tasks_errored

    bench_score_keys: set[str] = set()
    for v in verdicts:
        bench_score_keys.update((v.get("benchmark_scores") or {}).keys())

    agg_bench: dict[str, float] = {}
    for key in bench_score_keys:
        vals = [
            v["benchmark_scores"][key]
            for v in verdicts
            if key in (v.get("benchmark_scores") or {})
        ]
        agg_bench[key] = _mean(vals)

    cost_values = [t.get("token_cost", {}).get("cost_usd", 0.0) for t in traces]
    latency_values = [
        call.get("latency_ms", 0)
        for t in traces
        for turn in t.get("turns", [])
        for call in turn.get("mcp_calls", [])
    ]

    agg_tasting: dict[str, float] = {
        "cost_usd_total": sum(cost_values),
        "cost_usd_per_task": _mean(cost_values),
        "latency_p50_ms": _percentile(latency_values, 50),
        "latency_p95_ms": _percentile(latency_values, 95),
        "latency_p99_ms": _percentile(latency_values, 99),
    }

    # Aggregate any extra tasting scores from verdicts (e.g. retrieval_recall@k,
    # retrieval_invocations). retrieval_invocations gets a companion
    # retrieval_pct_invoked (fraction of tasks with ≥ 1 call) which is the
    # primary trust gate: if this is ~0 across arms, a null accuracy delta
    # is uninterpretable.
    tasting_score_keys: set[str] = set()
    for v in verdicts:
        tasting_score_keys.update((v.get("tasting_scores") or {}).keys())
    tasting_score_keys -= {"cost_usd", "turn_count", "latency_ms"}
    for key in sorted(tasting_score_keys):
        vals = [
            v["tasting_scores"][key]
            for v in verdicts
            if key in (v.get("tasting_scores") or {})
            and isinstance(v["tasting_scores"][key], (int, float))
        ]
        if vals:
            agg_tasting[key] = _mean(vals)

    # Derived aggregate: fraction of tasks where retrieval was invoked ≥ once.
    inv_vals = [
        v["tasting_scores"]["retrieval_invocations"]
        for v in verdicts
        if isinstance((v.get("tasting_scores") or {}).get("retrieval_invocations"), (int, float))
    ]
    if inv_vals:
        agg_tasting["retrieval_pct_invoked"] = sum(1 for x in inv_vals if x > 0) / len(inv_vals)

    variance_decl: dict[str, str] = {}
    for v in verdicts:
        for metric, var in (v.get("variance") or {}).items():
            variance_decl[metric] = var

    # Extract runtime metadata from the first trace that carries pricing info
    runtime: dict[str, Any] = {}
    for trace in traces:
        tc = trace.get("token_cost") or {}
        if tc.get("model_id") and tc.get("model_id") != "unknown":
            runtime = {
                "model_id": tc["model_id"],
                "input_per_mtoken_usd": tc.get("input_per_mtoken_usd"),
                "output_per_mtoken_usd": tc.get("output_per_mtoken_usd"),
            }
            runtime = {k: v for k, v in runtime.items() if v is not None}
            break

    traces_dir = run_dir / "traces"
    traces_dir.mkdir(parents=True, exist_ok=True)
    verdicts_path = run_dir / "verdicts.jsonl"

    seen_task_ids: set[str] = set()
    for trace in traces:
        task_id = trace.get("task_id", "")
        if task_id in seen_task_ids:
            raise ValueError(
                f"Duplicate trace task_id {task_id!r}; "
                f"refusing to overwrite {traces_dir / task_id}.json"
            )
        seen_task_ids.add(task_id)
        errs = validate("trace", trace)
        if errs:
            raw_path = traces_dir / f"{task_id}.raw.json"
            raw_path.write_text(json.dumps(trace, indent=2))
            raise ValueError(
                f"Trace schema violation for {task_id} (raw saved to {raw_path}):\n"
                f"{format_errors(errs, raw_path)}"
            )
        trace_path = traces_dir / f"{task_id}.json"
        trace_path.write_text(json.dumps(trace, indent=2))

    with verdicts_path.open("w") as fout:
        for v in verdicts:
            fout.write(json.dumps(v) + "\n")

    report: dict[str, Any] = {
        "schema_version": 1,
        "run_id": run_id,
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "benchmark": benchmark,
        "slice": slice_name,
        "tasks_requested": tasks_requested,
        "tasks_completed": tasks_completed,
        "tasks_errored": tasks_errored,
        "engine_declaration": engine_decl,
        "infra_state_hash": infra_state_hash,
        "aggregate": {
            "benchmark_scores": agg_bench,
            "tasting_scores": agg_tasting,
        },
        "variance_declaration": variance_decl,
        "artifacts": {
            "verdicts": str(verdicts_path),
            "traces": str(traces_dir),
        },
    }
    if disabled_tools:
        runtime["disabled_tools"] = sorted(disabled_tools)
    if runtime:
        report["runtime"] = runtime

    errs = validate("run_report", report)
    if errs:
        raw_path = run_dir / "raw_report.json"
        raw_path.write_text(json.dumps(report, indent=2))
        import sys
        print(
            f"[warn] Run report schema violation — raw data preserved at {raw_path}",
            file=sys.stderr,
        )
        print(format_errors(errs, raw_path), file=sys.stderr)
        raise ValueError(f"Run report schema violation:\n{format_errors(errs, raw_path)}")

    report_path = run_dir / "report.json"
    report_path.write_text(json.dumps(report, indent=2))
    return report


def print_summary_table(report: dict) -> None:
    try:
        from rich.console import Console
        from rich.table import Table
        console = Console()
        t = Table(title=f"Run {report['run_id'][:12]}")
        t.add_column("Metric")
        t.add_column("Value", justify="right")
        t.add_column("Variance")
        vd = report.get("variance_declaration", {})
        for k, v in (report.get("aggregate", {}).get("benchmark_scores", {}) or {}).items():
            t.add_row(k, f"{v:.4f}", vd.get(k, ""))
        for k, v in (report.get("aggregate", {}).get("tasting_scores", {}) or {}).items():
            t.add_row(k, f"{v:.4f}" if isinstance(v, float) else str(v), vd.get(k, ""))
        console.print(t)
    except ImportError:
        # Plain fallback
        print(f"\n=== Run {report['run_id']} ===")
        for k, v in (report.get("aggregate", {}).get("benchmark_scores", {}) or {}).items():
            print(f"  {k}: {v:.4f}")
        for k, v in (report.get("aggregate", {}).get("tasting_scores", {}) or {}).items():
            print(f"  {k}: {v:.4f}" if isinstance(v, float) else f"  {k}: {v}")


def diff(report_a: dict, report_b: dict) -> str:
    lines = []
    def _header(r: dict) -> str:
        return f"{r.get('benchmark','')} / {r.get('slice','')} slice"

    lines.append(f"\nBenchmark:  {_header(report_a)}")
    lines.append(f"Infra hash: {report_a.get('infra_state_hash','')[:7]}...")
    lines.append(f"\n{'Metric':<30} {'det/sto':<8} {'run-a':>10} {'run-b':>10} {'delta':>10}")
    lines.append("─" * 70)

    vd_a = report_a.get("variance_declaration", {})
    all_metrics: set[str] = set()
    for r in (report_a, report_b):
        for section in ("benchmark_scores", "tasting_scores"):
            all_metrics.update((r.get("aggregate", {}).get(section) or {}).keys())

    for metric in sorted(all_metrics):
        va = None
        vb = None
        for r, store in ((report_a, "va"), (report_b, "vb")):
            for section in ("benchmark_scores", "tasting_scores"):
                val = (r.get("aggregate", {}).get(section) or {}).get(metric)
                if val is not None:
                    if store == "va":
                        va = val
                    else:
                        vb = val
        variance = vd_a.get(metric, "")
        prefix = f"[{variance[:3]}]" if variance else ""
        va_str = f"{va:.4f}" if isinstance(va, float) else str(va or "—")
        vb_str = f"{vb:.4f}" if isinstance(vb, float) else str(vb or "—")
        delta_str = ""
        if isinstance(va, (int, float)) and isinstance(vb, (int, float)):
            delta = vb - va
            arrow = "▲" if delta > 0 else ("▼" if delta < 0 else "")
            delta_str = f"{delta:+.4f} {arrow}"
        lines.append(f"{metric:<30} {prefix:<8} {va_str:>10} {vb_str:>10} {delta_str:>14}")

    return "\n".join(lines)
