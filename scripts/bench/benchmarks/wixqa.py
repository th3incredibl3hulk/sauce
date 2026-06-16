"""WixQA benchmark adapter."""
from __future__ import annotations

import argparse
import json
import random
from pathlib import Path
from urllib.parse import urlparse

from datasets import load_dataset

from ..common import PROGRESS_INTERVAL, REPO_ROOT, write_slug_to_id
from .base import BenchmarkBase

import logging
log = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

DATASET_ID = "Wix/WixQA"
DEFAULT_DATASET_ROOT = REPO_ROOT / "benchmarks" / "external" / "wixQA" / "dataset"

CORPUS_CONFIG = "wix_kb_corpus"
QA_CONFIGS = [
    "wixqa_expertwritten",
    "wixqa_simulated",
    "wixqa_synthetic",
]

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def extract_slug(url: str) -> str:
    """Return the last path segment of *url* with query strings stripped.

    Examples::
        "https://support.wix.com/en/article/some-title"        -> "some-title"
        "https://support.wix.com/en/article/some-title?lang=en" -> "some-title"
        "https://support.wix.com/en/article/some-title/"        -> "some-title"
    """
    parsed = urlparse(url)
    path = parsed.path.rstrip("/")
    if not path:
        return ""
    return path.split("/")[-1]


def build_markdown(article: dict) -> str:
    """Serialize one corpus article to Markdown with YAML frontmatter."""
    fm = "\n".join([
        "---",
        f'id: {json.dumps(article["id"])}',
        f'url: {json.dumps(article["url"])}',
        f'type: {json.dumps(article["article_type"])}',
        "---",
    ])
    title = article.get("title") or ""
    contents = (article.get("contents") or "").strip()
    return f"{fm}\n\n# {title}\n\n{contents}\n"


def simple_sample(rows: list, limit: int, rng: random.Random) -> list:
    """Return up to *limit* rows in a reproducible random order."""
    if limit >= len(rows):
        return rows
    return rng.sample(rows, limit)


def download_corpus(
    dataset,
    out_dir: Path,
    required_ids: set[str] | None = None,
) -> tuple[dict[str, str], dict[str, str]]:
    """Write corpus articles as Markdown files grouped by article_type.

    When *required_ids* is provided only articles whose ``id`` is in that set
    are written — used to keep the corpus aligned with a sampled QA set.

    Returns ``(slug_to_id, id_to_slug)``.  Duplicate or un-parseable slugs
    are skipped with a warning.
    """
    slug_to_id: dict[str, str] = {}
    id_to_slug: dict[str, str] = {}
    seen_slugs: dict[str, str] = {}
    skipped = 0
    total = len(dataset)
    log.info("Corpus: %d articles to process", total)

    for i, article in enumerate(dataset):
        article_id = article["id"]

        if required_ids is not None and article_id not in required_ids:
            continue

        url = article.get("url") or ""
        slug = extract_slug(url)

        if not slug:
            log.warning(
                "Article id=%s has no extractable slug from url=%r — skipping",
                article_id,
                url,
            )
            skipped += 1
            continue

        if slug in seen_slugs:
            log.warning(
                "Duplicate slug %r: keeping id=%s, skipping id=%s",
                slug,
                seen_slugs[slug],
                article_id,
            )
            skipped += 1
            continue

        article_type = article.get("article_type") or "article"
        dest_dir = out_dir / "corpus" / article_type
        dest_dir.mkdir(parents=True, exist_ok=True)
        (dest_dir / f"{slug}.md").write_text(build_markdown(article), encoding="utf-8")

        seen_slugs[slug] = article_id
        slug_to_id[slug] = article_id
        id_to_slug[article_id] = slug

        if (i + 1) % PROGRESS_INTERVAL == 0 or (i + 1) == total:
            pct = (i + 1) / total * 100
            log.info(
                "  [%5d/%d] %5.1f%%  written: %d  skipped: %d",
                i + 1,
                total,
                pct,
                len(slug_to_id),
                skipped,
            )

    log.info("Corpus done. Written: %d  Skipped: %d", len(slug_to_id), skipped)
    return slug_to_id, id_to_slug


def write_qa(
    config_name: str,
    rows: list,
    out_dir: Path,
    id_to_slug: dict[str, str],
) -> None:
    """Write pre-sampled QA rows as a JSON array.

    Each record includes ``context_slugs`` derived from ``article_ids`` via
    *id_to_slug* — slugs for articles that were skipped or had no valid URL
    are omitted silently.
    """
    qa_dir = out_dir / "qa"
    qa_dir.mkdir(parents=True, exist_ok=True)
    dest = qa_dir / f"{config_name}.json"

    records = [
        {
            "question": row["question"],
            "answer": row["answer"],
            "article_ids": list(row["article_ids"]),
            "context_slugs": [
                id_to_slug[aid]
                for aid in row["article_ids"]
                if aid in id_to_slug
            ],
        }
        for row in rows
    ]
    dest.write_text(json.dumps(records, ensure_ascii=False, indent=2), encoding="utf-8")
    log.info("  Wrote %d QA pairs -> %s", len(records), dest.relative_to(out_dir.parent))


# ---------------------------------------------------------------------------
# Benchmark adapter
# ---------------------------------------------------------------------------


class WixQABenchmark(BenchmarkBase):
    name = "wixqa"
    description = "WixQA — Wix knowledge-base Q&A (HuggingFace datasets)."

    def add_arguments(self, parser: argparse.ArgumentParser) -> None:
        parser.add_argument(
            "--limit",
            type=int,
            default=None,
            metavar="N",
            help=(
                "Max QA pairs per config. "
                "Corpus is derived from sampled pairs so referential integrity is preserved."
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
        if args.output is None:
            dataset_root = DEFAULT_DATASET_ROOT
        elif args.output.is_absolute():
            dataset_root = args.output
        else:
            dataset_root = REPO_ROOT / args.output

        log.info("Output root: %s", dataset_root)
        dataset_root.mkdir(parents=True, exist_ok=True)

        rng = random.Random(args.seed)

        # ------------------------------------------------------------------
        # Pass 1 — load QA configs, sample, collect required article IDs
        # ------------------------------------------------------------------
        sampled_qa: dict[str, list] = {}
        required_ids: set[str] = set()

        for config_name in QA_CONFIGS:
            log.info("Loading QA config: %s", config_name)
            ds = load_dataset(DATASET_ID, config_name, split="train", trust_remote_code=False)
            rows = list(ds)
            if args.limit is not None:
                rows = simple_sample(rows, args.limit, rng)
                log.info("  Sampled %d / %d rows (seed=%d)", len(rows), len(ds), args.seed)
            sampled_qa[config_name] = rows
            for row in rows:
                required_ids.update(row["article_ids"])

        # ------------------------------------------------------------------
        # Pass 2 — load corpus, filter to required IDs, write markdown
        # ------------------------------------------------------------------
        log.info("Loading corpus config: %s", CORPUS_CONFIG)
        corpus_ds = load_dataset(
            DATASET_ID, CORPUS_CONFIG, split="train", trust_remote_code=False
        )
        filter_ids = required_ids if args.limit is not None else None
        slug_to_id, id_to_slug = download_corpus(corpus_ds, dataset_root, required_ids=filter_ids)

        write_slug_to_id(slug_to_id, dataset_root / "slug_to_id.json", atomic=False)
        log.info("Wrote slug_to_id.json with %d entries", len(slug_to_id))

        # ------------------------------------------------------------------
        # Pass 3 — write QA JSON from pre-sampled rows with context_slugs
        # ------------------------------------------------------------------
        for config_name, rows in sampled_qa.items():
            write_qa(config_name, rows, dataset_root, id_to_slug)

        log.info("All done.")
