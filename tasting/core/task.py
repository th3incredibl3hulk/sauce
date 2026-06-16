from __future__ import annotations

from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class TastingTask:
    task_id: str
    instructions: str
    slice_attrs: dict[str, Any]
    metadata: dict[str, Any]

    def __hash__(self) -> int:
        return hash(self.task_id)
