from __future__ import annotations
import hashlib
import re
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any
import yaml
from tasting.core.constants import BENCHMARKS_DIR
from tasting.core.schemas import validate
from tasting.core.task import TastingTask


def find_package(name_at_version: str) -> Path:
    """Return path to benchmarks/<name>@<version>/. Raise FileNotFoundError if missing."""
    pkg_path = BENCHMARKS_DIR / name_at_version
    if not pkg_path.is_dir():
        available = [d.name for d in BENCHMARKS_DIR.iterdir() if d.is_dir()] if BENCHMARKS_DIR.exists() else []
        avail_str = ", ".join(available) or "none"
        raise FileNotFoundError(
            f"Benchmark package {name_at_version!r} not found at {pkg_path}.\n"
            f"Available: {avail_str}\n"
            f"Run: tasting benchmark setup {name_at_version}"
        )
    return pkg_path


def load_benchmark_yaml(pkg: Path) -> dict:
    """Load and validate benchmark.yaml against schemas/benchmark_package.json."""
    data = yaml.safe_load((pkg / "benchmark.yaml").read_text())
    errors = validate("benchmark_package", data)
    if errors:
        msgs = "\n".join(f"  {e.json_path}: {e.message}" for e in errors)
        raise ValueError(f"benchmark.yaml in {pkg.name} is invalid:\n{msgs}")
    return data


def load_contract(pkg: Path) -> dict:
    return yaml.safe_load((pkg / "contract.yaml").read_text())


def load_slices(pkg: Path) -> dict:
    return yaml.safe_load((pkg / "slices.yaml").read_text())


def _import_tasks_module(pkg: Path):
    """Dynamically import <pkg>/tasks.py as a module."""
    tasks_path = pkg / "tasks.py"
    spec = importlib.util.spec_from_file_location(f"_tasting_pkg_{pkg.name}_tasks", tasks_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def load_tasks(
    pkg: Path,
    slice_name: str,
    limit: int | None = None,
    seed: int | None = None,
) -> list[TastingTask]:
    """Load tasks for the given slice, apply limit and optional shuffle."""
    slices = load_slices(pkg)
    slice_cfg = slices.get("slices", {}).get(slice_name)
    if slice_cfg is None and slice_name != "all":
        available = list((slices.get("slices") or {}).keys())
        raise ValueError(f"Slice {slice_name!r} not found. Available: {available}")
    mod = _import_tasks_module(pkg)
    tasks = list(mod.load_tasks(slice_cfg))
    tasks.sort(key=lambda t: [int(c) if c.isdigit() else c for c in re.split(r"(\d+)", t.task_id)])
    if seed is not None:
        import random
        rng = random.Random(seed)
        rng.shuffle(tasks)
    if limit is not None:
        tasks = tasks[:limit]
    return tasks


def compute_infra_state_hash(pkg: Path) -> str:
    """SHA256 over all infra/** files + sorted data/** files.

    Includes sidecar shim code (db_exec/, user_sim/, kb_oracle/) so that
    semantic changes to SQL execution or user simulation bump the hash.
    Files are streamed in 64KB chunks to avoid large memory spikes.
    """
    h = hashlib.sha256()
    targets: list[Path] = sorted(p for p in (pkg / "infra").rglob("*") if p.is_file())
    data_dir = pkg / "data"
    if data_dir.is_dir():
        targets += sorted(p for p in data_dir.rglob("*") if p.is_file())
    for fp in targets:
        h.update(str(fp.relative_to(pkg)).encode())
        with fp.open("rb") as fh:
            for chunk in iter(lambda: fh.read(65536), b""):
                h.update(chunk)
    return h.hexdigest()
