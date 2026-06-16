"""Tests for the progress tracker (core/progress.py)."""
import os

import pytest

from tasting.core.progress import (
    ProgressTracker,
    _RichProgressTracker,
    make_tracker,
)


def test_quiet_selects_minimal_plain():
    t = make_tracker(3, quiet=True)
    assert isinstance(t, ProgressTracker)
    assert not isinstance(t, _RichProgressTracker)
    assert t._minimal is True


def test_env_disable_selects_plain(monkeypatch):
    monkeypatch.setenv("TASTING_NO_PROGRESS", "1")
    t = make_tracker(2)
    assert not isinstance(t, _RichProgressTracker)
    assert t._minimal is True


def test_non_tty_selects_plain_verbose(monkeypatch):
    # pytest captures stdout -> not a tty, so make_tracker must avoid rich.
    t = make_tracker(2)
    assert not isinstance(t, _RichProgressTracker)
    assert t._minimal is False


def test_full_lifecycle_tally_and_summary(capsys):
    t = make_tracker(3, quiet=False)  # non-tty under pytest -> plain verbose
    t.start()
    t.task_start(1, "task_a")
    t.task_done(1, "task_a", turns=4, cost_usd=0.11, seconds=12.3)
    t.task_start(2, "task_b")
    t.task_done(2, "task_b", turns=7, cost_usd=0.07, seconds=20.4)
    t.task_start(3, "task_c")
    t.task_done(3, "task_c", turns=0, cost_usd=0.0, seconds=1.0, errored=True)
    t.set_scores(passed=2, failed=0)
    t.finish()

    out = capsys.readouterr().out
    # per-task completion lines present
    assert "task_a done" in out
    assert "task_c ERR" in out
    # running cost accumulates (0.11 + 0.07)
    assert "$0.180" in out
    # summary line: 3 completed, 2 correct, 1 errored, total cost
    assert "Summary:" in out
    assert "3/3 tasks" in out
    assert "2 correct (100%)" in out
    assert "1 errored" in out
    assert "$0.180 total" in out


def test_quiet_suppresses_per_task_start_but_keeps_done_and_summary(capsys):
    t = make_tracker(2, quiet=True)
    t.start()
    t.task_start(1, "task_a")  # minimal: no "… running" line
    t.task_done(1, "task_a", turns=2, cost_usd=0.02, seconds=1.5)
    t.set_scores(passed=1, failed=0)
    t.finish()
    out = capsys.readouterr().out
    assert "running" not in out          # start line suppressed in minimal mode
    assert "task_a done" in out          # completion line still printed
    assert "Summary:" in out


def test_lifecycle_methods_are_idempotent_and_no_throw():
    t = make_tracker(1, quiet=True)
    t.start()
    t.start()       # double start
    t.stop()
    t.stop()        # double stop
    t.finish()
    t.finish()      # double finish
    # nothing raised
    assert t._started and t._stopped


def test_zero_scored_tasks_no_division_error(capsys):
    t = make_tracker(1, quiet=True)
    t.start()
    t.task_start(1, "boom")
    t.task_done(1, "boom", errored=True)
    # no set_scores call -> 0 passed, 0 failed
    t.finish()
    out = capsys.readouterr().out
    assert "0 correct (0%)" in out


def test_rich_backend_full_lifecycle_no_throw():
    rich = pytest.importorskip("rich")  # noqa: F841
    t = _RichProgressTracker(2, title="run")
    t.start()
    t.task_start(1, "a")
    t.task_done(1, "a", turns=3, cost_usd=0.05, seconds=2.0)
    t.task_start(2, "b")
    t.task_done(2, "b", turns=0, cost_usd=0.0, seconds=1.0, errored=True)
    t.set_scores(passed=1, failed=0)
    t.finish()
    # summary computed without error
    assert "Summary:" in t.summary_line()


def test_make_tracker_falls_back_when_rich_init_fails(monkeypatch):
    # Force tty so make_tracker tries the rich path, but make rich construction blow up.
    import tasting.core.progress as prog
    monkeypatch.setattr(prog, "_stdout_is_tty", lambda: True)

    class _Boom(prog._RichProgressTracker):
        def __init__(self, *a, **k):
            raise RuntimeError("no rich here")

    monkeypatch.setattr(prog, "_RichProgressTracker", _Boom)
    t = prog.make_tracker(1)
    # graceful fallback to plain tracker
    assert isinstance(t, prog.ProgressTracker)
    assert not isinstance(t, _Boom)


def test_context_manager_prints_summary(capsys):
    with make_tracker(1, quiet=True) as t:
        t.task_done(1, "x", turns=1, cost_usd=0.01, seconds=0.5)
        t.set_scores(passed=1, failed=0)
    out = capsys.readouterr().out
    assert "Summary:" in out
