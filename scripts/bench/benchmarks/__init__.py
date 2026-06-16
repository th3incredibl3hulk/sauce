"""Benchmark registry.

To add a new benchmark:
1. Create ``scripts/bench/benchmarks/mybenchmark.py`` implementing ``BenchmarkBase``.
2. Add one import and one entry to the list below.
"""
from __future__ import annotations

from .base import BenchmarkBase
from .herb import HerbBenchmark
from .hotpotqa import HotpotQABenchmark
from .wixqa import WixQABenchmark

REGISTRY: dict[str, BenchmarkBase] = {
    b.name: b
    for b in [
        HotpotQABenchmark(),
        WixQABenchmark(),
        HerbBenchmark(),
    ]
}

__all__ = ["REGISTRY", "BenchmarkBase"]
