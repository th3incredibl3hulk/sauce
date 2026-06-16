from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import yaml
import jsonschema
from jsonschema import Draft7Validator

SCHEMAS_DIR = Path(__file__).parent.parent / "schemas"

SCHEMA_REGISTRY: dict[str, str] = {
    "trace": "trace_v1.json",
    "verdict": "verdict_v1.json",
    "run_report": "run_report_v1.json",
    "engine_declaration": "engine_declaration.json",
    "benchmark_package": "benchmark_package.json",
}


def load_schema(name: str) -> dict:
    """Load a schema by short registry name or filesystem path."""
    if name in SCHEMA_REGISTRY:
        path = SCHEMAS_DIR / SCHEMA_REGISTRY[name]
    else:
        path = Path(name)
        if not path.exists():
            valid = ", ".join(sorted(SCHEMA_REGISTRY))
            raise KeyError(
                f"Unknown schema {name!r}. Valid names: {valid}"
            )
    return json.loads(path.read_text())


def load_instance(path: Path) -> tuple[dict[str, Any], str]:
    """Load a JSON or YAML file. Returns (parsed_object, format_name)."""
    text = path.read_text()
    suffix = path.suffix.lower()
    if suffix in (".yaml", ".yml"):
        return yaml.safe_load(text), "yaml"
    return json.loads(text), "json"


def validate(name: str, instance: dict[str, Any]) -> list[jsonschema.ValidationError]:
    """Validate instance against a named schema. Returns all errors; empty on success."""
    schema = load_schema(name)
    validator = Draft7Validator(schema)
    return list(validator.iter_errors(instance))


def format_errors(
    errors: list[jsonschema.ValidationError],
    instance_path: Path | None = None,
) -> str:
    """Format validation errors as human-readable lines."""
    lines = []
    prefix = str(instance_path) if instance_path else "<instance>"
    for err in sorted(errors, key=lambda e: list(e.absolute_path)):
        path = "/".join(str(p) for p in err.absolute_path) or "(root)"
        lines.append(f"  {prefix}: {path}: {err.message}")
    return "\n".join(lines)
