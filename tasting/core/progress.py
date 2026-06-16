"""Live progress reporting for the ``tasting run`` loop.

CLI-only, additive, and defensive: a progress UI must never crash a run.
Two backends are provided behind one :class:`ProgressTracker` interface:

* ``rich`` backend — a live spinner + per-task line + running tally, used when
  ``rich`` is importable AND stdout is a TTY AND progress is not disabled.
* plain backend — informative ``[i/total] ...`` lines via ``typer.echo`` /
  ``print``. Used for non-tty (CI, piped) runs, when ``rich`` is missing, or
  when the operator opts out.

Opt-out:
* ``--quiet`` flag on ``tasting run`` (threaded through as ``quiet=True``), or
* ``TASTING_NO_PROGRESS=1`` (or ``true``/``yes``) in the environment.

Both force the plain backend into a minimal mode that still prints per-task
completion lines and the final summary, so logs stay useful but uncluttered.

The tracker is concurrency-safe: ``task_done`` may be called from worker
threads (``--workers > 1``), so tally mutation is guarded by a lock.
"""

from __future__ import annotations

import os
import sys
import threading
import time
from dataclasses import dataclass, field


_DISABLE_ENV = "TASTING_NO_PROGRESS"


def _env_disabled() -> bool:
    val = os.environ.get(_DISABLE_ENV, "").strip().lower()
    return val in ("1", "true", "yes", "on")


def _stdout_is_tty() -> bool:
    try:
        return bool(sys.stdout.isatty())
    except Exception:
        return False


@dataclass
class _Tally:
    total: int
    started: int = 0
    completed: int = 0   # tasks that finished running (ran or errored)
    ran: int = 0         # finished without raising
    errored: int = 0
    passed: int = 0      # scored correct (set at summary time)
    failed: int = 0      # scored incorrect (set at summary time)
    cost_usd: float = 0.0
    turns: int = 0
    t_start: float = field(default_factory=time.monotonic)


class ProgressTracker:
    """Base / plain-text progress tracker.

    Lifecycle::

        tracker = make_tracker(total, quiet=..., title=...)
        with tracker:
            tracker.task_start(i, task_id)
            ...
            tracker.task_done(i, task_id, correct=..., turns=..., cost_usd=..., seconds=...)
        # __exit__ prints the summary line

    All methods are no-throw: any backend failure degrades silently rather than
    aborting the run.
    """

    def __init__(self, total: int, title: str = "", minimal: bool = False):
        self._tally = _Tally(total=total)
        self._title = title
        self._minimal = minimal
        self._lock = threading.Lock()
        self._started = False
        self._stopped = False

    # ── context manager ────────────────────────────────────────────────────
    def __enter__(self) -> "ProgressTracker":
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> bool:
        try:
            self.finish()
        except Exception:
            pass
        return False  # never suppress exceptions

    # ── public lifecycle (idempotent, no-throw) ─────────────────────────────
    def start(self) -> None:
        if self._started:
            return
        self._started = True
        try:
            self._start()
        except Exception:
            pass

    def stop(self) -> None:
        """Tear down any live UI region without printing the summary.

        Safe to call from a ``finally`` even on the error path; the summary is
        printed separately by :meth:`finish`.
        """
        if self._stopped:
            return
        self._stopped = True
        try:
            self._stop()
        except Exception:
            pass

    def finish(self) -> None:
        self.stop()
        try:
            self._finish()
        except Exception:
            pass

    # ── overridable hooks ──────────────────────────────────────────────────
    def _start(self) -> None:
        if self._title and not self._minimal:
            self._emit(self._title)

    def _stop(self) -> None:
        pass

    def task_start(self, index: int, task_id: str) -> None:
        with self._lock:
            self._tally.started += 1
        if not self._minimal:
            self._emit(f"[{index}/{self._tally.total}] {task_id} … running")

    def task_done(
        self,
        index: int,
        task_id: str,
        *,
        turns: int = 0,
        cost_usd: float = 0.0,
        seconds: float = 0.0,
        errored: bool = False,
    ) -> None:
        """Record that a task finished *running*.

        Correctness is not known yet (it comes from the evaluator), so this
        only updates run-level counters and prints a completion line. The
        pass/fail tally is filled in later via :meth:`set_scores`.
        """
        with self._lock:
            t = self._tally
            t.completed += 1
            t.cost_usd += cost_usd or 0.0
            t.turns += turns or 0
            if errored:
                t.errored += 1
            else:
                t.ran += 1
            running_cost = t.cost_usd

        mark = "ERR" if errored else "done"
        self._emit(
            f"[{index}/{self._tally.total}] {task_id} {mark} "
            f"({seconds:.1f}s, {turns} turns, ${cost_usd:.3f}) "
            f"— run ${running_cost:.3f}"
        )

    def set_scores(self, *, passed: int, failed: int) -> None:
        """Record the final scored tally (after evaluation) for the summary."""
        with self._lock:
            self._tally.passed = passed
            self._tally.failed = failed

    def _finish(self) -> None:
        self._emit(self.summary_line())

    # ── shared helpers ──────────────────────────────────────────────────────
    def summary_line(self) -> str:
        t = self._tally
        wall = time.monotonic() - t.t_start
        scored = t.passed + t.failed
        pct = (100.0 * t.passed / scored) if scored else 0.0
        parts = [
            f"{t.completed}/{t.total} tasks",
            f"{t.passed} correct ({pct:.0f}%)",
        ]
        if t.errored:
            parts.append(f"{t.errored} errored")
        parts.append(f"${t.cost_usd:.3f} total")
        parts.append(f"{wall:.1f}s wall")
        return "Summary: " + ", ".join(parts)

    def _emit(self, msg: str) -> None:
        try:
            print(msg, flush=True)
        except Exception:
            pass


class _RichProgressTracker(ProgressTracker):
    """Rich-backed tracker: a persistent spinner + running status line.

    Uses ``rich.progress.Progress`` with a single indeterminate task whose
    description carries the live tally. Completed-task lines are written above
    the live region via ``Progress.console.print`` so scrollback stays intact.
    """

    def __init__(self, total: int, title: str = ""):
        super().__init__(total, title=title, minimal=False)
        from rich.console import Console
        from rich.progress import (
            BarColumn,
            Progress,
            SpinnerColumn,
            TextColumn,
            TimeElapsedColumn,
        )

        self._console = Console()
        self._progress = Progress(
            SpinnerColumn(),
            TextColumn("[bold]{task.description}"),
            BarColumn(),
            TextColumn("{task.completed}/{task.total}"),
            TimeElapsedColumn(),
            console=self._console,
            transient=False,
        )
        self._task_id = None  # rich task handle

    def _status_desc(self, current: str = "") -> str:
        t = self._tally
        head = current or "waiting…"
        return (
            f"{head}  |  {t.ran} ran"
            + (f"/{t.errored}E" if t.errored else "")
            + f"  ${t.cost_usd:.3f}"
        )

    def _start(self) -> None:
        if self._title:
            self._console.print(self._title)
        self._progress.start()
        self._task_id = self._progress.add_task(self._status_desc(), total=self._tally.total)

    def task_start(self, index: int, task_id: str) -> None:
        with self._lock:
            self._tally.started += 1
        try:
            self._progress.update(
                self._task_id,
                description=self._status_desc(f"[{index}/{self._tally.total}] {task_id}"),
            )
        except Exception:
            pass

    def task_done(
        self,
        index: int,
        task_id: str,
        *,
        turns: int = 0,
        cost_usd: float = 0.0,
        seconds: float = 0.0,
        errored: bool = False,
    ) -> None:
        with self._lock:
            t = self._tally
            t.completed += 1
            t.cost_usd += cost_usd or 0.0
            t.turns += turns or 0
            if errored:
                t.errored += 1
            else:
                t.ran += 1

        tag = "[yellow]ERR[/yellow]" if errored else "[green]done[/green]"
        try:
            self._console.print(
                f"[dim][{index}/{self._tally.total}][/dim] {task_id} {tag} "
                f"[dim]({seconds:.1f}s, {turns} turns, ${cost_usd:.3f})[/dim]"
            )
            self._progress.update(self._task_id, advance=1, description=self._status_desc())
        except Exception:
            pass

    def _stop(self) -> None:
        try:
            self._progress.stop()
        except Exception:
            pass

    def _finish(self) -> None:
        try:
            self._console.print(f"[bold cyan]{self.summary_line()}[/bold cyan]")
        except Exception:
            super()._finish()


def make_tracker(total: int, *, quiet: bool = False, title: str = "") -> ProgressTracker:
    """Build the appropriate tracker for the current environment.

    Selection order:
      1. opt-out (``quiet`` arg or ``TASTING_NO_PROGRESS``) → minimal plain
      2. non-tty stdout → plain (still prints per-task + summary, no spinner)
      3. ``rich`` importable → rich backend
      4. otherwise → plain backend

    Never raises: any failure constructing the rich backend falls back to plain.
    """
    if quiet or _env_disabled():
        return ProgressTracker(total, title=title, minimal=True)

    if not _stdout_is_tty():
        return ProgressTracker(total, title=title, minimal=False)

    try:
        return _RichProgressTracker(total, title=title)
    except Exception:
        return ProgressTracker(total, title=title, minimal=False)
