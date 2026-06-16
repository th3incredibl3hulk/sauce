import json
import tempfile
from pathlib import Path

import pytest

from tasting.core.package import (
    compute_infra_state_hash,
    find_package,
    load_benchmark_yaml,
    load_contract,
    load_slices,
    load_tasks,
)


@pytest.fixture
def mock_pkg(tmp_path):
    """Build a minimal fake benchmark package on disk."""
    pkg = tmp_path / "test-bench@1.0.0"
    pkg.mkdir()

    (pkg / "benchmark.yaml").write_text(
        "name: test-bench\nversion: '1.0.0'\nfamily: test\n"
        "description: 'Test'\neval_commit: 'abc1234'\n"
        "supported_slices:\n  - all\nrequired_engine_roles:\n  - retrieval\n"
    )
    (pkg / "contract.yaml").write_text(
        "required_roles:\n  retrieval:\n    required_output_fields: [knowledge_id_field]\n"
    )
    (pkg / "slices.yaml").write_text(
        "slices:\n  all:\n    description: all\n    filter: null\n"
        "  subset:\n    description: subset\n    filter:\n      category: A\n"
    )

    data_dir = pkg / "data"
    data_dir.mkdir()
    tasks = [
        {"task_id": "t1", "question": "q1", "category": "A"},
        {"task_id": "t2", "question": "q2", "category": "B"},
        {"task_id": "t3", "question": "q3", "category": "A"},
    ]
    with (data_dir / "tasks.jsonl").open("w") as f:
        for t in tasks:
            f.write(json.dumps(t) + "\n")

    tasks_py = (
        "from tasting.core.task import TastingTask\n"
        "def load_tasks(slice_cfg):\n"
        "    import json\n"
        "    from pathlib import Path\n"
        "    f_cfg = (slice_cfg or {}).get('filter') if slice_cfg else None\n"
        "    with (Path(__file__).parent / 'data' / 'tasks.jsonl').open() as f:\n"
        "        for line in f:\n"
        "            r = json.loads(line)\n"
        "            if f_cfg and not all(r.get(k)==v for k,v in f_cfg.items()): continue\n"
        "            yield TastingTask(r['task_id'], r['question'], {}, r)\n"
    )
    (pkg / "tasks.py").write_text(tasks_py)

    infra = pkg / "infra"
    infra.mkdir()
    (infra / "docker-compose.yml").write_text("services: {db: {image: postgres}}\n")
    (infra / "seed.sh").write_text("#!/bin/bash\necho ok\n")

    return pkg


def test_load_benchmark_yaml(mock_pkg):
    bm = load_benchmark_yaml(mock_pkg)
    assert bm["name"] == "test-bench"


def test_load_contract(mock_pkg):
    c = load_contract(mock_pkg)
    assert "retrieval" in c["required_roles"]


def test_load_slices(mock_pkg):
    s = load_slices(mock_pkg)
    assert "all" in s["slices"]


def test_load_tasks_all(mock_pkg):
    tasks = load_tasks(mock_pkg, "all")
    assert len(tasks) == 3
    ids = [t.task_id for t in tasks]
    assert ids == sorted(ids)


def test_load_tasks_slice_filter(mock_pkg):
    tasks = load_tasks(mock_pkg, "subset")
    assert len(tasks) == 2
    assert all(t.metadata["category"] == "A" for t in tasks)


def test_load_tasks_limit(mock_pkg):
    tasks = load_tasks(mock_pkg, "all", limit=2)
    assert len(tasks) == 2


def test_infra_hash_stable(mock_pkg):
    h1 = compute_infra_state_hash(mock_pkg)
    h2 = compute_infra_state_hash(mock_pkg)
    assert h1 == h2


def test_infra_hash_changes_on_modification(mock_pkg):
    h1 = compute_infra_state_hash(mock_pkg)
    (mock_pkg / "infra" / "seed.sh").write_text("#!/bin/bash\necho changed\n")
    h2 = compute_infra_state_hash(mock_pkg)
    assert h1 != h2


def test_infra_hash_includes_sidecar_shim_files(mock_pkg):
    """Changes to sidecar shim code under infra/ must bump the hash (reproducibility)."""
    h1 = compute_infra_state_hash(mock_pkg)
    shim_dir = mock_pkg / "infra" / "db_exec"
    shim_dir.mkdir()
    (shim_dir / "shim.py").write_text("# original shim\n")
    h2 = compute_infra_state_hash(mock_pkg)
    assert h1 != h2, "Adding a sidecar shim file must change the infra hash"

    (shim_dir / "shim.py").write_text("# modified shim\n")
    h3 = compute_infra_state_hash(mock_pkg)
    assert h2 != h3, "Modifying a sidecar shim file must change the infra hash"


def test_find_package_missing():
    with pytest.raises(FileNotFoundError, match="not found"):
        find_package("nonexistent@9.9.9")
