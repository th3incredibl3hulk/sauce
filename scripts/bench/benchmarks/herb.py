"""HERB benchmark adapter."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

from ..common import PROGRESS_INTERVAL, REPO_ROOT, fetch_json, write_slug_to_id
from .base import BenchmarkBase

import logging
log = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

HF_BASE = "https://huggingface.co/datasets/Salesforce/HERB/resolve/main"
HF_TREE_API = "https://huggingface.co/api/datasets/Salesforce/HERB/tree/main"
GH_API = "https://api.github.com/repos/SalesforceAIResearch/HERB/contents"

DEFAULT_DATASET_ROOT = REPO_ROOT / "benchmarks" / "external" / "herb" / "dataset"

METADATA_FILES = ["customers_data.json", "employee.json", "salesforce_team.json"]

# ---------------------------------------------------------------------------
# Product discovery
# ---------------------------------------------------------------------------


def list_products() -> list[str]:
    """Return a sorted list of product names via the HuggingFace tree API.

    Falls back to the GitHub contents API if HuggingFace is unreachable.
    """
    try:
        items = fetch_json(HF_TREE_API + "/products", timeout=10)
        names = sorted(
            Path(item["path"]).stem
            for item in items
            if item.get("type") == "file" and item["path"].endswith(".json")
        )
        log.info("Discovered %d products via HuggingFace tree API", len(names))
        return names
    except Exception as exc:  # noqa: BLE001
        log.warning("HF tree API failed (%s) — falling back to GitHub API", exc)

    items = fetch_json(GH_API + "/products", timeout=10)
    names = sorted(
        item["name"].removesuffix(".json")
        for item in items
        if item.get("type") == "file" and item["name"].endswith(".json")
    )
    log.info("Discovered %d products via GitHub API", len(names))
    return names


# ---------------------------------------------------------------------------
# Metadata
# ---------------------------------------------------------------------------


def download_metadata(out_dir: Path) -> None:
    """Download the three reference metadata files verbatim to metadata/."""
    meta_dir = out_dir / "metadata"
    meta_dir.mkdir(parents=True, exist_ok=True)
    for name in METADATA_FILES:
        url = f"{HF_BASE}/metadata/{name}"
        log.info("Fetching metadata: %s", name)
        data = fetch_json(url)
        dest = meta_dir / name
        dest.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        log.info("  Wrote %s", dest.relative_to(out_dir.parent))


# ---------------------------------------------------------------------------
# Markdown builders — one per artifact type
# ---------------------------------------------------------------------------


def _truncate_title(text: str, max_len: int = 80) -> str:
    text = text.strip()
    if len(text) <= max_len:
        return text
    truncated = text[:max_len]
    last_space = truncated.rfind(" ")
    return truncated[:last_space] if last_space > 0 else truncated


def build_slack_md(msg: dict, product: str) -> str:
    user = msg.get("Message", {}).get("User", {})
    channel = msg.get("Channel", {})
    text = (user.get("text") or "").strip()
    title = _truncate_title(text) if text else (msg.get("id") or "")
    fm = "\n".join([
        "---",
        f"id: {json.dumps(msg.get('id', ''))}",
        f"product: {json.dumps(product)}",
        'type: "slack"',
        f"channel: {json.dumps(channel.get('name', ''))}",
        f"channel_id: {json.dumps(channel.get('channelID', ''))}",
        f"user_id: {json.dumps(user.get('userId', ''))}",
        f"timestamp: {json.dumps(user.get('timestamp', ''))}",
        "---",
    ])
    return f"{fm}\n\n# {title}\n\n{text}\n"


def build_document_md(doc: dict, product: str) -> str:
    doc_id = doc.get("id", "")
    title = doc_id.replace("_", " ").title()
    content = (doc.get("content") or "").strip()
    fm = "\n".join([
        "---",
        f"id: {json.dumps(doc_id)}",
        f"product: {json.dumps(product)}",
        f"type: {json.dumps(doc.get('type', ''))}",
        f"author: {json.dumps(doc.get('author', ''))}",
        f"date: {json.dumps(doc.get('date', ''))}",
        f"document_link: {json.dumps(doc.get('document_link', ''))}",
        "---",
    ])
    return f"{fm}\n\n# {title}\n\n{content}\n"


def build_meeting_transcript_md(mt: dict, product: str) -> str:
    mt_id = mt.get("id", "")
    transcript = (mt.get("transcript") or "").strip()
    fm = "\n".join([
        "---",
        f"id: {json.dumps(mt_id)}",
        f"product: {json.dumps(product)}",
        'type: "meeting_transcript"',
        f"document_type: {json.dumps(mt.get('document_type', ''))}",
        f"date: {json.dumps(mt.get('date', ''))}",
        f"participants: {json.dumps(mt.get('participants') or [])}",
        "---",
    ])
    return f"{fm}\n\n# Meeting: {mt_id}\n\n{transcript}\n"


def build_meeting_chat_md(mc: dict, product: str) -> str:
    mc_id = mc.get("id", "")
    text = (mc.get("text") or "").strip()
    fm = "\n".join([
        "---",
        f"id: {json.dumps(mc_id)}",
        f"product: {json.dumps(product)}",
        'type: "meeting_chat"',
        "---",
    ])
    return f"{fm}\n\n# Chat: {mc_id}\n\n{text}\n"


def build_url_md(url_entry: dict, product: str) -> str:
    url_id = url_entry.get("id", "")
    description = (url_entry.get("description") or "").strip()
    fm = "\n".join([
        "---",
        f"id: {json.dumps(url_id)}",
        f"product: {json.dumps(product)}",
        'type: "url"',
        f"link: {json.dumps(url_entry.get('link', ''))}",
        "---",
    ])
    return f"{fm}\n\n# {description}\n\n{description}\n"


def build_pr_md(pr: dict, product: str) -> str:
    number = str(pr.get("number", ""))
    # PR numbers are product-scoped (1, 2, 3…); prefix with product name for
    # global uniqueness across the 30-product corpus.
    artifact_id = f"{product.lower()}_{number}"
    title = (pr.get("title") or "").strip()
    summary = (pr.get("summary") or "").strip()
    reviews = pr.get("reviews") or []
    bullets = [
        f"- **{r.get('user', {}).get('login', 'unknown')}** ({r.get('state', '')}): {r['comment'].strip()}"
        for r in reviews
        if (r.get("comment") or "").strip()
    ]
    body = summary + ("\n\n## Reviews\n\n" + "\n".join(bullets) if bullets else "")
    fm = "\n".join([
        "---",
        f"id: {json.dumps(artifact_id)}",
        f"product: {json.dumps(product)}",
        'type: "pr"',
        f"number: {json.dumps(number)}",
        f"state: {json.dumps(pr.get('state', ''))}",
        f"merged: {json.dumps(str(pr.get('merged', '')))}",
        f"author: {json.dumps(pr.get('user', {}).get('login', ''))}",
        f"created_at: {json.dumps(pr.get('created_at', ''))}",
        f"link: {json.dumps(pr.get('link', ''))}",
        "---",
    ])
    return f"{fm}\n\n# {title}\n\n{body}\n"


# ---------------------------------------------------------------------------
# Dispatch table
# ---------------------------------------------------------------------------

TYPE_BUILDERS: dict[str, tuple] = {
    "slack":               (build_slack_md,              lambda m, _: m.get("id", "")),
    "documents":           (build_document_md,           lambda d, _: d.get("id", "")),
    "meeting_transcripts": (build_meeting_transcript_md, lambda t, _: t.get("id", "")),
    "meeting_chats":       (build_meeting_chat_md,       lambda c, _: c.get("id", "")),
    "urls":                (build_url_md,                lambda u, _: u.get("id", "")),
    # PR numbers are product-scoped — prefix with product name for global uniqueness.
    "prs":                 (build_pr_md,                 lambda p, prod: f"{prod.lower()}_{p.get('number', '')}"),
}

# ---------------------------------------------------------------------------
# Core writers
# ---------------------------------------------------------------------------


def write_artifact(
    artifact_type: str,
    artifact_id: str,
    content_md: str,
    out_dir: Path,
    slug_to_id: dict[str, str],
    seen_ids: dict[str, str],
    product: str,
) -> bool:
    """Write one corpus artifact to disk. Returns True if written, False if skipped."""
    if not artifact_id:
        log.warning(
            "Empty artifact ID for type=%s product=%s — skipping", artifact_type, product
        )
        return False

    key = f"{artifact_type}/{artifact_id}"
    if key in seen_ids:
        log.warning(
            "Duplicate %s id=%r (first seen in product %r) — skipping from %r",
            artifact_type,
            artifact_id,
            seen_ids[key],
            product,
        )
        return False

    dest_dir = out_dir / "corpus" / artifact_type
    dest_dir.mkdir(parents=True, exist_ok=True)
    (dest_dir / f"{artifact_id}.md").write_text(content_md, encoding="utf-8")

    seen_ids[key] = product
    slug_to_id[key] = artifact_id
    return True


def download_corpus(product_cache: dict[str, dict], out_dir: Path) -> dict[str, str]:
    """Write all corpus artifacts from the cached product data.

    Returns the slug → id mapping (key = ``"{type}/{id}"``, value = id).
    """
    slug_to_id: dict[str, str] = {}
    seen_ids: dict[str, str] = {}
    written = 0
    skipped = 0
    total = 0

    for product, data in product_cache.items():
        for artifact_type, (builder_fn, id_fn) in TYPE_BUILDERS.items():
            for artifact in (data.get(artifact_type) or []):
                total += 1
                artifact_id = id_fn(artifact, product)
                content_md = builder_fn(artifact, product)
                if write_artifact(
                    artifact_type, artifact_id, content_md, out_dir,
                    slug_to_id, seen_ids, product,
                ):
                    written += 1
                else:
                    skipped += 1

                if total % PROGRESS_INTERVAL == 0:
                    log.info(
                        "  [%6d processed]  written: %d  skipped: %d  (product: %s / %s)",
                        total,
                        written,
                        skipped,
                        product,
                        artifact_type,
                    )

    log.info("  [%6d processed]  written: %d  skipped: %d", total, written, skipped)
    log.info("Corpus done. Written: %d  Skipped: %d", written, skipped)
    return slug_to_id


def download_qa(product_cache: dict[str, dict], out_dir: Path) -> None:
    """Aggregate QA pairs from all products and write answerable/unanswerable JSON."""
    qa_dir = out_dir / "qa"
    qa_dir.mkdir(parents=True, exist_ok=True)

    answerable: list[dict] = []
    unanswerable: list[dict] = []

    for product, data in product_cache.items():
        for q in (data.get("answerable_questions") or []):
            answerable.append({"product": product, **q})
        for q in (data.get("unanswerable_questions") or []):
            if isinstance(q, str):
                unanswerable.append({"product": product, "question": q})
            else:
                unanswerable.append({"product": product, **q})

    (qa_dir / "answerable.json").write_text(
        json.dumps(answerable, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    log.info("Wrote %d answerable QA pairs -> qa/answerable.json", len(answerable))

    (qa_dir / "unanswerable.json").write_text(
        json.dumps(unanswerable, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    log.info("Wrote %d unanswerable questions -> qa/unanswerable.json", len(unanswerable))


# ---------------------------------------------------------------------------
# Benchmark adapter
# ---------------------------------------------------------------------------


class HerbBenchmark(BenchmarkBase):
    name = "herb"
    description = "HERB — Salesforce heterogeneous enterprise benchmark (stdlib HTTP only)."

    def add_arguments(self, parser: argparse.ArgumentParser) -> None:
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

        download_metadata(dataset_root)

        products = list_products()
        log.info("Fetching %d product JSON files...", len(products))
        product_cache: dict[str, dict] = {}
        for i, product in enumerate(products, 1):
            log.info("  [%2d/%2d] %s", i, len(products), product)
            product_cache[product] = fetch_json(f"{HF_BASE}/products/{product}.json")

        slug_to_id = download_corpus(product_cache, dataset_root)

        write_slug_to_id(slug_to_id, dataset_root / "slug_to_id.json", atomic=True)
        log.info("Wrote slug_to_id.json with %d entries", len(slug_to_id))

        download_qa(product_cache, dataset_root)

        log.info("All done.")
