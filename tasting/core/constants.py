from __future__ import annotations

import os
from pathlib import Path

RUNS_DIR = Path.home() / ".tasting" / "runs"
BENCHMARKS_DIR = Path(__file__).parent.parent / "benchmarks"
PUBLISHED_RUNS_DIR = Path(__file__).parent.parent / "published-runs"
TASTING_POSTGRES_PORT = 55432

# Maximum bytes serialized per tool output before truncating in Anthropic messages.
# Overridable via env so benchmark authors can tune per-run without code changes.
MAX_TOOL_OUTPUT_BYTES: int = int(os.environ.get("TASTING_MAX_TOOL_OUTPUT_BYTES", "50000"))
