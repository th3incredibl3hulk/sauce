"""Abstract base class for benchmark adapters."""
from __future__ import annotations

import argparse
from abc import ABC, abstractmethod


class BenchmarkBase(ABC):
    """Abstract base class every benchmark adapter must implement.

    Subclasses declare their identity via ``name`` and ``description`` class
    attributes, register any benchmark-specific CLI flags in
    ``add_arguments()``, and implement the full ingestion pipeline in
    ``ingest()``.

    The CLI layer creates one ArgumentParser subparser per benchmark and calls
    ``add_arguments()`` on it before parsing.  The resolved ``Namespace`` is
    then passed directly to ``ingest()``.
    """

    #: Unique short identifier — used as the CLI subcommand name, e.g. "hotpotqa"
    name: str

    #: One-line description shown in ``python scripts/bench ingest --help``
    description: str

    @abstractmethod
    def add_arguments(self, parser: argparse.ArgumentParser) -> None:
        """Register benchmark-specific CLI arguments on *parser*.

        Only call ``parser.add_argument()`` / ``parser.set_defaults()`` here —
        never ``parser.parse_args()``.  Benchmarks with no custom flags should
        implement this as a no-op::

            def add_arguments(self, parser: argparse.ArgumentParser) -> None:
                pass
        """

    @abstractmethod
    def ingest(self, args: argparse.Namespace) -> None:
        """Run the full ingestion pipeline for this benchmark.

        *args* is the fully-parsed ``Namespace`` produced by the CLI.  It
        contains any shared arguments (e.g. ``--output``) and any
        benchmark-specific arguments added in ``add_arguments()``.

        Raise on unrecoverable errors so the CLI can exit with a non-zero
        status.  ``KeyboardInterrupt`` propagates naturally.
        """
