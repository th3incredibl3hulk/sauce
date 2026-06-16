from __future__ import annotations

import json
import subprocess
import sys
import urllib.request
from pathlib import Path

BENCHMARK_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = BENCHMARK_ROOT / "data"
DATA_KB = DATA_DIR / "kb"
DATA_PUBLIC = DATA_DIR / "_public"
DATA_GT = DATA_DIR / "gt"
TASKS_JSONL = DATA_DIR / "tasks.jsonl"
PUBLIC_JSONL = DATA_PUBLIC / "bird_interact_data.jsonl"
GT_JSONL = DATA_GT / "bird_interact_full_gt_kg_testcases_08022.jsonl"
COMBINE_SCRIPT = Path(__file__).resolve().parent / "vendor" / "combine_public_with_gt.py"

HF_BASE = "https://huggingface.co/datasets/birdsql/bird-interact-full/resolve/main"
HF_PUBLIC_FILE = f"{HF_BASE}/bird_interact_data.jsonl"

HF_TEMPLATES = {
    "kb": ["{db}/{db}_kb.jsonl"],
    "column_meaning": ["{db}/{db}_column_meaning_base.json"],
    "schema": ["{db}/{db}_schema.txt"],
}


def _download_public() -> int:
    """Download the public bird_interact_data.jsonl from HuggingFace."""
    if PUBLIC_JSONL.exists():
        print(f"  ✓ public data (already present at {PUBLIC_JSONL})")
        return 0
    DATA_PUBLIC.mkdir(parents=True, exist_ok=True)
    print(f"  ↓ downloading public data from HuggingFace...", end=" ", flush=True)
    try:
        urllib.request.urlretrieve(HF_PUBLIC_FILE, PUBLIC_JSONL)
        print("✓")
        return 0
    except Exception as e:
        print("✗")
        print(f"ERROR: failed to download public data: {e}", file=sys.stderr)
        return 1


def _merge_gt() -> int:
    """Merge public data with ground-truth file using vendored combine script."""
    if not GT_JSONL.exists():
        print(
            f"\nERROR: ground-truth file not found at:\n"
            f"  {GT_JSONL}\n"
            f"\nThis file is shipped with the sauce repo (benchmarks/bird-interact@1.0.0/data/gt/).\n"
            f"If it is missing, run: git pull\n"
            f"If you need to refresh the GT, email bird.bench25@gmail.com with the tag\n"
            f"  [bird-interact-full GT&Test Cases]\n"
            f"and place the received file at the path above.",
            file=sys.stderr,
        )
        return 1

    if TASKS_JSONL.exists():
        print(f"  ✓ tasks.jsonl (already present)")
        return 0

    print(f"  ↓ merging public data with ground truth...", end=" ", flush=True)
    result = subprocess.run(
        [sys.executable, str(COMBINE_SCRIPT), str(PUBLIC_JSONL), str(GT_JSONL), str(TASKS_JSONL)],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0 or "Warning: No GT data found" in result.stdout:
        TASKS_JSONL.unlink(missing_ok=True)
        print("✗")
        print(result.stdout, file=sys.stderr)
        print(result.stderr, file=sys.stderr)
        print("ERROR: merge failed — tasks.jsonl was not produced.", file=sys.stderr)
        return 1
    print("✓")
    return 0


def _read_dbs() -> list[str]:
    dbs: set[str] = set()
    with open(TASKS_JSONL) as f:
        for line in f:
            line = line.strip()
            if line:
                dbs.add(json.loads(line)["selected_database"])
    return sorted(dbs)


def _hf_download(db: str, dest: Path) -> bool:
    dest.mkdir(parents=True, exist_ok=True)
    for file_type, templates in HF_TEMPLATES.items():
        downloaded = False
        for tmpl in templates:
            path = tmpl.format(db=db)
            url = f"{HF_BASE}/{path}"
            filename = Path(path).name
            try:
                urllib.request.urlretrieve(url, dest / filename)
                downloaded = True
                break
            except Exception:
                continue
        if not downloaded:
            return False
    return True


def _kb_present(db: str) -> bool:
    return (DATA_KB / db / f"{db}_kb.jsonl").exists()


def main() -> int:
    # Step 1: download public data file
    print("Step 1/3: public data")
    rc = _download_public()
    if rc != 0:
        return rc

    # Step 2: merge with GT to produce tasks.jsonl
    print("Step 2/3: merge with ground truth")
    rc = _merge_gt()
    if rc != 0:
        return rc

    # Step 3: download per-database KB files
    print("Step 3/3: domain knowledge bases")
    dbs = _read_dbs()
    failures: list[str] = []

    for db in dbs:
        dest = DATA_KB / db
        if _kb_present(db):
            print(f"  ✓ {db} (already present)")
            continue

        print(f"  ↓ {db} (downloading from HuggingFace)...", end=" ", flush=True)
        if _hf_download(db, dest):
            print("✓")
            continue

        print("✗")
        failures.append(db)

    if failures:
        print(
            f"\n{len(failures)} domain(s) could not be downloaded: {', '.join(failures)}\n"
            f"Check network access to huggingface.co or verify the dataset paths.",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
