"""Entry point for `python3 scripts/bench ...`.

When invoked as ``python3 scripts/bench`` Python runs this file without
package context, which breaks relative imports.  We add the ``scripts/``
directory to ``sys.path`` first so that ``bench`` is importable as a proper
package, making all internal relative imports work correctly.
"""
import sys
from pathlib import Path

_scripts = Path(__file__).resolve().parent.parent
if str(_scripts) not in sys.path:
    sys.path.insert(0, str(_scripts))

from bench.cli import run  # noqa: E402 — must follow sys.path setup

sys.exit(run())
