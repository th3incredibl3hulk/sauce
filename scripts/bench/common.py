"""Shared utilities for all benchmark adapters."""
from __future__ import annotations

import json
import logging
import time
import urllib.request
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Repo root — resolved relative to this file:
#   scripts/bench/common.py → scripts/bench → scripts → repo root
# ---------------------------------------------------------------------------
REPO_ROOT: Path = Path(__file__).resolve().parent.parent.parent

PROGRESS_INTERVAL: int = 500

_LOG_FORMAT = "%(asctime)s  %(levelname)-8s  %(message)s"
_LOG_DATEFMT = "%H:%M:%S"


def configure_logging(level: int = logging.INFO) -> None:
    """Configure the root logger to the standard benchmark format.

    Safe to call multiple times — ``basicConfig`` is a no-op after the first
    call, so standalone scripts that already configured logging are unaffected.
    """
    logging.basicConfig(level=level, format=_LOG_FORMAT, datefmt=_LOG_DATEFMT)


def fm_value(v: Any) -> str:
    """Serialize *v* as a YAML frontmatter value via ``json.dumps``.

    Using ``json.dumps`` for all frontmatter values prevents YAML injection
    from special characters in titles, URLs, or other free-text fields.
    """
    return json.dumps(v)


def fetch_json(url: str, retries: int = 3, timeout: int = 60) -> Any:
    """Fetch *url* and return the parsed JSON body.

    Uses ``urllib.request`` (stdlib only) — no third-party HTTP library —
    so this remains safe to call from HERB without introducing an optional
    dependency.

    Retries up to *retries* times with exponential back-off (1 s, 2 s, 4 s …).
    Raises ``RuntimeError`` after all retries are exhausted.
    """
    _log = logging.getLogger(__name__)
    headers = {"User-Agent": "sauce-benchmark-ingest/1.0"}
    req = urllib.request.Request(url, headers=headers)
    delay = 1
    last_exc: Exception | None = None
    for attempt in range(retries):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
            if attempt < retries - 1:
                _log.warning(
                    "Fetch failed (%s) — retry in %ds: %s",
                    type(exc).__name__,
                    delay,
                    url,
                )
                time.sleep(delay)
                delay *= 2
    raise RuntimeError(
        f"Failed to fetch {url} after {retries} attempts"
    ) from last_exc


def write_slug_to_id(
    slug_to_id: dict[str, str],
    dest: Path,
    *,
    atomic: bool = True,
) -> None:
    """Write *slug_to_id* to *dest* as pretty-printed JSON.

    When *atomic* is ``True`` (default) writes to a ``.tmp`` sibling first
    then renames, matching the pattern in ``download_herb.py``.  Pass
    ``atomic=False`` to write directly, matching HotpotQA and WixQA behaviour.
    """
    payload = json.dumps(slug_to_id, ensure_ascii=False, indent=2)
    if atomic:
        tmp = dest.with_suffix(".json.tmp")
        tmp.write_text(payload, encoding="utf-8")
        tmp.rename(dest)
    else:
        dest.write_text(payload, encoding="utf-8")
