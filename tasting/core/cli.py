from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Annotated, List, Optional

import typer
import yaml

from tasting.core.constants import BENCHMARKS_DIR, PUBLISHED_RUNS_DIR, RUNS_DIR

# ── app ──────────────────────────────────────────────────────────────────────

app = typer.Typer(
    name="tasting",
    no_args_is_help=True,
    rich_markup_mode="rich",
    pretty_exceptions_enable=False,
    help="""[bold cyan]tasting[/bold cyan] — MCP-engine eval platform.

Specify, run, and compare benchmark evaluations against any MCP-compatible context engine.

[dim]Quick start:[/dim]
  [cyan]tasting benchmark setup bird-interact@1.0.0[/cyan]    Set up the BIRD-Interact benchmark
  [cyan]tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml --tasks 3[/cyan]
  [cyan]tasting run ls[/cyan]                                  See past runs
""",
)

run_app = typer.Typer(
    name="run",
    no_args_is_help=False,
    invoke_without_command=True,
    rich_markup_mode="rich",
    help="Run a benchmark or inspect past runs.",
)
benchmark_app = typer.Typer(
    name="benchmark",
    no_args_is_help=True,
    rich_markup_mode="rich",
    help="Manage benchmark packages: list, inspect, and set up.",
)
engine_app = typer.Typer(
    name="engine",
    no_args_is_help=True,
    rich_markup_mode="rich",
    help="Engine compliance validation.",
)
schema_app = typer.Typer(
    name="schema",
    no_args_is_help=True,
    rich_markup_mode="rich",
    help="Validate artifacts against V1 schemas.",
)

app.add_typer(run_app, name="run")
app.add_typer(benchmark_app, name="benchmark")
app.add_typer(engine_app, name="engine")
app.add_typer(schema_app, name="schema")


# ── tasting run ──────────────────────────────────────────────────────────────

@run_app.callback()
def run_callback(
    ctx: typer.Context,
    benchmark: Annotated[Optional[str], typer.Option("--benchmark", help="Benchmark name@version (e.g. bird-interact@1.0.0).")] = None,
    engine: Annotated[Optional[Path], typer.Option("--engine", help="Path to tasting.engine.yaml.")] = None,
    slice_name: Annotated[str, typer.Option("--slice", help="Slice name (default: all).")] = "all",
    tasks: Annotated[Optional[int], typer.Option("--tasks", help="Limit task count.")] = None,
    seed: Annotated[Optional[int], typer.Option("--seed", help="Random seed for task shuffle.")] = None,
    keep_infra: Annotated[bool, typer.Option("--keep-infra", help="Don't tear down infra after run.")] = False,
    paper_mode: Annotated[bool, typer.Option("--paper-mode", help="Use upstream prompts, 9-action surface, and paper action-cost budget. For leaderboard-comparable runs.")] = False,
    workers: Annotated[int, typer.Option("--workers", help="Parallel task workers (default 1). Safe only for single-database slices.")] = 1,
    runner: Annotated[Optional[str], typer.Option("--runner", help="Agent runner: claude-sdk (default) or anthropic-loop. Overrides engine.runtime.runner.")] = None,
    disable_tool: Annotated[Optional[List[str]], typer.Option("--disable-tool", help="Disable a vendor/benchmark tool by bare name (repeatable). E.g. --disable-tool get_schema. Keeps infra_state_hash stable.")] = None,
    system_prompt_path: Annotated[Optional[Path], typer.Option("--system-prompt", help="Override the benchmark's default system_prompt.txt with a custom file. Shared across all arms for controlled comparisons.")] = None,
    quiet: Annotated[bool, typer.Option("--quiet", help="Suppress the live progress UI (spinner/tally). Per-task lines and the final summary still print. Also honoured via TASTING_NO_PROGRESS=1; non-tty stdout auto-degrades.")] = False,
):
    """Run a benchmark end-to-end: validate → infra → agent loop → evaluate → report.

    [dim]Examples:[/dim]
      tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml
      tasting run --benchmark bird-interact@1.0.0 --engine engines/noop.engine.yaml --tasks 5
      tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml \\
        --slice solar_panel --tasks 3 --paper-mode
      tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml --workers 4
      tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml --runner anthropic-loop
      tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml \\
        --disable-tool get_schema --disable-tool get_column_meanings
      tasting run --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml \\
        --system-prompt benchmarks/bird-interact@1.0.0/system_prompt_neutral.txt
    """
    if ctx.invoked_subcommand is not None:
        return

    if benchmark is None or engine is None:
        typer.echo(ctx.get_help())
        raise typer.Exit(1)

    from tasting.core.orchestrator import cli_run
    raise SystemExit(cli_run(benchmark, engine, slice_name, tasks, seed, keep_infra, paper_mode, workers, runner, disabled_tools=disable_tool or None, system_prompt_override=system_prompt_path, quiet=quiet))


@run_app.command("diff")
def run_diff(
    run_id_a: Annotated[str, typer.Argument(help="First run ID.")],
    run_id_b: Annotated[str, typer.Argument(help="Second run ID.")],
):
    """Compare two runs — delta per metric with deterministic/stochastic labels.

    [dim]Examples:[/dim]
      tasting run diff run_abc123 run_def456
    """
    from tasting.core.orchestrator import cli_diff
    raise SystemExit(cli_diff(run_id_a, run_id_b))


@run_app.command("ls")
def run_ls(
    limit: Annotated[int, typer.Option("--limit", help="Runs per page (default: 20).")] = 20,
    page: Annotated[int, typer.Option("--page", help="Page number, 1-indexed (default: 1).")] = 1,
):
    """List recent runs sorted by most recent first.

    [dim]Examples:[/dim]
      tasting run ls
      tasting run ls --limit 5
      tasting run ls --page 2
      tasting run ls --limit 10 --page 3
    """
    if not RUNS_DIR.exists():
        typer.echo("No runs found.")
        raise typer.Exit(0)

    all_run_dirs = sorted(
        [d for d in RUNS_DIR.iterdir() if d.is_dir() and (d / "report.json").exists()],
        key=lambda d: (d / "report.json").stat().st_mtime,
        reverse=True,
    )
    total = len(all_run_dirs)

    if total == 0:
        typer.echo("No runs found.")
        raise typer.Exit(0)

    if page < 1:
        typer.echo("--page must be >= 1.", err=True)
        raise typer.Exit(1)

    offset = (page - 1) * limit
    run_dirs = all_run_dirs[offset : offset + limit]

    if not run_dirs:
        total_pages = max(1, (total + limit - 1) // limit)
        typer.echo(f"Page {page} is out of range — {total} runs across {total_pages} page(s).", err=True)
        raise typer.Exit(1)

    total_pages = max(1, (total + limit - 1) // limit)
    page_info = f"page {page}/{total_pages}, {total} total"

    try:
        from rich.console import Console
        from rich.table import Table
        console = Console()
        t = Table(title=f"Recent runs ({page_info})")
        t.add_column("Run ID")
        t.add_column("Timestamp")
        t.add_column("Benchmark")
        t.add_column("Slice")
        t.add_column("exec_accuracy", justify="right")
        t.add_column("Tasks ✓/✗", justify="right")
        for rd in run_dirs:
            r = json.loads((rd / "report.json").read_text())
            ea = r.get("aggregate", {}).get("benchmark_scores", {}).get("exec_accuracy")
            ea_str = f"{ea:.3f}" if ea is not None else "—"
            done = r.get("tasks_completed", 0)
            err = r.get("tasks_errored", 0)
            t.add_row(
                r.get("run_id", rd.name),
                r.get("timestamp", "")[:19],
                r.get("benchmark", ""),
                r.get("slice", ""),
                ea_str,
                f"{done}/{err}",
            )
        console.print(t)
        if total_pages > 1:
            hints = []
            if page > 1:
                hints.append(f"tasting run ls --page {page - 1}  ← prev")
            if page < total_pages:
                hints.append(f"tasting run ls --page {page + 1}  → next")
            console.print(f"[dim]{' │ '.join(hints)}[/dim]")
    except ImportError:
        header = f"{'Run ID':<20} {'Timestamp':<20} {'Benchmark':<25} {'Slice':<15} {'exec_acc':>8} {'✓/✗':>6}"
        print(f"[{page_info}]")
        print(header)
        print("─" * len(header))
        for rd in run_dirs:
            r = json.loads((rd / "report.json").read_text())
            ea = r.get("aggregate", {}).get("benchmark_scores", {}).get("exec_accuracy")
            ea_str = f"{ea:.3f}" if ea is not None else "—"
            done = r.get("tasks_completed", 0)
            err = r.get("tasks_errored", 0)
            print(
                f"{r.get('run_id', rd.name):<20} "
                f"{r.get('timestamp', '')[:19]:<20} "
                f"{r.get('benchmark', ''):<25} "
                f"{r.get('slice', ''):<15} "
                f"{ea_str:>8} "
                f"{done}/{err}"
            )


@run_app.command("show")
def run_show(
    run_id: Annotated[str, typer.Argument(help="Run ID to display.")],
):
    """Display the full summary for a completed run.

    [dim]Examples:[/dim]
      tasting run show run_abc123
    """
    report_path = RUNS_DIR / run_id / "report.json"
    if not report_path.exists():
        typer.echo(f"Run {run_id!r} not found at {report_path}", err=True)
        raise typer.Exit(1)
    report = json.loads(report_path.read_text())

    typer.echo(f"Run:       {report.get('run_id')}")
    typer.echo(f"Timestamp: {report.get('timestamp')}")
    typer.echo(f"Benchmark: {report.get('benchmark')} / {report.get('slice')} slice")
    typer.echo(f"Tasks:     {report.get('tasks_completed')} completed, {report.get('tasks_errored')} errored")
    if report.get("runtime"):
        rt = report["runtime"]
        typer.echo(f"Model:     {rt.get('model_id')}")
    typer.echo("")

    from tasting.core.reporter import print_summary_table
    print_summary_table(report)

    typer.echo(f"\nArtifacts: {RUNS_DIR / run_id}")


@run_app.command("publish")
def run_publish(
    run_id: Annotated[str, typer.Argument(help="Run ID to publish (e.g. run_abc123def456).")],
    force: Annotated[bool, typer.Option("--force", help="Overwrite an existing published copy.")] = False,
    no_traces: Annotated[bool, typer.Option("--no-traces", help="Skip the traces/ directory (large). Only report.json, verdicts.jsonl, etc. are copied.")] = False,
):
    """Copy a run from ~/.tasting/runs/ into tasting/published-runs/ for Git tracking.

    The destination is inside the sauce repo and is not gitignored, so you can
    commit and push specific runs to track history on GitHub.

    [dim]Examples:[/dim]
      tasting run publish run_abc123def456
      tasting run publish run_abc123def456 --no-traces
      tasting run publish run_abc123def456 --force
    """
    import shutil
    from datetime import datetime, timezone

    src = RUNS_DIR / run_id
    report_path = src / "report.json"
    if not report_path.exists():
        typer.echo(f"Run {run_id!r} not found at {report_path}", err=True)
        raise typer.Exit(1)

    report = json.loads(report_path.read_text())

    PUBLISHED_RUNS_DIR.mkdir(parents=True, exist_ok=True)
    dst = PUBLISHED_RUNS_DIR / run_id

    if dst.exists():
        if not force:
            typer.echo(
                f"Run {run_id!r} is already published at {dst}.\n"
                "Use --force to overwrite.",
                err=True,
            )
            raise typer.Exit(1)
        shutil.rmtree(dst)

    # Copy everything, optionally skipping traces/
    ignore_fn = shutil.ignore_patterns("traces") if no_traces else None
    shutil.copytree(src, dst, ignore=ignore_fn)

    # Write a lightweight provenance manifest
    manifest = {
        "run_id": run_id,
        "published_at": datetime.now(timezone.utc).isoformat(),
        "source": str(src),
        "benchmark": report.get("benchmark", ""),
        "slice": report.get("slice", ""),
        "no_traces": no_traces,
    }
    (dst / "_published.json").write_text(json.dumps(manifest, indent=2) + "\n")

    typer.echo(f"Published: {dst}")
    typer.echo(f"Benchmark: {manifest['benchmark']} / {manifest['slice']} slice")
    if no_traces:
        typer.echo("Traces: skipped (--no-traces)")
    typer.echo(f"\nTo commit:\n  git add tasting/published-runs/{run_id}\n  git commit -m 'publish run {run_id}'")


# ── tasting benchmark ─────────────────────────────────────────────────────────

def _venv_exists(name_at_version: str) -> bool:
    """Check if the eval venv for a benchmark package has been set up."""
    venv = BENCHMARKS_DIR / name_at_version / "eval" / ".venv"
    return venv.is_dir()


@benchmark_app.command("list")
def benchmark_list():
    """List all available benchmark packages with setup status.

    [dim]Examples:[/dim]
      tasting benchmark list
    """
    if not BENCHMARKS_DIR.exists():
        typer.echo("No benchmarks directory found.", err=True)
        raise typer.Exit(1)

    pkgs = sorted(
        [d for d in BENCHMARKS_DIR.iterdir() if d.is_dir() and (d / "benchmark.yaml").exists()],
        key=lambda d: d.name,
    )
    if not pkgs:
        typer.echo("No benchmark packages found.")
        raise typer.Exit(0)

    try:
        from rich.console import Console
        from rich.table import Table
        console = Console()
        t = Table(title="Benchmark packages")
        t.add_column("Package")
        t.add_column("Family")
        t.add_column("Description")
        t.add_column("Setup", justify="center")
        for pkg in pkgs:
            bm = yaml.safe_load((pkg / "benchmark.yaml").read_text())
            mark = "[green]✓[/green]" if _venv_exists(pkg.name) else "[dim]○[/dim]"
            t.add_row(pkg.name, bm.get("family", ""), bm.get("description", ""), mark)
        console.print(t)
    except ImportError:
        for pkg in pkgs:
            bm = yaml.safe_load((pkg / "benchmark.yaml").read_text())
            mark = "✓" if _venv_exists(pkg.name) else "○"
            print(f"{mark} {pkg.name:<35} {bm.get('family', ''):<20} {bm.get('description', '')}")

    typer.echo("\nRun [bold]tasting benchmark setup[/bold] to interactively install benchmarks, or [bold]tasting benchmark setup <name@version>[/bold] directly.")


@benchmark_app.command("info")
def benchmark_info(
    name_at_version: Annotated[str, typer.Argument(help="Benchmark name@version (e.g. bird-interact@1.0.0).")],
):
    """Show full details for a benchmark package.

    [dim]Examples:[/dim]
      tasting benchmark info bird-interact@1.0.0
    """
    pkg = BENCHMARKS_DIR / name_at_version
    if not pkg.is_dir():
        typer.echo(f"Benchmark package {name_at_version!r} not found at {pkg}", err=True)
        raise typer.Exit(1)

    bm = yaml.safe_load((pkg / "benchmark.yaml").read_text())

    typer.echo(f"Name:               {bm.get('name')}@{bm.get('version')}")
    typer.echo(f"Family:             {bm.get('family', '—')}")
    typer.echo(f"Description:        {bm.get('description', '—')}")
    typer.echo(f"Eval commit:        {bm.get('eval_commit', '—')}")
    typer.echo(f"Supported slices:   {', '.join(bm.get('supported_slices') or [])}")
    typer.echo(f"Required engine roles: {', '.join(bm.get('required_engine_roles') or [])}")

    provided = bm.get("provided_tools") or []
    if provided:
        typer.echo(f"Provided tools:")
        for tool in provided:
            extras = []
            if tool.get("task_data_path_env"):
                extras.append(f"per-task via {tool['task_data_path_env']}")
            if tool.get("env"):
                extras.append(f"env: {list(tool['env'].keys())}")
            extra_str = f"  ({', '.join(extras)})" if extras else ""
            typer.echo(f"  - {tool['id']}: {' '.join(tool['command'])}{extra_str}")

    bp = bm.get("budget_policy") or {}
    typer.echo(f"Budget policy:      max_turns={bp.get('max_turns', 20)}, max_cost_usd=${bp.get('max_cost_usd', 1.0)}")
    typer.echo(f"Setup status:       {'✓ ready' if _venv_exists(name_at_version) else '○ not set up — run: tasting benchmark setup ' + name_at_version}")


@benchmark_app.command("export-kb")
def benchmark_export_kb(
    name_at_version: Annotated[str, typer.Argument(help="Benchmark name@version (e.g. bird-interact@1.0.0).")],
    db: Annotated[str, typer.Option("--db", help="Database slice to export (e.g. solar_panel).")],
    out: Annotated[Path, typer.Option("--out", help="Output JSONL path.")],
):
    """Export the vendored knowledge base for a database so engine authors can ingest it.

    The exported JSONL uses the upstream BIRD-Interact integer IDs. Engine authors must
    preserve these IDs as the value reachable via knowledge_id_field so that retrieval_recall@k
    can be computed correctly.

    [dim]Examples:[/dim]
      tasting benchmark export-kb bird-interact@1.0.0 --db solar_panel --out solar_panel_kb.jsonl
    """
    pkg = BENCHMARKS_DIR / name_at_version
    if not pkg.is_dir():
        typer.echo(f"Benchmark package {name_at_version!r} not found at {pkg}", err=True)
        raise typer.Exit(1)

    kb_path = pkg / "data" / "kb" / db / f"{db}_kb.jsonl"
    if not kb_path.exists():
        typer.echo(f"KB file not found: {kb_path}", err=True)
        typer.echo(f"Available databases: {[d.name for d in (pkg / 'data' / 'kb').iterdir() if d.is_dir()]}", err=True)
        raise typer.Exit(1)

    import shutil
    shutil.copy2(kb_path, out)
    count = sum(1 for line in out.read_text().splitlines() if line.strip())
    typer.echo(f"Exported {count} knowledge entries to {out}")
    typer.echo(f"\nWhen ingesting into your context engine, preserve the 'id' field as the value")
    typer.echo(f"reachable via knowledge_id_field in your engine declaration.")


def _run_data_setup(pkg: Path) -> None:
    bm = yaml.safe_load((pkg / "benchmark.yaml").read_text())
    script_rel = (bm.get("data_setup") or {}).get("script")
    if not script_rel:
        typer.echo("  (no data_setup declared)")
        return
    script_path = pkg / script_rel
    r = subprocess.run([sys.executable, str(script_path)], cwd=str(pkg), text=True)
    if r.returncode != 0:
        typer.echo(f"  ✗ data setup failed (exit {r.returncode})", err=True)
        raise typer.Exit(1)


def _do_benchmark_setup(name_at_version: str, skip_data: bool) -> None:
    pkg = BENCHMARKS_DIR / name_at_version
    if not pkg.is_dir():
        typer.echo(f"Benchmark package {name_at_version!r} not found at {pkg}", err=True)
        raise typer.Exit(1)

    eval_dir = pkg / "eval"
    if not eval_dir.is_dir():
        typer.echo(f"No eval/ directory found in {pkg}", err=True)
        raise typer.Exit(1)

    typer.echo("Checking Docker...")
    r = subprocess.run(["docker", "--version"], capture_output=True, text=True)
    if r.returncode != 0:
        typer.echo("  ✗ Docker not found. Install Docker Desktop and retry.", err=True)
        raise typer.Exit(1)
    typer.echo(f"  ✓ {r.stdout.strip()}")

    typer.echo(f"Installing eval dependencies for {name_at_version}...")
    r = subprocess.run(
        ["uv", "sync", "--project", str(eval_dir)],
        text=True,
    )
    if r.returncode != 0:
        typer.echo(f"  ✗ uv sync failed (exit {r.returncode})", err=True)
        raise typer.Exit(1)

    typer.echo(f"  ✓ eval venv ready at {eval_dir / '.venv'}")

    if not skip_data:
        typer.echo(f"Setting up data for {name_at_version}...")
        _run_data_setup(pkg)

    typer.echo(f"\n✓ {name_at_version} is ready.")


@benchmark_app.command("setup")
def benchmark_setup(
    name_at_version: Annotated[Optional[str], typer.Argument(help="Benchmark name@version (e.g. bird-interact@1.0.0).")] = None,
    skip_data: Annotated[bool, typer.Option("--skip-data", help="Skip data setup step.")] = False,
):
    """Install the eval dependencies for a benchmark package (idempotent).

    Runs [bold]uv sync[/bold] inside the package's [dim]eval/[/dim] directory and checks that Docker is available.
    Without arguments on a TTY, shows an interactive selector for all available benchmarks.

    [dim]Examples:[/dim]
      tasting benchmark setup bird-interact@1.0.0
      tasting benchmark setup
    """
    if name_at_version is not None:
        _do_benchmark_setup(name_at_version, skip_data)
        return

    if not sys.stdin.isatty():
        typer.echo("benchmark name required in non-interactive mode", err=True)
        raise typer.Exit(1)

    pkgs = sorted(
        [d for d in BENCHMARKS_DIR.iterdir() if d.is_dir() and (d / "benchmark.yaml").exists()],
        key=lambda d: d.name,
    )
    if not pkgs:
        typer.echo("No benchmark packages found.")
        raise typer.Exit(0)

    pkg_bms = [(pkg, yaml.safe_load((pkg / "benchmark.yaml").read_text())) for pkg in pkgs]

    try:
        import questionary
        from questionary import Choice
        choices = [
            Choice(
                title=f"{pkg.name} — {bm.get('description', '')}",
                value=pkg.name,
                checked=not _venv_exists(pkg.name),
            )
            for pkg, bm in pkg_bms
        ]
        selected = questionary.checkbox("Select benchmarks to set up:", choices=choices).ask()
        if selected is None:
            raise typer.Abort()
    except ImportError:
        typer.echo("Available benchmarks:")
        for i, (pkg, bm) in enumerate(pkg_bms, 1):
            mark = "[green]✓[/green]" if _venv_exists(pkg.name) else "[dim]○[/dim]"
            typer.echo(f"  {i}. {mark} {pkg.name} — {bm.get('description', '')}")
        raw = typer.prompt("Enter numbers comma-separated or 'all'", default="all")
        if raw.strip().lower() == "all":
            selected = [pkg.name for pkg, _ in pkg_bms]
        else:
            indices = [int(x.strip()) - 1 for x in raw.split(",") if x.strip().isdigit()]
            selected = [pkg_bms[i][0].name for i in indices if 0 <= i < len(pkg_bms)]

    for sel in selected:
        _do_benchmark_setup(sel, skip_data)


# ── tasting engine ────────────────────────────────────────────────────────────

@engine_app.command("validate")
def engine_validate(
    benchmark: Annotated[str, typer.Option("--benchmark", help="Benchmark name@version.")],
    engine: Annotated[Path, typer.Option("--engine", help="Path to tasting.engine.yaml.")],
):
    """Validate engine compliance against a benchmark contract. No infra started.

    [dim]Examples:[/dim]
      tasting engine validate --benchmark bird-interact@1.0.0 --engine engines/brain.engine.yaml
    """
    from tasting.core.orchestrator import cli_engine_validate
    raise SystemExit(cli_engine_validate(benchmark, engine))


# ── tasting schema ────────────────────────────────────────────────────────────

@schema_app.command("validate")
def schema_validate(
    schema: Annotated[
        str,
        typer.Argument(
            help="Schema name (trace, verdict, run_report, engine_declaration, benchmark_package) or path to a .json schema file.",
        ),
    ],
    file: Annotated[
        Path,
        typer.Argument(
            exists=True,
            help="Path to the .json or .yaml artifact to validate.",
        ),
    ],
):
    """Validate an artifact against a V1 schema. Exits non-zero on failure.

    [dim]Examples:[/dim]
      tasting schema validate engine_declaration examples/tasting.engine.yaml
      tasting schema validate trace ~/.tasting/runs/run_abc123/traces/task_1.json
    """
    from tasting.core.schemas import format_errors, load_instance, validate

    try:
        instance, _fmt = load_instance(file)
    except Exception as exc:
        typer.echo(f"Error reading {file}: {exc}", err=True)
        raise typer.Exit(1)

    try:
        errors = validate(schema, instance)
    except KeyError as exc:
        typer.echo(str(exc), err=True)
        raise typer.Exit(1)

    if errors:
        typer.echo(f"FAIL: {file} does not validate against '{schema}':", err=True)
        typer.echo(format_errors(errors, file), err=True)
        raise typer.Exit(1)

    typer.echo(f"OK: {file} validates against '{schema}'")


# ── entry point ───────────────────────────────────────────────────────────────

def _load_dotenv() -> None:
    """Load .env from the current working directory (no external deps).

    Sets only vars that are not already in the environment so explicit
    shell exports always win.
    """
    dotenv = Path.cwd() / ".env"
    if not dotenv.exists():
        return
    for line in dotenv.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)', line)
        if not m:
            continue
        key, val = m.group(1), m.group(2).strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
            val = val[1:-1]
        if key not in os.environ:
            os.environ[key] = val


def main(argv: Optional[list[str]] = None) -> None:
    _load_dotenv()
    app(standalone_mode=True, args=argv)


if __name__ == "__main__":
    main()
