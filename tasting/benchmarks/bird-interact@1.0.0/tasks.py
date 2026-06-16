from __future__ import annotations

import json
from pathlib import Path
from typing import Iterator

from tasting.core.task import TastingTask

_DATA_DIR = Path(__file__).parent / "data"


def load_tasks(slice_cfg: dict | None) -> Iterator[TastingTask]:
    """Yield TastingTask objects for the given slice config (from slices.yaml)."""
    filter_cfg: dict | None = (slice_cfg or {}).get("filter") if slice_cfg else None
    ids_filter: set[str] | None = (
        set((slice_cfg or {}).get("ids", [])) or None
    ) if slice_cfg else None

    with (_DATA_DIR / "tasks.jsonl").open() as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            record = json.loads(line)

            # Apply slice filter
            if filter_cfg:
                match = all(
                    record.get(k) == v for k, v in filter_cfg.items()
                )
                if not match:
                    continue

            # Apply explicit task ID allowlist (for repair/targeted runs)
            if ids_filter and record.get("instance_id") not in ids_filter:
                continue

            yield TastingTask(
                task_id=record["instance_id"],
                instructions=record.get("amb_user_query") or record.get("high_level", ""),
                slice_attrs={"selected_database": record.get("selected_database", "")},
                metadata=record,
            )
