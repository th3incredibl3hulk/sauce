from tasting.core.tasting_evaluators import cost_and_turns, retrieval_recall_at_k


def _trace(knowledge_ids_per_call=None, cost_usd=0.05):
    calls = [
        {
            "tool": "search",
            "input": {},
            "output": {},
            "latency_ms": 100,
            "knowledge_ids_returned": ids,
        }
        for ids in (knowledge_ids_per_call or [])
    ]
    return {
        "schema_version": 1,
        "task_id": "t1",
        "benchmark": "b",
        "engine_declaration": {},
        "turns": [{"turn_index": 0, "role": "harness", "mcp_calls": calls}],
        "final_answer": "",
        "token_cost": {"input_tokens": 100, "output_tokens": 50, "cost_usd": cost_usd},
        "duration_ms": 500,
    }


def test_recall_perfect():
    t = _trace([["kb1", "kb2", "kb3"]])
    assert retrieval_recall_at_k(t, ["kb1", "kb2"], k=5) == 1.0


def test_recall_partial():
    t = _trace([["kb1", "kb9"]])
    assert retrieval_recall_at_k(t, ["kb1", "kb2"], k=5) == 0.5


def test_recall_zero():
    t = _trace([["kb9"]])
    assert retrieval_recall_at_k(t, ["kb1", "kb2"], k=5) == 0.0


def test_recall_undefined_when_no_gold():
    t = _trace([["kb1"]])
    assert retrieval_recall_at_k(t, [], k=5) is None


def test_recall_k_truncation():
    t = _trace([["kb1", "kb2", "kb3", "kb4", "kb5"]])
    assert retrieval_recall_at_k(t, ["kb4", "kb5"], k=3) == 0.0


def test_recall_seen_set_bounded():
    """A trace with 5000 distinct IDs should compute recall correctly and not blow up."""
    many_ids = [f"id_{n}" for n in range(5000)]
    # Gold IDs that appear early in the list (within cap) should be found.
    gold = ["id_0", "id_1"]
    trace = _trace([many_ids])
    r = retrieval_recall_at_k(trace, gold, k=5)
    assert r == 1.0  # both gold IDs are within the first 1000

    # Gold IDs beyond the cap should score 0 (correct: retrieval failed to surface them).
    gold_beyond_cap = ["id_1500", "id_2000"]
    r_beyond = retrieval_recall_at_k(trace, gold_beyond_cap, k=1000)
    assert r_beyond == 0.0


def test_cost_and_turns():
    t = _trace([["kb1"]], cost_usd=0.042)
    r = cost_and_turns(t)
    assert r["cost_usd"] == 0.042
    assert r["turn_count"] == 1
    assert r["latency_ms"] == 100
