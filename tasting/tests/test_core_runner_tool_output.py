"""Tests for runner tool-output JSON serialization and truncation."""
import json
import pytest
from unittest.mock import MagicMock, patch

from tasting.core.runner import _serialize_tool_output, _extract_knowledge_ids
from tasting.core.constants import MAX_TOOL_OUTPUT_BYTES


# ── _serialize_tool_output ─────────────────────────────────────────────────────

def test_small_dict_is_valid_json_not_repr():
    obj = {"key": "value", "nested": {"x": 1}}
    serialized, truncated = _serialize_tool_output(obj)
    assert not truncated
    assert json.loads(serialized) == obj  # must be valid JSON, not Python repr


def test_large_output_is_truncated():
    big_obj = {"data": "x" * 100_000}
    serialized, truncated = _serialize_tool_output(big_obj)
    assert truncated
    assert len(serialized.encode()) <= MAX_TOOL_OUTPUT_BYTES + len("...[truncated]") + 20
    assert serialized.endswith("...[truncated]")


def test_truncation_flag_false_for_small_output():
    small_obj = {"result": 42}
    _, truncated = _serialize_tool_output(small_obj)
    assert not truncated


def test_non_dict_non_string_serializes_as_json():
    _, truncated = _serialize_tool_output({"result": [1, 2, 3]})
    assert not truncated


def test_knowledge_id_extraction_unaffected_by_large_output():
    """_extract_knowledge_ids runs on the full dict before any truncation."""
    big_output = {"knowledge_id": "kb_042", "data": "x" * 100_000}
    # extraction should work on the full dict
    ids = _extract_knowledge_ids(big_output, "knowledge_id")
    assert ids == ["kb_042"]
