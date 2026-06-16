"""HotpotQA benchmark adapter."""
from __future__ import annotations

import argparse
import json
import random
import re
from collections import defaultdict
from pathlib import Path

from datasets import load_dataset

from ..common import PROGRESS_INTERVAL, REPO_ROOT, write_slug_to_id
from .base import BenchmarkBase

import logging
log = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

DATASET_ID = "hotpotqa/hotpot_qa"
DEFAULT_DATASET_ROOT = REPO_ROOT / "benchmarks" / "external" / "HotpotQA" / "dataset"

# Config to extract the corpus from — distractor includes gold + distractor
# paragraphs (broader coverage than fullwiki which has gold paragraphs only).
CORPUS_CONFIG = "distractor"
CORPUS_SPLITS = ["train", "validation"]

# All configs × splits to emit as QA files
QA_CONFIGS: list[tuple[str, str]] = [
    ("distractor", "train"),
    ("distractor", "validation"),
    ("fullwiki", "train"),
    ("fullwiki", "validation"),
    ("fullwiki", "test"),
]

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def title_to_slug(title: str) -> str:
    """Derive a filesystem-safe slug from a Wikipedia article title.

    Examples::
        "Barack Obama"       -> "barack-obama"
        "List of U.S. states" -> "list-of-us-states"
        "Wikipedia: About"   -> "wikipedia-about"
    """
    slug = title.lower()
    slug = re.sub(r"[^\w\s-]", "", slug)   # strip special chars
    slug = re.sub(r"[\s_]+", "-", slug)    # spaces/underscores → hyphens
    return slug.strip("-")


def build_markdown(title: str, sentences: list[str]) -> str:
    """Serialize one Wikipedia snippet to Markdown with YAML frontmatter."""
    fm = "\n".join([
        "---",
        f"id: {json.dumps(title)}",
        'type: "wikipedia"',
        "---",
    ])
    body = " ".join(sentences).strip()
    return f"{fm}\n\n# {title}\n\n{body}\n"


def stratified_sample(rows: list, limit: int, rng: random.Random) -> list:
    """Return up to *limit* rows, preserving the type × level distribution.

    Buckets by (type, level), draws proportionally from each bucket, then
    fills any remainder from the largest buckets so the total is exactly
    ``min(limit, len(rows))``.
    """
    if limit >= len(rows):
        return rows

    buckets: dict[tuple, list] = defaultdict(list)
    for row in rows:
        key = (row.get("type", ""), row.get("level", ""))
        buckets[key].append(row)

    allocations: dict[tuple, int] = {}
    remaining = limit
    for key, bucket in sorted(buckets.items()):
        alloc = max(1, round(limit * len(bucket) / len(rows)))
        alloc = min(alloc, len(bucket), remaining)
        allocations[key] = alloc
        remaining -= alloc

    if remaining > 0:
        for key in sorted(buckets, key=lambda k: -len(buckets[k])):
            extra = min(remaining, len(buckets[key]) - allocations[key])
            if extra > 0:
                allocations[key] += extra
                remaining -= extra
            if remaining == 0:
                break

    sampled: list = []
    for key, bucket in buckets.items():
        n = allocations.get(key, 0)
        sampled.extend(rng.sample(bucket, n))

    rng.shuffle(sampled)
    return sampled


def collect_required_slugs(sampled: dict[tuple[str, str], list]) -> set[str]:
    """Return the set of corpus slugs referenced by all sampled QA rows."""
    slugs: set[str] = set()
    for rows in sampled.values():
        for row in rows:
            for title in row["context"]["title"]:
                slug = title_to_slug(title)
                if slug:
                    slugs.add(slug)
    return slugs


def extract_corpus(
    out_dir: Path,
    required_slugs: set[str] | None,
) -> dict[str, str]:
    """Extract unique Wikipedia snippets and write as Markdown files.

    When *required_slugs* is provided only those slugs are written — keeps
    the corpus tight when QA pairs have been sampled.

    Returns the slug → title mapping (slug_to_id).
    Documents are deduplicated by title — first occurrence wins.
    """
    corpus_dir = out_dir / "corpus"
    corpus_dir.mkdir(parents=True, exist_ok=True)

    slug_to_id: dict[str, str] = {}
    seen_slugs: dict[str, str] = {}
    written = 0
    skipped = 0
    rows_processed = 0

    for split in CORPUS_SPLITS:
        log.info("Loading corpus source: %s / %s", CORPUS_CONFIG, split)
        ds = load_dataset(DATASET_ID, CORPUS_CONFIG, split=split, trust_remote_code=False)
        total_rows = len(ds)
        log.info("  %d rows to scan for corpus documents", total_rows)

        for row in ds:
            titles = row["context"]["title"]
            sentences_list = row["context"]["sentences"]

            for title, sentences in zip(titles, sentences_list):
                if not title:
                    log.warning(
                        "Empty title in row id=%s — skipping document", row["id"]
                    )
                    skipped += 1
                    continue

                slug = title_to_slug(title)
                if not slug:
                    log.warning(
                        "Could not derive slug from title=%r (row id=%s) — skipping",
                        title,
                        row["id"],
                    )
                    skipped += 1
                    continue

                if slug in seen_slugs:
                    continue

                if required_slugs is not None and slug not in required_slugs:
                    continue

                (corpus_dir / f"{slug}.md").write_text(
                    build_markdown(title, sentences), encoding="utf-8"
                )
                seen_slugs[slug] = title
                slug_to_id[slug] = title
                written += 1

            rows_processed += 1
            if rows_processed % PROGRESS_INTERVAL == 0 or rows_processed == total_rows:
                pct = rows_processed / total_rows * 100
                log.info(
                    "  [%6d/%d] %5.1f%%  unique docs written: %d  skipped: %d",
                    rows_processed,
                    total_rows,
                    pct,
                    written,
                    skipped,
                )

    log.info("Corpus done. Unique docs written: %d  Skipped: %d", written, skipped)
    return slug_to_id


def rows_to_records(rows: list) -> list[dict]:
    """Convert raw dataset rows to the QA record format."""
    records = []
    for row in rows:
        context_slugs = [
            title_to_slug(t) for t in row["context"]["title"] if title_to_slug(t)
        ]
        records.append({
            "id": row["id"],
            "question": row["question"],
            "answer": row["answer"],
            "type": row["type"],
            "level": row["level"],
            "supporting_facts": [
                {"title": t, "sent_id": s}
                for t, s in zip(
                    row["supporting_facts"]["title"],
                    row["supporting_facts"]["sent_id"],
                )
            ],
            "context_slugs": context_slugs,
        })
    return records


def write_qa(config: str, split: str, rows: list, out_dir: Path) -> None:
    """Write pre-sampled QA rows for one config+split as a JSON array."""
    qa_dir = out_dir / "qa"
    qa_dir.mkdir(parents=True, exist_ok=True)
    records = rows_to_records(rows)
    dest = qa_dir / f"{config}_{split}.json"
    dest.write_text(json.dumps(records, ensure_ascii=False, indent=2), encoding="utf-8")
    log.info("  Wrote %d QA pairs -> %s", len(records), dest.relative_to(out_dir.parent))


# ---------------------------------------------------------------------------
# Benchmark adapter
# ---------------------------------------------------------------------------


class HotpotQABenchmark(BenchmarkBase):
    name = "hotpotqa"
    description = "HotpotQA — multi-hop QA from Wikipedia (HuggingFace datasets)."

    def add_arguments(self, parser: argparse.ArgumentParser) -> None:
        parser.add_argument(
            "--limit",
            type=int,
            default=None,
            metavar="N",
            help=(
                "Max QA pairs to keep per config/split. "
                "Sampled proportionally across question type × difficulty level. "
                "Omit to ingest the full dataset."
            ),
        )
        parser.add_argument(
            "--seed",
            type=int,
            default=42,
            help="Random seed for reproducible sampling (default: 42).",
        )
        parser.add_argument(
            "--output",
            type=Path,
            default=None,
            metavar="DIR",
            help=(
                f"Output directory (default: {DEFAULT_DATASET_ROOT}). "
                "Relative paths are resolved from the repo root."
            ),
        )

    def ingest(self, args: argparse.Namespace) -> None:
        rng = random.Random(args.seed)

        if args.output is None:
            dataset_root = DEFAULT_DATASET_ROOT
        elif args.output.is_absolute():
            dataset_root = args.output
        else:
            dataset_root = REPO_ROOT / args.output

        if args.limit is not None:
            log.info(
                "Sampling mode: up to %d QA pairs per config/split (seed=%d)",
                args.limit,
                args.seed,
            )
        else:
            log.info("Full-dataset mode (no --limit specified)")

        log.info("Output root: %s", dataset_root)
        dataset_root.mkdir(parents=True, exist_ok=True)

        # Pass 1 — load and optionally sample QA rows for every config × split
        log.info("Pass 1 — loading QA splits and sampling rows")
        sampled: dict[tuple[str, str], list] = {}
        for config, split in QA_CONFIGS:
            log.info("  Loading QA: %s / %s", config, split)
            ds = load_dataset(DATASET_ID, config, split=split, trust_remote_code=False)
            rows = list(ds)
            if args.limit is not None:
                rows = stratified_sample(rows, args.limit, rng)
                log.info("  Sampled %d / %d rows", len(rows), len(ds))
            sampled[(config, split)] = rows

        # Pass 2 — collect corpus slugs required by sampled pairs
        required_slugs: set[str] | None = None
        if args.limit is not None:
            required_slugs = collect_required_slugs(sampled)
            log.info(
                "Pass 1 done. %d unique corpus slugs required by sampled QA pairs",
                len(required_slugs),
            )

        # Pass 3 — extract corpus (filtered when sampling)
        log.info("Pass 2 — extracting corpus")
        slug_to_id = extract_corpus(dataset_root, required_slugs)

        write_slug_to_id(slug_to_id, dataset_root / "slug_to_id.json", atomic=False)
        log.info("Wrote slug_to_id.json with %d entries", len(slug_to_id))

        # Pass 4 — write QA files from already-sampled rows
        log.info("Pass 3 — writing QA files")
        for config, split in QA_CONFIGS:
            write_qa(config, split, sampled[(config, split)], dataset_root)

        log.info("All done.")
