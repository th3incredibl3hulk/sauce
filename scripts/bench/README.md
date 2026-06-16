# Benchmark CLI

Consolidated ingestion toolkit for all Sauce benchmarks. A single entry point downloads any registered benchmark dataset from HuggingFace and organizes it into a structured, evaluation-ready local directory.

## Quick start

```bash
pip3 install -r scripts/bench/requirements.txt

python3 scripts/bench ingest hotpotqa --limit 500 --seed 42
python3 scripts/bench ingest wixqa
python3 scripts/bench ingest herb
python3 scripts/bench ingest all     # run every registered benchmark
```

## CLI reference

```
python3 scripts/bench ingest <benchmark> [options]
```

| Subcommand | Dataset | Source |
|---|---|---|
| `hotpotqa` | HotpotQA — multi-hop Wikipedia QA | HuggingFace `hotpotqa/hotpot_qa` |
| `wixqa` | WixQA — Wix knowledge-base QA | HuggingFace `Wix/WixQA` |
| `herb` | HERB — Salesforce enterprise benchmark | HuggingFace `Salesforce/HERB` (stdlib HTTP) |
| `all` | Run all benchmarks with their defaults | — |

### Common flags

All benchmarks accept `--output`. HotpotQA also accepts `--limit` and `--seed`.

| Flag | Default | Description |
|---|---|---|
| `--output DIR` | `benchmarks/{Name}/dataset` | Output directory. Relative paths resolve from repo root. |
| `--limit N` | all rows | *(HotpotQA only)* Max QA pairs per config/split. Corpus is derived from the sampled pairs to preserve referential integrity. |
| `--seed S` | `42` | *(HotpotQA only)* Random seed for reproducible stratified sampling. |

### Sampled run into an isolated directory

```bash
python3 scripts/bench ingest hotpotqa --limit 500 --seed 42 \
  --output benchmarks/HotpotQA/dataset_500
```

Before re-running with a different `--limit`, remove the output directory first — the script overwrites files it writes but does not delete stale ones:

```bash
rm -rf benchmarks/HotpotQA/dataset_500
python3 scripts/bench ingest hotpotqa --limit 500 --output benchmarks/HotpotQA/dataset_500
```

---

## Output structure

Every benchmark follows the same layout under its output root:

```
benchmarks/{BenchmarkName}/dataset/
├── corpus/
│   ├── {type}/          # subdirectory per type — only when a type field exists
│   │   └── {slug}.md
│   └── {slug}.md        # flat layout when no type field
├── qa/
│   └── {config}.json
└── slug_to_id.json      # slug → original dataset ID/title
```

### Corpus files (Markdown)

Each document is a Markdown file with YAML frontmatter:

```markdown
---
id: "some-id"
url: "https://..."   # omitted if dataset has no URL field
type: "article"      # omitted if dataset has no type field
---

# Document Title

Document body text…
```

All frontmatter values are serialized with `json.dumps()` to prevent YAML injection.

### QA files (JSON)

Each evaluation config is a JSON array. Minimum fields:

```json
[
  {
    "id": "…",
    "question": "…",
    "answer": "…",
    "type": "…",
    "level": "…",
    "supporting_facts": [{"title": "…", "sent_id": 0}],
    "context_slugs": ["slug-a", "slug-b"]
  }
]
```

`context_slugs` links each QA pair back to its corpus files and is critical for the run phase.

### `slug_to_id.json`

Maps each corpus slug to its original dataset ID or title. Written atomically after all documents succeed — a failed run never leaves a stale mapping.

```json
{
  "barack-obama": "Barack Obama",
  "some-article-slug": "860475a2-…"
}
```

---

## Per-benchmark notes

### HotpotQA

- **Corpus:** Wikipedia snippets extracted from the `distractor` config (gold + distractor paragraphs). Flat layout — no type subdirectories.
- **Slugs:** Derived from article title (`title.lower()` → strip special chars → hyphens).
- **QA configs:** `distractor_train`, `distractor_validation`, `fullwiki_train`, `fullwiki_validation`, `fullwiki_test`.
- **Sampling:** Stratified by `type` × `level` to preserve distribution at any scale.

### WixQA

- **Corpus:** Wix support articles grouped by `article_type` (`article/`, `feature_request/`, `known_issue/`).
- **Slugs:** Extracted from the article URL via `urlparse`.
- **QA configs:** `wixqa_expertwritten` (200 pairs), `wixqa_simulated` (200), `wixqa_synthetic` (6,221).
- **No sampling support** — no `type`/`level` fields in QA pairs.

### HERB

- **Corpus:** Six artifact types across 30 synthetic enterprise products — `slack/`, `documents/`, `meeting_transcripts/`, `meeting_chats/`, `urls/`, `prs/`.
- **Slugs:** Artifact `id` field. PR IDs are product-prefixed (`{product}_{number}`) for global uniqueness.
- **QA files:** `answerable.json` (~815 pairs) and `unanswerable.json` (~699 questions).
- **No third-party HTTP library** — uses `urllib.request` with exponential-backoff retries.
- **`slug_to_id.json` key format:** `"{type}/{id}"` (e.g. `"slack/20260609-0-d019a"`).

---

## Package structure

```
scripts/bench/
├── __init__.py
├── __main__.py          # entry point — sys.path bootstrap
├── cli.py               # argparse tree + dispatch
├── common.py            # shared: REPO_ROOT, configure_logging, fetch_json, write_slug_to_id
├── requirements.txt
└── benchmarks/
    ├── __init__.py      # REGISTRY dict
    ├── base.py          # BenchmarkBase ABC
    ├── hotpotqa.py
    ├── wixqa.py
    └── herb.py
```

### `common.py` — shared utilities

| Symbol | Purpose |
|---|---|
| `REPO_ROOT` | Repo root resolved from `__file__` — import this instead of recomputing per adapter |
| `PROGRESS_INTERVAL` | `500` — log every N rows |
| `configure_logging()` | Standard log format; safe to call multiple times |
| `fm_value(v)` | `json.dumps(v)` — frontmatter value serialization |
| `fetch_json(url, retries, timeout)` | `urllib.request` fetch with exponential backoff |
| `write_slug_to_id(mapping, dest, atomic)` | Write `slug_to_id.json`; `atomic=True` uses `.tmp` rename |

---

## Adding a new benchmark

1. **Create** `scripts/bench/benchmarks/{name}.py` implementing `BenchmarkBase`:

```python
from ..common import REPO_ROOT, PROGRESS_INTERVAL, write_slug_to_id
from .base import BenchmarkBase
import logging
log = logging.getLogger(__name__)

DEFAULT_DATASET_ROOT = REPO_ROOT / "benchmarks" / "{Name}" / "dataset"

class MyBenchmark(BenchmarkBase):
    name = "{name}"           # becomes the CLI subcommand
    description = "One-liner shown in --help."

    def add_arguments(self, parser):
        parser.add_argument("--output", type=Path, default=None, metavar="DIR",
            help=f"Output directory (default: {DEFAULT_DATASET_ROOT}).")
        # add --limit, --seed, or any benchmark-specific flags here

    def ingest(self, args):
        dataset_root = args.output or DEFAULT_DATASET_ROOT
        # ... ingestion logic ...
```

2. **Register** it in `scripts/bench/benchmarks/__init__.py` — one import, one entry:

```python
from .mybenchmark import MyBenchmark

REGISTRY = {b.name: b for b in [
    HotpotQABenchmark(),
    WixQABenchmark(),
    HerbBenchmark(),
    MyBenchmark(),        # ← add here
]}
```

3. **Verify:**

```bash
python3 scripts/bench ingest --help          # new benchmark appears in the list
python3 scripts/bench ingest {name} --help   # flags look correct
python3 scripts/bench ingest {name} --output /tmp/test
```

---

## Verification checklist

After ingestion:

1. `ls benchmarks/{Name}/dataset/corpus/` — expected files/subdirectories present
2. Spot-check a Markdown file — frontmatter correct, title and body present
3. `slug_to_id.json` entry count matches corpus file count:
   ```bash
   python3 -c "import json; print(len(json.load(open('benchmarks/{Name}/dataset/slug_to_id.json'))))"
   ```
4. QA JSON files have expected row counts
5. If `--limit` was used: `context_slugs` in QA records resolve to actual files in `corpus/`
