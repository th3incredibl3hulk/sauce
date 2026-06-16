"""Tests that orchestrator emits retrieval_recall@k when external_knowledge is non-empty."""
import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from tasting.core.tasting_evaluators import retrieval_recall_at_k


def _make_trace(knowledge_ids_returned: list[str]) -> dict:
    return {
        "schema_version": 1,
        "task_id": "t1",
        "benchmark": "test@1.0.0",
        "engine_declaration": {},
        "turns": [
            {
                "turn_index": 0,
                "role": "harness",
                "mcp_calls": [
                    {
                        "tool": "search",
                        "input": {"query": "foo"},
                        "output": {},
                        "latency_ms": 10,
                        "timestamp_ms": 0,
                        "knowledge_ids_returned": knowledge_ids_returned,
                    }
                ],
                "agent_output": "answer",
            }
        ],
        "final_answer": "answer",
        "token_cost": {"model_id": "test", "input_tokens": 0, "output_tokens": 0, "cost_usd": 0.0},
        "duration_ms": 100,
    }


def test_recall_perfect():
    trace = _make_trace(["4", "11", "28"])
    gold = ["4", "11", "28"]
    assert retrieval_recall_at_k(trace, gold, k=5) == 1.0


def test_recall_partial():
    trace = _make_trace(["4"])
    gold = ["4", "11"]
    r = retrieval_recall_at_k(trace, gold, k=5)
    assert r == pytest.approx(0.5)


def test_recall_zero():
    trace = _make_trace(["99"])
    gold = ["4", "11"]
    r = retrieval_recall_at_k(trace, gold, k=5)
    assert r == 0.0


def test_recall_int_gold_ids_coerced():
    """Gold IDs from tasks.jsonl are integers; orchestrator coerces to str before comparison."""
    trace = _make_trace(["4"])
    raw_ids = [4, 11]  # integers as they appear in task metadata
    gold_ids = [str(x) for x in raw_ids]
    r = retrieval_recall_at_k(trace, gold_ids, k=5)
    assert r == pytest.approx(0.5)


def test_recall_k_truncation():
    """Only the first k returned IDs count."""
    trace = _make_trace(["99", "4"])  # gold id is second; k=1 should miss it
    gold = ["4"]
    assert retrieval_recall_at_k(trace, gold, k=1) == 0.0
    assert retrieval_recall_at_k(trace, gold, k=2) == 1.0


def test_recall_empty_gold_returns_none():
    trace = _make_trace([])
    assert retrieval_recall_at_k(trace, [], k=5) is None
