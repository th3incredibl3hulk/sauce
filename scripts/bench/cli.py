"""Argument parsing and dispatch for the consolidated benchmark CLI."""
from __future__ import annotations

import argparse
import logging
import sys
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from .benchmarks import BenchmarkBase


def build_parser(registry: dict[str, "BenchmarkBase"]) -> argparse.ArgumentParser:
    """Build the full argument parser tree from *registry*."""
    root = argparse.ArgumentParser(
        prog="python scripts/bench",
        description="Sauce benchmark ingestion toolkit.",
    )
    sub = root.add_subparsers(dest="command", metavar="COMMAND")
    sub.required = True

    # ── ingest ──────────────────────────────────────────────────────────────
    ingest_p = sub.add_parser("ingest", help="Download and ingest a benchmark dataset.")
    bench_sub = ingest_p.add_subparsers(dest="benchmark", metavar="BENCHMARK")
    bench_sub.required = True

    for name, bench in sorted(registry.items()):
        bp = bench_sub.add_parser(name, help=bench.description)
        bench.add_arguments(bp)
        # Store the benchmark instance so dispatch needs no second lookup.
        bp.set_defaults(_benchmark=bench)

    # ── all ─────────────────────────────────────────────────────────────────
    all_p = bench_sub.add_parser(
        "all",
        help="Run all registered benchmarks with their default settings.",
    )
    all_p.set_defaults(_benchmark=None)  # sentinel — handled specially in run()

    return root


def run(argv: list[str] | None = None) -> int:
    """Parse *argv* (defaults to ``sys.argv[1:]``) and dispatch.

    Returns an exit code: 0 on success, 1 on any failure.
    """
    # Configure logging BEFORE importing the benchmark modules so that any
    # module-level logging.basicConfig() calls in the standalone scripts
    # (which live in the same package) are already no-ops when imports run.
    from .common import configure_logging

    configure_logging()
    log = logging.getLogger("bench.cli")

    from .benchmarks import REGISTRY

    parser = build_parser(REGISTRY)
    args = parser.parse_args(argv)

    if args.benchmark == "all":
        failed: list[str] = []
        for name, bench in sorted(REGISTRY.items()):
            # Re-parse with each benchmark's own subparser so set_defaults()
            # and argument defaults are applied correctly.
            bench_args = build_parser(REGISTRY).parse_args(["ingest", name])
            log.info("=== Ingesting %s ===", name)
            try:
                bench.ingest(bench_args)
            except KeyboardInterrupt:
                log.info("Interrupted.")
                return 1
            except Exception as exc:  # noqa: BLE001
                log.error("Benchmark %s failed: %s", name, exc)
                failed.append(name)

        if failed:
            log.error("Failed benchmarks: %s", ", ".join(failed))
            return 1
        return 0

    try:
        args._benchmark.ingest(args)
    except KeyboardInterrupt:
        log.info("Interrupted.")
        return 1
    except Exception as exc:  # noqa: BLE001
        log.error("Ingestion failed: %s", exc)
        return 1

    return 0
