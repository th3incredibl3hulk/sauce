#!/usr/bin/env python3
"""Run the 20 solar_panel Query tasks against Brain's explore endpoint and
compute retrieval metrics (recall@5, recall@10, MRR).

Usage:
    source ship/.envrc
    eval "$(tasting/scripts/brain_bird_interact_solar_panel_baseline.sh)"
    python3 ship/brain/scripts/eval_explore_solar.py

Env vars (set by the baseline script):
    BRAIN_PROJECT_ID, BRAIN_TOKEN, FINCH_TENANT, FINCH_BRAIN_URL
"""

import json
import os
import sys
import urllib.request
import urllib.parse

TASKS_FILE = os.path.join(
    os.path.dirname(__file__),
    "../../../benchmarks/external/bird-interact/dataset/qa/tasks.jsonl",
)

BRAIN_URL = os.environ.get("FINCH_BRAIN_URL", "http://127.0.0.1:8787")
PROJECT_ID = os.environ["BRAIN_PROJECT_ID"]
TOKEN = os.environ["BRAIN_TOKEN"]
TENANT = os.environ["FINCH_TENANT"]

LIMIT = 10


def load_tasks():
    tasks = []
    with open(TASKS_FILE) as f:
        for line in f:
            t = json.loads(line)
            if t.get("selected_database") == "solar_panel" and t.get("category") == "Query":
                tasks.append(t)
    tasks.sort(key=lambda x: int(x["instance_id"].replace("solar_panel_", "")))
    return tasks


def search(query: str) -> list[dict]:
    q = urllib.parse.quote(query)
    url = f"{BRAIN_URL}/v1/projects/{PROJECT_ID}/explore?q={q}&limit={LIMIT}"
    req = urllib.request.Request(url)
    req.add_header("Authorization", f"Bearer {TOKEN}")
    req.add_header("X-Finch-Tenant", TENANT)
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = json.loads(resp.read())
    return data.get("results", [])


def normalize_kb_id(raw: str) -> str:
    """Normalize kb IDs: 'kb-04' -> 'kb-4', 'kb-4' -> 'kb-4'."""
    if raw.startswith("kb-"):
        num_part = raw[3:]
        try:
            return f"kb-{int(num_part)}"
        except ValueError:
            pass
    return raw


def extract_kb_ids(results: list[dict]) -> list[str]:
    """Extract kb-N canonical IDs from properties in the returned notes."""
    kb_ids = []
    for hit in results:
        props = hit.get("properties", {})
        kb_id = props.get("kb_id")
        if kb_id is not None:
            kb_ids.append(normalize_kb_id(f"kb-{kb_id}"))
            continue
        aliases_raw = props.get("aliases", "")
        if isinstance(aliases_raw, str) and aliases_raw.startswith("["):
            try:
                aliases = json.loads(aliases_raw)
            except (json.JSONDecodeError, ValueError):
                aliases = []
        elif isinstance(aliases_raw, list):
            aliases = aliases_raw
        else:
            aliases = []
        for a in aliases:
            if isinstance(a, str) and a.startswith("kb-"):
                kb_ids.append(normalize_kb_id(a))
                break
    return kb_ids


def recall_at_k(gold: set[str], retrieved: list[str], k: int) -> float:
    if not gold:
        return 1.0
    normalized_retrieved = [normalize_kb_id(r) for r in retrieved[:k]]
    normalized_gold = {normalize_kb_id(g) for g in gold}
    hits = normalized_gold & set(normalized_retrieved)
    return len(hits) / len(normalized_gold)


def mrr(gold: set[str], retrieved: list[str]) -> float:
    normalized_gold = {normalize_kb_id(g) for g in gold}
    for i, r in enumerate(retrieved):
        if normalize_kb_id(r) in normalized_gold:
            return 1.0 / (i + 1)
    return 0.0


def main():
    tasks = load_tasks()
    print(f"Running {len(tasks)} solar_panel Query tasks against explore endpoint")
    print(f"Brain: {BRAIN_URL}  Project: {PROJECT_ID}")
    print("=" * 80)

    total_recall5 = 0.0
    total_recall10 = 0.0
    total_mrr = 0.0
    hits_at_1 = 0
    total_results = 0

    for t in tasks:
        tid = t["instance_id"]
        question = t["amb_user_query"]
        gold_nums = t.get("external_knowledge", [])
        gold = {f"kb-{n}" for n in gold_nums}

        results = search(question)
        retrieved = extract_kb_ids(results)

        r5 = recall_at_k(gold, retrieved, 5)
        r10 = recall_at_k(gold, retrieved, 10)
        m = mrr(gold, retrieved)
        hit1 = 1 if retrieved and normalize_kb_id(retrieved[0]) in gold else 0

        total_recall5 += r5
        total_recall10 += r10
        total_mrr += m
        hits_at_1 += hit1
        total_results += len(results)

        gold_short = sorted({f"kb-{n}" for n in gold_nums})
        status = "HIT" if r5 > 0 else "MISS"
        n_results = len(results)
        print(f"  {tid:20s}  {status:4s}  R@5={r5:.2f}  R@10={r10:.2f}  MRR={m:.3f}  hits={n_results:2d}  gold={gold_short}  got={retrieved[:5]}")

    n = len(tasks)
    print("=" * 80)
    print(f"Recall@5:  {total_recall5/n:.3f}")
    print(f"Recall@10: {total_recall10/n:.3f}")
    print(f"MRR:       {total_mrr/n:.3f}")
    print(f"Hit@1:     {hits_at_1}/{n} ({hits_at_1/n:.1%})")
    print(f"Avg results/query: {total_results/n:.1f}")


if __name__ == "__main__":
    main()
