"""V1 schema tests — load, positive, and negative cases for all five schemas plus CLI."""
import copy
import json
from pathlib import Path

import pytest
import yaml
from jsonschema import Draft7Validator

from tasting.core.schemas import (
    SCHEMA_REGISTRY,
    SCHEMAS_DIR,
    format_errors,
    load_instance,
    load_schema,
    validate,
)

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

REPO_ROOT = Path(__file__).parents[1]
EXAMPLES_DIR = REPO_ROOT / "examples"

_TRACE_EXAMPLE = {
    "schema_version": 1,
    "task_id": "solar_panel_1",
    "benchmark": "bird-interact@1.0.0",
    "engine_declaration": {
        "engine": {
            "name": "my-context-engine",
            "version": "0.2.1",
            "mcp_server_url": "http://localhost:3000/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": "search_knowledge",
                    "knowledge_id_field": "result.knowledge_id",
                }
            },
        }
    },
    "turns": [
        {
            "turn_index": 0,
            "role": "harness",
            "mcp_calls": [
                {
                    "tool": "search_knowledge",
                    "input": {"query": "Which plants underperformed in Q3?", "limit": 5},
                    "output": {"results": [{"result": {"knowledge_id": "kb_042"}}]},
                    "latency_ms": 142,
                    "knowledge_ids_returned": ["kb_042"],
                }
            ],
            "agent_output": "Querying knowledge base...",
        }
    ],
    "final_answer": "Plants 003 and 017 underperformed.",
    "token_cost": {
        "model_id": "claude-opus-4-7",
        "input_tokens": 2847,
        "output_tokens": 312,
        "cost_usd": 0.038,
    },
    "duration_ms": 3200,
}

_VERDICT_EXAMPLE = {
    "schema_version": 1,
    "task_id": "solar_panel_1",
    "benchmark": "bird-interact@1.0.0",
    "run_id": "run_20260526_143021",
    "status": "scored",
    "error_message": None,
    "benchmark_scores": {"exec_accuracy": 1.0, "reward": 0.85},
    "tasting_scores": {
        "retrieval_recall_at_5": 0.667,
        "retrieval_recall_at_1": 0.333,
        "retrieval_recall_at_10": 1.0,
        "cost_usd": 0.038,
        "turn_count": 2,
        "latency_ms": 3200,
    },
    "variance": {
        "exec_accuracy": "deterministic",
        "reward": "stochastic",
    },
}

_RUN_REPORT_EXAMPLE = {
    "schema_version": 1,
    "run_id": "run_20260526_143021",
    "timestamp": "2026-05-26T14:30:21Z",
    "benchmark": "bird-interact@1.0.0",
    "slice": "solar_panel",
    "tasks_requested": 10,
    "tasks_completed": 10,
    "tasks_errored": 0,
    "engine_declaration": {"engine": {"name": "my-context-engine"}},
    "infra_state_hash": "9f3a1b2c",
    "aggregate": {
        "benchmark_scores": {"exec_accuracy": 0.684},
        "tasting_scores": {
            "retrieval_recall_at_5": 0.523,
            "cost_usd_total": 0.391,
            "latency_p95_ms": 4800.0,
        },
    },
    "variance_declaration": {
        "exec_accuracy": "deterministic",
        "retrieval_recall_at_5": "deterministic",
    },
    "artifacts": {
        "verdicts": "~/.tasting/runs/run_20260526_143021/verdicts.jsonl",
        "traces": "~/.tasting/runs/run_20260526_143021/traces/",
    },
}

_BENCHMARK_PACKAGE_EXAMPLE = {
    "name": "bird-interact",
    "version": "1.0.0",
    "family": "text-to-sql",
    "description": "BIRD-Interact benchmark",
    "eval_commit": "a3f7c92",
    "supported_slices": ["solar_panel", "all"],
    "required_engine_roles": ["retrieval"],
}


# ---------------------------------------------------------------------------
# Schema load tests — each schema parses and is a valid JSON Schema
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("name", list(SCHEMA_REGISTRY))
def test_schema_loads(name):
    schema = load_schema(name)
    assert isinstance(schema, dict)
    Draft7Validator.check_schema(schema)


def test_load_schema_unknown_raises():
    with pytest.raises(KeyError, match="Unknown schema"):
        load_schema("frobnicator")


def test_load_schema_unknown_error_lists_valid_names():
    with pytest.raises(KeyError) as exc_info:
        load_schema("frobnicator")
    msg = str(exc_info.value)
    for name in SCHEMA_REGISTRY:
        assert name in msg


# ---------------------------------------------------------------------------
# Positive cases
# ---------------------------------------------------------------------------


def test_trace_positive():
    errors = validate("trace", _TRACE_EXAMPLE)
    assert errors == [], format_errors(errors)


def test_verdict_positive():
    errors = validate("verdict", _VERDICT_EXAMPLE)
    assert errors == [], format_errors(errors)


def test_run_report_positive():
    errors = validate("run_report", _RUN_REPORT_EXAMPLE)
    assert errors == [], format_errors(errors)


def test_engine_declaration_positive():
    instance, _ = load_instance(EXAMPLES_DIR / "tasting.engine.yaml")
    errors = validate("engine_declaration", instance)
    assert errors == [], format_errors(errors)


def test_benchmark_package_positive():
    errors = validate("benchmark_package", _BENCHMARK_PACKAGE_EXAMPLE)
    assert errors == [], format_errors(errors)


# ---------------------------------------------------------------------------
# Negative cases
# ---------------------------------------------------------------------------


def test_trace_missing_required_task_id():
    bad = copy.deepcopy(_TRACE_EXAMPLE)
    del bad["task_id"]
    errors = validate("trace", bad)
    assert errors
    paths = ["/".join(str(p) for p in e.absolute_path) or e.message for e in errors]
    assert any("task_id" in str(e.message) for e in errors), paths


def test_verdict_invalid_status():
    bad = copy.deepcopy(_VERDICT_EXAMPLE)
    bad["status"] = "weird"
    errors = validate("verdict", bad)
    assert errors
    assert any("weird" in e.message or "status" in str(e.absolute_path) for e in errors)


def test_engine_declaration_strict_no_extra_properties():
    bad = {
        "engine": {
            "name": "test",
            "version": "1.0.0",
            "mcp_server_url": "http://localhost:3000/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": "search",
                    "knowledge_id_field": "result.id",
                    "extra_field": "should_fail",
                }
            },
        }
    }
    errors = validate("engine_declaration", bad)
    assert errors


def test_engine_declaration_retrieval_requires_knowledge_id_field():
    bad = {
        "engine": {
            "name": "test",
            "version": "1.0.0",
            "mcp_server_url": "http://localhost:3000/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": "search_knowledge",
                    # missing knowledge_id_field
                }
            },
        }
    }
    errors = validate("engine_declaration", bad)
    assert errors
    assert any("knowledge_id_field" in e.message for e in errors)


def test_run_report_bad_variance_value():
    bad = copy.deepcopy(_RUN_REPORT_EXAMPLE)
    bad["variance_declaration"] = {"exec_accuracy": "maybe"}
    errors = validate("run_report", bad)
    assert errors
    assert any("maybe" in e.message for e in errors)


def test_benchmark_package_bad_name_uppercase():
    bad = copy.deepcopy(_BENCHMARK_PACKAGE_EXAMPLE)
    bad["name"] = "BIRD_Interact"
    errors = validate("benchmark_package", bad)
    assert errors


def test_benchmark_package_bad_eval_commit():
    bad = copy.deepcopy(_BENCHMARK_PACKAGE_EXAMPLE)
    bad["eval_commit"] = "not-a-sha"
    errors = validate("benchmark_package", bad)
    assert errors


def test_engine_declaration_runtime_runner_valid():
    """engine.runtime.runner accepts the two valid enum values."""
    for runner_val in ("claude-sdk", "anthropic-loop"):
        instance = {
            "engine": {
                "name": "test-engine",
                "version": "1.0.0",
                "mcp_server_url": "http://localhost:3000/mcp",
                "tools": {
                    "retrieval": {
                        "tool_name": "search",
                        "knowledge_id_field": "result.id",
                    }
                },
                "runtime": {"runner": runner_val},
            }
        }
        errors = validate("engine_declaration", instance)
        assert errors == [], f"runner={runner_val!r} failed: {format_errors(errors)}"


def test_engine_declaration_runtime_runner_invalid():
    """engine.runtime.runner rejects unknown values."""
    instance = {
        "engine": {
            "name": "test-engine",
            "version": "1.0.0",
            "mcp_server_url": "http://localhost:3000/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": "search",
                    "knowledge_id_field": "result.id",
                }
            },
            "runtime": {"runner": "unknown-runner"},
        }
    }
    errors = validate("engine_declaration", instance)
    assert errors


def test_engine_declaration_runtime_max_turns_valid():
    """engine.runtime.max_turns accepts positive integers."""
    instance = {
        "engine": {
            "name": "test-engine",
            "version": "1.0.0",
            "mcp_server_url": "http://localhost:3000/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": "search",
                    "knowledge_id_field": "result.id",
                }
            },
            "runtime": {"model": "claude-opus-4-8", "runner": "claude-sdk", "max_turns": 30},
        }
    }
    errors = validate("engine_declaration", instance)
    assert errors == [], format_errors(errors)


def test_engine_declaration_runtime_max_turns_invalid():
    """engine.runtime.max_turns must be >= 1."""
    instance = {
        "engine": {
            "name": "test-engine",
            "version": "1.0.0",
            "mcp_server_url": "http://localhost:3000/mcp",
            "tools": {
                "retrieval": {
                    "tool_name": "search",
                    "knowledge_id_field": "result.id",
                }
            },
            "runtime": {"max_turns": 0},
        }
    }
    errors = validate("engine_declaration", instance)
    assert errors


# ---------------------------------------------------------------------------
# load_instance
# ---------------------------------------------------------------------------


def test_load_instance_json(tmp_path):
    f = tmp_path / "test.json"
    f.write_text(json.dumps({"hello": "world"}))
    obj, fmt = load_instance(f)
    assert obj == {"hello": "world"}
    assert fmt == "json"


def test_load_instance_yaml(tmp_path):
    f = tmp_path / "test.yaml"
    f.write_text("hello: world\n")
    obj, fmt = load_instance(f)
    assert obj == {"hello": "world"}
    assert fmt == "yaml"


# ---------------------------------------------------------------------------
# CLI tests
# ---------------------------------------------------------------------------


def test_cli_validate_success():
    from typer.testing import CliRunner
    from tasting.core.cli import app

    runner = CliRunner()
    result = runner.invoke(
        app,
        ["schema", "validate", "engine_declaration", str(EXAMPLES_DIR / "tasting.engine.yaml")],
    )
    assert result.exit_code == 0, result.output
    assert "OK" in result.output


def test_cli_validate_failure(tmp_path):
    from typer.testing import CliRunner
    from tasting.core.cli import app

    bad = tmp_path / "bad.yaml"
    bad.write_text("engine:\n  name: \"\"\n")

    runner = CliRunner()
    result = runner.invoke(
        app,
        ["schema", "validate", "engine_declaration", str(bad)],
    )
    assert result.exit_code != 0


def test_cli_unknown_schema_name():
    from typer.testing import CliRunner
    from tasting.core.cli import app

    runner = CliRunner()
    result = runner.invoke(
        app,
        ["schema", "validate", "frobnicator", str(EXAMPLES_DIR / "tasting.engine.yaml")],
    )
    assert result.exit_code != 0
    for name in SCHEMA_REGISTRY:
        assert name in result.output, f"Expected '{name}' in error output"
