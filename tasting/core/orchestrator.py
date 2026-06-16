from __future__ import annotations

import concurrent.futures
import json
import os
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

import anthropic
import yaml

from tasting.core.constants import RUNS_DIR
from tasting.core.placeholders import resolve as _placeholder_resolve
from tasting.core.contract import is_noop_engine, validate_engine_against_contract
from tasting.core.engines.mcp_http import MCPHttpEngine
from tasting.core.engines.mcp_stdio import MCPStdioEngine
from tasting.core.evaluator import run_evaluator
from tasting.core.infra import bring_up, infra_state_hash, tear_down
from tasting.core.multi_client import MultiMCPClient
from tasting.core.package import find_package, load_benchmark_yaml, load_contract, load_slices, load_tasks
from tasting.core.progress import ProgressTracker, make_tracker
from tasting.core.reporter import build_run_report, print_summary_table
from tasting.core.runner import BudgetPolicy, run_task
from tasting.core.runner_claude import run_task_claude
from tasting.core.tasting_evaluators import cost_and_turns, retrieval_invocations, retrieval_recall_at_k

_VALID_RUNNERS = frozenset({"claude-sdk", "anthropic-loop"})


def _expand_disabled_tools_for_sdk(bare_names: list[str], server_names: list[str]) -> list[str]:
    """Expand bare tool names to SDK-namespaced ``mcp__<server>__<tool>`` forms.

    The Claude Code SDK namespaces every MCP tool as ``mcp__<server_id>__<tool_name>``.
    Since the harness does not statically know which sidecar owns a given tool, we
    expand each bare disabled name across ALL known server names.  Non-existent
    combinations are harmless — the SDK simply never matches them.

    Parameters
    ----------
    bare_names:
        Bare tool names to disable, e.g. ``["get_schema", "get_column_meanings"]``.
    server_names:
        All known MCP server IDs for this run (sidecar ids + engine server name).

    Returns
    -------
    list of fully-namespaced tool names suitable for ``ClaudeAgentOptions.disallowed_tools``.
    """
    expanded: list[str] = []
    for name in bare_names:
        for server in server_names:
            expanded.append(f"mcp__{server}__{name}")
    return expanded


def _load_engine_decl(engine_path: Path) -> dict:
    return yaml.safe_load(engine_path.read_text())


def _resolve_env(s: str) -> str:
    """Resolve ${ENV_VAR} placeholders. Delegates to core.placeholders.resolve."""
    return _placeholder_resolve(s, {})


def _warm_http_mcp_servers(mcp_servers: dict) -> None:
    """Call tools/list on each HTTP MCP server to warm it before the first task.

    The Claude Code CLI initializes MCP connections asynchronously. On a cold
    server the tools/list round-trip can take ~400ms; if the LLM generates a
    tool call before that completes the CLI returns "No such tool available".
    A single preflight call brings the server to a warm state (~90ms) so all
    subsequent CLI tool-discovery handshakes finish before the first LLM turn.
    """
    for server_name, config in mcp_servers.items():
        if not isinstance(config, dict) or config.get("type") != "http":
            continue
        url = config.get("url", "")
        if not url:
            continue
        headers = {k: str(v) for k, v in (config.get("headers") or {}).items()}
        payload = json.dumps(
            {"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}}
        ).encode()
        req = urllib.request.Request(
            url, data=payload,
            headers={"Content-Type": "application/json", **headers},
        )
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                resp.read(8192)  # consume enough to let the server finish
        except Exception as exc:
            print(
                f"[warn] preflight tools/list for MCP server '{server_name}' failed: {exc}",
                file=sys.stderr,
            )


def _make_primary_client(engine_decl: dict):
    """Create the primary MCP client from the engine declaration (no sidecars)."""
    eng = engine_decl.get("engine", {})
    url = _resolve_env(eng.get("mcp_server_url", ""))

    raw_headers = eng.get("mcp_headers") or {}
    headers = {k: _resolve_env(str(v)) for k, v in raw_headers.items()}

    raw_auth = eng.get("mcp_auth") or {}
    mcp_auth = {k: _resolve_env(str(v)) for k, v in raw_auth.items()} if raw_auth else {}

    if url.startswith("http"):
        mcp_cfg = {"transport": "http", "url": url, "headers": headers, "auth": mcp_auth}
        return MCPHttpEngine(mcp_cfg, {})
    else:
        mcp_cfg = {"transport": "stdio", "command": url.split()}
        return MCPStdioEngine(mcp_cfg, {})


def _make_persistent_sidecars(bm_yaml: dict, pkg: Path, include_optional: bool = False) -> list:
    """Create persistent sidecar clients from benchmark provided_tools (no task_data_path_env)."""
    clients = []
    for tool in bm_yaml.get("provided_tools") or []:
        if tool.get("task_data_path_env"):
            continue
        if tool.get("optional") and not include_optional:
            continue
        sc_env = {k: _resolve_env(str(v)) for k, v in (tool.get("env") or {}).items()}
        mcp_cfg = {"transport": "stdio", "command": tool["command"], "env": sc_env}
        clients.append(MCPStdioEngine(mcp_cfg, {}, cwd=pkg))
    return clients


def _make_per_task_sidecars(bm_yaml: dict, pkg: Path, task_file_path: Path) -> list:
    """Create per-task sidecar clients from benchmark provided_tools (with task_data_path_env)."""
    clients = []
    for tool in bm_yaml.get("provided_tools") or []:
        env_var = tool.get("task_data_path_env")
        if not env_var:
            continue
        sc_env = {k: _resolve_env(str(v)) for k, v in (tool.get("env") or {}).items()}
        sc_env[env_var] = str(task_file_path)
        mcp_cfg = {"transport": "stdio", "command": tool["command"], "env": sc_env}
        clients.append(MCPStdioEngine(mcp_cfg, {}, cwd=pkg))
    return clients


def _has_per_task_sidecars(bm_yaml: dict) -> bool:
    return any(t.get("task_data_path_env") for t in (bm_yaml.get("provided_tools") or []))


# ---------------------------------------------------------------------------
# SDK runner: build mcp_servers config dicts (replaces in-process clients)
# ---------------------------------------------------------------------------

def _engine_server_entry_sdk(engine_decl: dict) -> dict | None:
    """Build SDK mcp_servers entry for the engine. Returns None for noop/empty URL.

    HTTP engine  → {"type":"http", "url":..., "headers":{...}}
    Stdio engine → {"command":..., "args":[...], "env":{...}}
    """
    eng = engine_decl.get("engine", {})
    url = _resolve_env(eng.get("mcp_server_url", ""))
    if not url:
        return None

    # Sanitise the engine name into a valid server-name key
    server_name = (eng.get("name") or "engine").replace(" ", "_").lower()

    if url.startswith("http"):
        raw_headers = eng.get("mcp_headers") or {}
        headers: dict[str, str] = {k: _resolve_env(str(v)) for k, v in raw_headers.items()}
        raw_auth = eng.get("mcp_auth") or {}
        if raw_auth.get("kind") == "bearer" and raw_auth.get("token"):
            headers["Authorization"] = f"Bearer {_resolve_env(str(raw_auth['token']))}"
        entry: dict = {"type": "http", "url": url}
        if headers:
            entry["headers"] = headers
        return {server_name: entry}

    # Stdio (mcp_server_url used as a space-separated command — atypical but supported)
    cmd = url.split()
    stdio_entry: dict = {"command": cmd[0]}
    if cmd[1:]:
        stdio_entry["args"] = cmd[1:]
    stdio_entry["env"] = dict(os.environ)
    return {server_name: stdio_entry}


def _sidecar_server_entries_sdk(
    bm_yaml: dict, pkg: Path, include_optional: bool = False
) -> dict:
    """Build persistent sidecar entries for SDK mcp_servers (no task_data_path_env).

    Returns ``{tool_id: McpStdioServerConfig}`` for each matching provided_tool.
    Command paths are kept as-is; relative paths resolve correctly because
    ClaudeAgentOptions.cwd is set to ``pkg`` when calling run_task_claude.
    """
    entries: dict = {}
    for tool in bm_yaml.get("provided_tools") or []:
        if tool.get("task_data_path_env"):
            continue
        if tool.get("optional") and not include_optional:
            continue
        sc_env = {k: _resolve_env(str(v)) for k, v in (tool.get("env") or {}).items()}
        cmd = list(tool["command"])
        entry: dict = {
            "command": cmd[0],
            "env": {**os.environ, **sc_env},
        }
        if cmd[1:]:
            entry["args"] = cmd[1:]
        entries[tool["id"]] = entry
    return entries


def _per_task_server_entries_sdk(
    bm_yaml: dict, pkg: Path, task_file_path: Path
) -> dict:
    """Build per-task sidecar entries for SDK mcp_servers (with task_data_path_env)."""
    entries: dict = {}
    for tool in bm_yaml.get("provided_tools") or []:
        env_var = tool.get("task_data_path_env")
        if not env_var:
            continue
        sc_env = {k: _resolve_env(str(v)) for k, v in (tool.get("env") or {}).items()}
        sc_env[env_var] = str(task_file_path)
        cmd = list(tool["command"])
        entry: dict = {
            "command": cmd[0],
            "env": {**os.environ, **sc_env},
        }
        if cmd[1:]:
            entry["args"] = cmd[1:]
        entries[tool["id"]] = entry
    return entries


def _load_system_prompt(
    pkg: Path,
    paper_mode: bool = False,
    override_path: Path | None = None,
) -> str | None:
    """Load the system prompt for a run.

    Priority:
    1. override_path (from --system-prompt flag) — used for controlled cross-arm comparisons.
    2. paper_mode → system_prompt_paper.txt (upstream vendor prompt).
    3. Default → system_prompt.txt.
    Returns None if no file exists.
    """
    if override_path is not None:
        if not override_path.exists():
            raise FileNotFoundError(
                f"--system-prompt file not found: {override_path}"
            )
        return override_path.read_text()
    if paper_mode:
        sp_path = pkg / "system_prompt_paper.txt"
        if sp_path.exists():
            return sp_path.read_text()
    sp_path = pkg / "system_prompt.txt"
    if sp_path.exists():
        return sp_path.read_text()
    return None


def _paper_budget(bm_yaml: dict, task_metadata: dict) -> int:
    """Compute paper-mode action-cost budget: B = B_base + 2*m_amb + 2*lambda_pat.

    lambda_pat is the number of external_knowledge entries for this specific task,
    per the paper's Universal Cost Scheme. Falls back to the yaml constant only when
    the task has no external_knowledge field.
    """
    bp = bm_yaml.get("budget_policy") or {}
    B_base = bp.get("paper_mode_B_base", 6)
    yaml_lambda = bp.get("paper_mode_lambda_pat", 6)
    m_amb = task_metadata.get("num_ambiguities", 0) or 0
    lambda_pat = len(task_metadata.get("external_knowledge") or []) or yaml_lambda
    return B_base + 2 * m_amb + 2 * lambda_pat


def _run_one_task(
    i: int,
    task,
    base_client,
    base_budget: BudgetPolicy,
    bm_yaml: dict,
    pkg: Path,
    tmp_dir: Path | None,
    run_id: str,
    benchmark: str,
    engine_decl: dict,
    system_prompt: str | None,
    anthropic_client,
    total: int,
    paper_mode: bool,
    runner: str = "claude-sdk",
    base_servers: dict | None = None,
    disabled_tools: list[str] | None = None,
    sdk_disallowed_tools: list[str] | None = None,
    tracker: ProgressTracker | None = None,
) -> tuple:
    """Execute one task. Returns ("ok", i, task, trace) or ("err", i, task, error_verdict)."""
    task_budget = base_budget
    if paper_mode:
        action_budget = _paper_budget(bm_yaml, task.metadata)
        task_budget = BudgetPolicy(max_turns=action_budget, max_cost_usd=base_budget.max_cost_usd)

    if tracker is not None:
        tracker.task_start(i, task.task_id)

    t0 = time.monotonic()
    try:
        if runner == "claude-sdk":
            # SDK path: build per-task server config, then call run_task_claude.
            # No in-process MCP clients; SDK launches and reaps server processes per query.
            task_servers = dict(base_servers or {})
            if tmp_dir is not None:
                task_data_file = tmp_dir / f"task_{i}_{task.task_id}.json"
                task_data_file.write_text(json.dumps(task.metadata))
                per_task = _per_task_server_entries_sdk(bm_yaml, pkg, task_data_file)
                task_servers.update(per_task)

            trace = run_task_claude(
                task, engine_decl, task_servers, task_budget, run_id, benchmark,
                system_prompt=system_prompt,
                cwd=str(pkg),
                disallowed_tools=sdk_disallowed_tools or [],
            )
        else:
            # anthropic-loop path: existing in-process MCP client logic (unchanged).
            per_task_sidecars = []
            composite = base_client
            if tmp_dir is not None:
                task_data_file = tmp_dir / f"task_{i}_{task.task_id}.json"
                task_data_file.write_text(json.dumps(task.metadata))
                per_task_sidecars = _make_per_task_sidecars(bm_yaml, pkg, task_data_file)
                if per_task_sidecars:
                    composite = MultiMCPClient(
                        base_client, per_task_sidecars,
                        disabled_tools=set(disabled_tools) if disabled_tools else None,
                    )
            try:
                trace = run_task(
                    task, engine_decl, composite, task_budget, run_id, benchmark,
                    system_prompt=system_prompt,
                    anthropic_client=anthropic_client,
                )
            finally:
                for sc in per_task_sidecars:
                    try:
                        sc.close()
                    except Exception as e:
                        print(f"[warn] sidecar close failed: {e}", file=sys.stderr)

        dt = time.monotonic() - t0
        turns = len(trace.get("turns", []))
        cost = trace.get("token_cost", {}).get("cost_usd", 0.0)
        if tracker is not None:
            tracker.task_done(i, task.task_id, turns=turns, cost_usd=cost, seconds=dt)
        else:
            print(f"[{i}/{total}] {task.task_id} ✓ ({dt:.1f}s, {turns} turns, ${cost:.3f})")
        return ("ok", i, task, trace)
    except Exception as exc:
        dt = time.monotonic() - t0
        if tracker is not None:
            tracker.task_done(i, task.task_id, turns=0, cost_usd=0.0, seconds=dt, errored=True)
            tracker._emit(f"[{i}/{total}] {task.task_id} error: {exc}")
        else:
            print(f"[{i}/{total}] {task.task_id} ✗ ({exc})")
        error_verdict = {
            "schema_version": 1,
            "task_id": task.task_id,
            "benchmark": pkg.name,
            "run_id": run_id,
            "status": "error",
            "error_message": str(exc),
            "benchmark_scores": {},
            "tasting_scores": {},
            "variance": {},
        }
        return ("err", i, task, error_verdict)


def _error_trace(task, engine_decl: dict, benchmark: str, run_id: str, error: str) -> dict:
    return {
        "schema_version": 1,
        "task_id": task.task_id,
        "benchmark": benchmark,
        "engine_declaration": engine_decl,
        "turns": [],
        "final_answer": "",
        "token_cost": {"model_id": "unknown", "input_tokens": 0, "output_tokens": 0, "cost_usd": 0.0},
        "duration_ms": 0,
        "_task_error": error,
    }


def cli_run(
    benchmark: str,
    engine_path: Path,
    slice_name: str = "all",
    tasks_limit: int | None = None,
    seed: int | None = None,
    keep_infra: bool = False,
    paper_mode: bool = False,
    workers: int = 1,
    runner: str | None = None,
    disabled_tools: list[str] | None = None,
    system_prompt_override: Path | None = None,
    quiet: bool = False,
) -> int:
    """Main run lifecycle. Returns exit code.

    Parameters
    ----------
    runner:
        "claude-sdk" (default) or "anthropic-loop". Resolved from:
        1. This argument (CLI --runner flag)
        2. engine.runtime.runner in tasting.engine.yaml
        3. Default: "claude-sdk"
    quiet:
        Suppress the live progress UI (spinner/tally). Per-task completion
        lines and the final summary are still printed plainly. Also honoured
        via the TASTING_NO_PROGRESS env var. Non-tty stdout auto-degrades to
        plain output regardless of this flag.
    """
    pkg = find_package(benchmark)
    engine_decl = _load_engine_decl(engine_path)
    contract = load_contract(pkg)
    failures = validate_engine_against_contract(engine_decl, contract)
    if failures:
        print(f"Error: engine compliance check failed for {benchmark}", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)
        print(f"\nFix: add the missing role declarations to {engine_path}", file=sys.stderr)
        return 1

    # Resolve runner: CLI flag > engine.runtime.runner > default "claude-sdk"
    engine_cfg = engine_decl.get("engine", {})
    yaml_runner = (engine_cfg.get("runtime") or {}).get("runner")
    active_runner = runner or yaml_runner or "claude-sdk"
    if active_runner not in _VALID_RUNNERS:
        print(
            f"Error: unknown runner {active_runner!r}. "
            f"Valid values: {sorted(_VALID_RUNNERS)}",
            file=sys.stderr,
        )
        return 1

    # Fail-fast for SDK runner: check import BEFORE bring_up to avoid
    # starting Docker containers only to fail per-task.
    if active_runner == "claude-sdk":
        try:
            import claude_agent_sdk  # noqa: F401
        except ImportError:
            print(
                "Error: claude-agent-sdk not installed. "
                "Run: uv pip install 'tasting[agent-sdk]'\n"
                "Or use the fallback runner: tasting run ... --runner anthropic-loop",
                file=sys.stderr,
            )
            return 1

    noop = is_noop_engine(engine_decl)
    bm_yaml = load_benchmark_yaml(pkg)
    budget = BudgetPolicy(
        max_turns=bm_yaml.get("budget_policy", {}).get("max_turns", 20),
        max_cost_usd=bm_yaml.get("budget_policy", {}).get("max_cost_usd", 1.0),
    )
    system_prompt = _load_system_prompt(pkg, paper_mode=paper_mode, override_path=system_prompt_override)

    # Inject TASTING_DB_NAME from the slice's filter.selected_database so the
    # db_exec sidecar connects to the right database without requiring a manual export.
    slices_cfg = load_slices(pkg)
    slice_info = (slices_cfg.get("slices") or {}).get(slice_name)
    if slice_info and (slice_info.get("filter") or {}).get("selected_database"):
        slice_db = slice_info["filter"]["selected_database"]
        if "TASTING_DB_NAME" not in os.environ:
            os.environ["TASTING_DB_NAME"] = slice_db

    tasks = load_tasks(pkg, slice_name, limit=tasks_limit, seed=seed)
    if not tasks:
        print(
            f"Error: no tasks found for slice {slice_name!r} in {benchmark}. "
            "Check --slice and slices.yaml.",
            file=sys.stderr,
        )
        return 1

    total = len(tasks)

    runner_label = f"[{active_runner}]"
    if paper_mode:
        print(f"Starting run for {benchmark} / {slice_name} [paper-mode] {runner_label}")
    elif noop:
        print(f"Starting run for {benchmark} / {slice_name} [noop baseline] {runner_label}")
    else:
        print(f"Starting run for {benchmark} / {slice_name} {runner_label}")

    run_id = f"run_{uuid.uuid4().hex[:12]}"
    run_dir = RUNS_DIR / run_id
    run_dir.mkdir(parents=True, exist_ok=True)

    try:
        bring_up(pkg)
    except Exception as exc:
        # Write a stub report so the failure is on disk and diagnosable.
        stub = {"run_id": run_id, "benchmark": benchmark, "slice": slice_name, "status": "infra_failed", "error": str(exc)}
        (run_dir / "report.json").write_text(json.dumps(stub, indent=2))
        print(f"Error: infra bring-up failed: {exc}", file=sys.stderr)
        return 1

    istate_hash = infra_state_hash(pkg)

    has_per_task = _has_per_task_sidecars(bm_yaml)
    tmp_dir: Path | None = None
    if has_per_task:
        tmp_dir = Path(tempfile.mkdtemp(prefix="tasting_v1_"))

    # ---------- SDK runner path ----------
    if active_runner == "claude-sdk":
        include_optional = noop or paper_mode
        if noop:
            base_servers = _sidecar_server_entries_sdk(bm_yaml, pkg, include_optional=True)
            if not base_servers:
                print("Error: noop engine requires at least one benchmark sidecar (kb_oracle).", file=sys.stderr)
                if not keep_infra:
                    tear_down(pkg)
                return 1
        else:
            engine_entry = _engine_server_entry_sdk(engine_decl)
            persistent = _sidecar_server_entries_sdk(bm_yaml, pkg, include_optional=include_optional)
            base_servers = {**(engine_entry or {}), **persistent}

        # Expand bare disabled tool names to SDK-namespaced form.
        # Must include both persistent AND per-task sidecar IDs: per-task sidecars
        # (e.g. user_sim, which has task_data_path_env) are absent from base_servers
        # but still get registered as MCP servers per task, so their tool names must
        # also be namespaced and disallowed.
        sdk_disallowed: list[str] = []
        if disabled_tools:
            per_task_ids = [
                t["id"]
                for t in (bm_yaml.get("provided_tools") or [])
                if t.get("task_data_path_env")
            ]
            server_names = list(base_servers.keys()) + per_task_ids
            sdk_disallowed = _expand_disabled_tools_for_sdk(disabled_tools, server_names)
            print(
                f"[info] disabling {len(disabled_tools)} vendor tool(s): {', '.join(sorted(disabled_tools))}",
                file=sys.stderr,
            )

        # Warm any HTTP MCP servers before spawning the first Claude Code
        # subprocess. Cold-start latency for tools/list can exceed the CLI's
        # async init window, causing "No such tool available" on early turns.
        _warm_http_mcp_servers(base_servers)

        base_client = None  # not used on SDK path
        anthropic_client = None

    # ---------- anthropic-loop fallback path ----------
    else:
        include_optional = noop or paper_mode
        _loop_disabled = set(disabled_tools) if disabled_tools else None
        if noop:
            persistent_sidecars = _make_persistent_sidecars(bm_yaml, pkg, include_optional=True)
            if not persistent_sidecars:
                print("Error: noop engine requires at least one benchmark sidecar (kb_oracle).", file=sys.stderr)
                if not keep_infra:
                    tear_down(pkg)
                return 1
            base_client = MultiMCPClient(
                persistent_sidecars[0], persistent_sidecars[1:],
                disabled_tools=_loop_disabled,
            )
        else:
            primary = _make_primary_client(engine_decl)
            persistent_sidecars = _make_persistent_sidecars(bm_yaml, pkg, include_optional=include_optional)
            if persistent_sidecars:
                base_client = MultiMCPClient(
                    primary, persistent_sidecars, disabled_tools=_loop_disabled
                )
            else:
                base_client = primary

        sdk_disallowed = []  # not used on loop path
        base_servers = None
        # One Anthropic client shared across all tasks in the run (thread-safe).
        anthropic_client = anthropic.Anthropic()

    successful_traces: list[dict] = []
    successful_tasks: list = []
    error_verdicts: list[dict] = []

    # Live progress UI. Degrades to plain logging for non-tty / --quiet /
    # TASTING_NO_PROGRESS, and never aborts a run on UI failure.
    tracker = make_tracker(
        total,
        quiet=quiet,
        title=f"Running {total} task(s): {benchmark} / {slice_name} [{active_runner}]",
    )

    task_kwargs = dict(
        base_client=base_client,
        base_budget=budget,
        bm_yaml=bm_yaml,
        pkg=pkg,
        tmp_dir=tmp_dir,
        run_id=run_id,
        benchmark=benchmark,
        engine_decl=engine_decl,
        system_prompt=system_prompt,
        anthropic_client=anthropic_client,
        total=total,
        paper_mode=paper_mode,
        runner=active_runner,
        base_servers=base_servers,
        disabled_tools=disabled_tools or [],
        sdk_disallowed_tools=sdk_disallowed,
        tracker=tracker,
    )

    try:
        tracker.start()
        if workers > 1:
            print(
                f"[info] task-level concurrency enabled (workers={workers}); "
                "TASTING_DB_NAME is process-global — safe only for single-database slices."
            )
            futures: dict[int, concurrent.futures.Future] = {}
            with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as executor:
                for i, task in enumerate(tasks, 1):
                    futures[i] = executor.submit(_run_one_task, i, task, **task_kwargs)
            # Merge results in seeded task order for deterministic verdicts.jsonl ordering.
            for i in sorted(futures):
                result = futures[i].result()
                if result[0] == "ok":
                    successful_traces.append(result[3])
                    successful_tasks.append(result[2])
                else:
                    error_verdicts.append(result[3])
        else:
            for i, task in enumerate(tasks, 1):
                result = _run_one_task(i, task, **task_kwargs)
                if result[0] == "ok":
                    successful_traces.append(result[3])
                    successful_tasks.append(result[2])
                else:
                    error_verdicts.append(result[3])
    finally:
        # Tear down the live UI region (spinner) before any further output,
        # even on the error path. The summary is printed by finish() below.
        tracker.stop()
        if base_client is not None:
            base_client.close()
        if tmp_dir and tmp_dir.exists():
            shutil.rmtree(tmp_dir, ignore_errors=True)

    try:
        # Evaluate successful traces
        scored_verdicts = run_evaluator(pkg, successful_traces, successful_tasks, run_dir) if successful_traces else []

        # Enrich tasting scores: cost/turns + retrieval recall@k + retrieval_invocations
        trace_by_id = {t["task_id"]: t for t in successful_traces}
        task_by_id = {t.task_id: t for t in successful_tasks}
        _retrieval_tool: str | None = (
            (engine_decl.get("engine") or {})
            .get("tools", {})
            .get("retrieval", {})
            .get("tool_name")
        )
        # Noop sentinel — no retrieval tool, so invocations always 0.
        if _retrieval_tool == "__none__":
            _retrieval_tool = None

        for v in scored_verdicts:
            task_id = v["task_id"]
            trace = trace_by_id.get(task_id, {})
            ct = cost_and_turns(trace)
            v["tasting_scores"] = ct

            # retrieval_invocations: how many times the engine's retrieval tool
            # was called. This is the primary guard against the "CE was never
            # queried" confound — a null accuracy delta is uninterpretable when
            # this is 0. Stochastic (agent decides).
            v["tasting_scores"]["retrieval_invocations"] = retrieval_invocations(
                trace, _retrieval_tool
            )
            v.setdefault("variance", {})["retrieval_invocations"] = "stochastic"

            task_obj = task_by_id.get(task_id)
            raw_ids = (
                task_obj.metadata.get("external_knowledge")
                or task_obj.metadata.get("gold_knowledge_ids")
                or []
            ) if task_obj else []
            gold_ids = [str(gid) for gid in raw_ids]
            if gold_ids:
                for k in (1, 5, 10):
                    r = retrieval_recall_at_k(trace, gold_ids, k)
                    if r is not None:
                        v["tasting_scores"][f"retrieval_recall@{k}"] = r

        all_verdicts = scored_verdicts + error_verdicts
        all_traces = successful_traces

        report = build_run_report(
            run_id=run_id,
            benchmark=benchmark,
            slice_name=slice_name,
            engine_decl=engine_decl,
            infra_state_hash=istate_hash,
            verdicts=all_verdicts,
            traces=all_traces,
            run_dir=run_dir,
            disabled_tools=disabled_tools or None,
        )
        if paper_mode:
            report.setdefault("runtime", {})["mode"] = "paper"

        # Feed the scored pass/fail tally into the progress summary. exec_accuracy
        # == 1.0 counts as a pass; anything scored-but-not-perfect is a fail.
        try:
            passed = sum(
                1 for v in scored_verdicts
                if (v.get("benchmark_scores") or {}).get("exec_accuracy") == 1.0
            )
            failed = len(scored_verdicts) - passed
            tracker.set_scores(passed=passed, failed=failed)
        except Exception:
            pass
        tracker.finish()

        print_summary_table(report)
        print(f"\nRun report: {run_dir / 'report.json'}")
    finally:
        if not keep_infra:
            tear_down(pkg)

    return 0


def cli_diff(run_id_a: str, run_id_b: str) -> int:
    from tasting.core.reporter import diff
    def _load(rid: str) -> dict:
        p = RUNS_DIR / rid / "report.json"
        if not p.exists():
            print(f"Run {rid} not found at {p}", file=sys.stderr)
            sys.exit(1)
        return json.loads(p.read_text())
    ra, rb = _load(run_id_a), _load(run_id_b)
    print(diff(ra, rb))
    return 0


def cli_engine_validate(benchmark: str, engine_path: Path) -> int:
    pkg = find_package(benchmark)
    engine_decl = _load_engine_decl(engine_path)
    contract = load_contract(pkg)
    failures = validate_engine_against_contract(engine_decl, contract)
    required_roles = list((contract.get("required_roles") or {}).keys())
    if failures:
        print(f"FAIL: engine compliance check failed for {benchmark}")
        for f in failures:
            print(f"  ✗ {f}")
        return 1
    for role in required_roles:
        print(f"  ✓ {role}: ok")
    print(f"\nPASS: engine satisfies contract for {benchmark}")
    return 0
