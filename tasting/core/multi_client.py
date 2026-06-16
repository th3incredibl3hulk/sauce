from __future__ import annotations

import sys
from typing import Any


class MultiMCPClient:
    """Combines tools from a primary MCP client plus zero or more sidecar clients.

    Routes each tool call to whichever underlying client registered that tool.
    Falls back to the primary client for unknown tool names.

    Parameters
    ----------
    primary:
        The engine's own MCP client (first registrant wins on collisions).
    sidecars:
        Benchmark-provided sidecar clients.
    disabled_tools:
        Optional set of bare tool names to suppress from the combined surface.
        A disabled tool is excluded from ``tools_list()`` and raises a
        ``RuntimeError`` in ``call_tool`` so the agent receives a clear error
        rather than a silent empty result.  Pass bare names (without any
        ``mcp__<server>__`` prefix), e.g. ``{"get_schema", "get_column_meanings"}``.
    """

    def __init__(
        self,
        primary,
        sidecars: list,
        disabled_tools: set[str] | None = None,
    ) -> None:
        self._primary = primary
        self._sidecars = sidecars
        self._disabled: frozenset[str] = frozenset(disabled_tools or ())
        self._tool_map: dict[str, Any] = {}
        self._all_tools: list[dict] = []
        self._collisions: list[tuple[str, str, str]] = []  # (tool_name, winner, loser)

        # Track each client we successfully contact so we can clean up on partial failure.
        built: list = []
        try:
            for client in [primary] + sidecars:
                built.append(client)
                client_name = type(client).__name__
                for t in client.tools_list():
                    name = t["name"]
                    if name in self._disabled:
                        print(
                            f"[info] tool {name!r} suppressed by --disable-tool",
                            file=sys.stderr,
                        )
                        continue
                    if name in self._tool_map:
                        winner_name = type(self._tool_map[name]).__name__
                        self._collisions.append((name, winner_name, client_name))
                        print(
                            f"[warn] tool {name!r} from {client_name} shadowed by {winner_name}",
                            file=sys.stderr,
                        )
                    else:
                        self._tool_map[name] = client
                        self._all_tools.append(t)
        except Exception:
            for c in built:
                try:
                    c.close()
                except Exception:
                    pass
            raise

    def collisions(self) -> list[tuple[str, str, str]]:
        """Return list of (tool_name, winner_client_type, loser_client_type) for shadowed tools."""
        return list(self._collisions)

    def tools_list(self) -> list[dict]:
        return self._all_tools

    def call_tool(self, name: str, args: dict[str, Any]) -> Any:
        if name in self._disabled:
            raise RuntimeError(
                f"Tool {name!r} is disabled for this run (--disable-tool). "
                "Remove the flag to re-enable it."
            )
        client = self._tool_map.get(name, self._primary)
        return client.call_tool(name, args)

    def close(self) -> None:
        for client in [self._primary] + self._sidecars:
            try:
                client.close()
            except Exception as e:
                print(f"[warn] sidecar close failed: {e}", file=sys.stderr)
