"""Tests for the kb_oracle MCP shim."""
import json
import os
import sys
from pathlib import Path
from unittest.mock import patch

import pytest

# Make infra importable without installing
sys.path.insert(0, str(Path(__file__).parent.parent / "infra" / "kb_oracle"))
import shim as kb_oracle_shim


KB_DIR = Path(__file__).parent.parent / "data" / "kb" / "solar_panel"
KB_FILE = KB_DIR / "solar_panel_kb.jsonl"


@pytest.fixture(autouse=True)
def reset_kb_cache():
    kb_oracle_shim._KB = None
    yield
    kb_oracle_shim._KB = None


@pytest.fixture()
def patched_env(tmp_path):
    # Point sidecar at real vendored KB
    with patch.dict(os.environ, {
        "TASTING_DB_NAME": "solar_panel",
        "TASTING_KB_DIR": str(KB_DIR),
    }):
        # Reload module-level env vars
        kb_oracle_shim._DB_NAME = "solar_panel"
        kb_oracle_shim._KB_DIR = str(KB_DIR)
        yield


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_load_kb_returns_entries(patched_env):
    kb = kb_oracle_shim._get_kb()
    assert isinstance(kb, dict)
    assert len(kb) > 0


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_all_names_is_json_list(patched_env):
    result = kb_oracle_shim._get_all_names()
    names = json.loads(result)
    assert isinstance(names, list)
    assert len(names) > 0
    assert all(isinstance(n, str) for n in names)


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_get_definition_known_entry(patched_env):
    names = json.loads(kb_oracle_shim._get_all_names())
    first_name = names[0]
    result = json.loads(kb_oracle_shim._get_definition(first_name))
    assert "knowledge" in result
    assert "description" in result
    assert "definition" in result
    assert result["knowledge"] == first_name


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_get_definition_unknown_returns_error(patched_env):
    result = json.loads(kb_oracle_shim._get_definition("__nonexistent__"))
    assert "error" in result


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_get_definition_case_insensitive(patched_env):
    names = json.loads(kb_oracle_shim._get_all_names())
    first_name = names[0]
    result = json.loads(kb_oracle_shim._get_definition(first_name.lower()))
    assert result.get("knowledge") == first_name


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_all_definitions_contains_all_entries(patched_env):
    names = json.loads(kb_oracle_shim._get_all_names())
    all_defs = kb_oracle_shim._get_all_definitions()
    for name in names:
        assert name in all_defs


@pytest.mark.skipif(not KB_FILE.exists(), reason="solar_panel KB not vendored")
def test_kb_entry_has_integer_id(patched_env):
    """Each KB entry must have an integer id matching external_knowledge values in tasks.jsonl."""
    kb = kb_oracle_shim._get_kb()
    for name, entry in list(kb.items())[:5]:
        assert "id" in entry
        assert isinstance(entry["id"], int)


def test_empty_kb_dir_returns_empty_dict():
    kb_oracle_shim._KB = None
    kb_oracle_shim._DB_NAME = "nonexistent_db_xyz"
    kb_oracle_shim._KB_DIR = "/tmp/nonexistent_xyz"
    result = kb_oracle_shim._get_kb()
    assert result == {}
    # Reset
    kb_oracle_shim._DB_NAME = os.environ.get("TASTING_DB_NAME", "")
    kb_oracle_shim._KB_DIR = os.environ.get("TASTING_KB_DIR", "")
