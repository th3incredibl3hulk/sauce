"""Resolve ${ENV_VAR} substitutions in config strings."""
from __future__ import annotations

import os
import re
from typing import Any


class PlaceholderError(ValueError):
    pass


_ENV_PATTERN = re.compile(r"\$\{([^}]+)\}")
_TMPL_PATTERN = re.compile(r"\{([^}]+)\}")


def _resolve_env(s: str) -> str:
    def replace(m: re.Match) -> str:
        var = m.group(1)
        val = os.environ.get(var)
        if val is None:
            raise PlaceholderError(f"Environment variable ${{{var}}} is not set")
        return val
    return _ENV_PATTERN.sub(replace, s)


def _resolve_vars(s: str, variables: dict[str, str]) -> str:
    def replace(m: re.Match) -> str:
        key = m.group(1)
        if key not in variables:
            raise PlaceholderError(f"Unresolved placeholder {{{key}}}")
        return variables[key]
    return _TMPL_PATTERN.sub(replace, s)


def resolve(value: Any, variables: dict[str, str]) -> Any:
    """Recursively resolve ${ENV_VAR} and {template} placeholders."""
    if isinstance(value, str):
        s = _resolve_env(value)
        s = _resolve_vars(s, variables)
        return s
    if isinstance(value, dict):
        return {k: resolve(v, variables) for k, v in value.items()}
    if isinstance(value, list):
        return [resolve(item, variables) for item in value]
    return value
