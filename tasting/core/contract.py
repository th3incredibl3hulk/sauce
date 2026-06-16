from __future__ import annotations

_NOOP_SENTINEL = "__none__"


def is_noop_engine(engine_decl: dict) -> bool:
    """Return True if this is the sentinel noop baseline engine."""
    tools = engine_decl.get("engine", {}).get("tools", {}) or {}
    retrieval = tools.get("retrieval") or {}
    return retrieval.get("tool_name") == _NOOP_SENTINEL


def validate_engine_against_contract(engine_decl: dict, contract: dict) -> list[str]:
    """
    Returns a list of human-readable failure strings.
    Empty list means the engine satisfies the contract.
    """
    # Noop sentinel engine is exempt when the contract allows it.
    if is_noop_engine(engine_decl) and contract.get("allow_noop_baseline"):
        return []

    failures: list[str] = []
    engine_tools: dict = engine_decl.get("engine", {}).get("tools", {}) or {}
    required_roles: dict = contract.get("required_roles", {}) or {}

    for role, role_spec in required_roles.items():
        if role not in engine_tools:
            failures.append(f"Required role '{role}' not declared in engine tools")
            continue
        role_decl = engine_tools[role] or {}
        for field in (role_spec.get("required_output_fields") or []):
            if not role_decl.get(field):
                failures.append(
                    f"Required role '{role}' is missing required field '{field}'"
                )
    return failures
