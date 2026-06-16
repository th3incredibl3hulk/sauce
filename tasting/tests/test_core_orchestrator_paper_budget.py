"""Tests for _paper_budget: lambda_pat must come from per-task external_knowledge."""
import pytest

from tasting.core.orchestrator import _paper_budget, _resolve_env


# ── _paper_budget ─────────────────────────────────────────────────────────────

_BM_YAML = {
    "budget_policy": {
        "max_turns": 20,
        "max_cost_usd": 1.0,
        "paper_mode_B_base": 6,
        "paper_mode_lambda_pat": 6,  # yaml fallback — should NOT be used when task has external_knowledge
    }
}


def test_paper_budget_uses_task_external_knowledge():
    """lambda_pat = len(external_knowledge) when the task has that field."""
    task_meta = {"external_knowledge": ["k1", "k2", "k3"], "num_ambiguities": 0}
    # B = 6 + 2*0 + 2*3 = 12
    assert _paper_budget(_BM_YAML, task_meta) == 12


def test_paper_budget_falls_back_to_yaml_when_no_external_knowledge():
    """When external_knowledge is absent, use yaml lambda_pat=6."""
    task_meta = {"num_ambiguities": 1}
    # B = 6 + 2*1 + 2*6 = 20
    assert _paper_budget(_BM_YAML, task_meta) == 20


def test_paper_budget_empty_external_knowledge_uses_yaml_fallback():
    """Empty list → fall back to yaml constant."""
    task_meta = {"external_knowledge": [], "num_ambiguities": 0}
    # B = 6 + 2*0 + 2*6 = 18
    assert _paper_budget(_BM_YAML, task_meta) == 18


def test_paper_budget_num_ambiguities_contributes():
    task_meta = {"external_knowledge": ["k1"], "num_ambiguities": 3}
    # B = 6 + 2*3 + 2*1 = 14
    assert _paper_budget(_BM_YAML, task_meta) == 14


def test_paper_budget_missing_budget_policy_uses_defaults():
    task_meta = {"external_knowledge": ["k1", "k2"]}
    # B_base=6 default, lambda_pat=2, m_amb=0 → 6+0+4=10
    assert _paper_budget({}, task_meta) == 10


# ── _resolve_env ──────────────────────────────────────────────────────────────

def test_resolve_env_substitutes_set_var(monkeypatch):
    monkeypatch.setenv("TEST_TASTING_VAR_XYZ", "hello")
    assert _resolve_env("prefix_${TEST_TASTING_VAR_XYZ}_suffix") == "prefix_hello_suffix"


def test_resolve_env_raises_on_unset_var(monkeypatch):
    monkeypatch.delenv("UNDEFINED_TASTING_VAR_ZZZZZ", raising=False)
    with pytest.raises(ValueError, match="is not set"):
        _resolve_env("${UNDEFINED_TASTING_VAR_ZZZZZ}")


def test_resolve_env_passthrough_when_no_placeholders():
    assert _resolve_env("plain-string") == "plain-string"
