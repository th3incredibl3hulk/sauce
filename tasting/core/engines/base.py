from __future__ import annotations

from abc import ABC, abstractmethod
from typing import Any


class ContextEngine(ABC):
    @abstractmethod
    def tools_list(self) -> list[dict]: ...

    @abstractmethod
    def call_tool(self, name: str, args: dict[str, Any]) -> Any: ...

    @abstractmethod
    def close(self) -> None: ...

    def drain_notifications(self) -> list[dict]:
        return []
