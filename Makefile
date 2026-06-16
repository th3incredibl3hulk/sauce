# Root Makefile — top-level validation entry points.
# Service lifecycle (make up, make dev, ...) lives in poc/graph/Makefile.

.PHONY: help test-all lint fmt-check fmt mutation-test

GRAPH      := poc/graph
STRUCTURED := benchmarks/internal/structured

help:
	@echo "Top-level validation targets:"
	@echo "  make test-all         run every subproject's tests"
	@echo "  make lint             go vet + cargo clippy across subprojects"
	@echo "  make fmt-check        verify formatting (no writes)"
	@echo "  make fmt              format everything in place"
	@echo "  make mutation-test    opt-in mutation testing (requires PKG=./path)"
	@echo ""
	@echo "Service lifecycle lives in $(GRAPH)/Makefile (make up, make dev, ...)."
	@echo ""
	@echo "Tasting benchmark harness (run from repo root):"
	@echo "  make tasting-install      install / sync Python deps (run after any pyproject.toml change)"
	@echo "  make tasting-shell        activate the tasting venv in your current shell"
	@echo "  make tasting-test         run tasting test suite"
	@echo "  make tasting-smoke        quick 3-task smoke run (requires env vars — see .env.example)"

test-all:
	$(MAKE) -C $(GRAPH) test-all
	$(MAKE) -C $(STRUCTURED) test

lint:
	$(MAKE) -C $(GRAPH) lint
	$(MAKE) -C $(STRUCTURED) lint

fmt-check:
	$(MAKE) -C $(GRAPH) fmt-check
	$(MAKE) -C $(STRUCTURED) fmt-check

fmt:
	$(MAKE) -C $(GRAPH) fmt
	$(MAKE) -C $(STRUCTURED) fmt

# Pass-through to poc/graph/Makefile. PKG is required.
mutation-test:
	$(MAKE) -C $(GRAPH) mutation-test PKG=$(PKG)

# ── tasting ──────────────────────────────────────────────────────────────────

TASTING := tasting
TASTING_VENV := $(TASTING)/.venv

# uv is used when the venv exists (avoids "No module named pip" in uv venvs).
tasting-install:
	@if command -v uv >/dev/null 2>&1; then \
		echo "uv sync (venv: $(TASTING_VENV))"; \
		uv sync --project "$(TASTING)" --extra dev --extra db; \
	else \
		echo "pip install (no uv found — install uv for faster installs)"; \
		pip install -e "$(TASTING)[dev,db]"; \
	fi

tasting-shell:
	@echo "Run: source tasting/.venv/bin/activate"
	@echo "(make cannot activate a shell for you — paste the line above)"

tasting-test:
	cd $(TASTING) && uv run pytest tests/ -v --tb=short

# Requires: ANTHROPIC_API_KEY, BRAIN_PROJECT_MCP_URL, BRAIN_BEARER_TOKEN, X_FINCH_TENANT, TASTING_DB_NAME
tasting-smoke:
	cd $(TASTING) && uv run tasting run \
		--benchmark bird-interact@1.0.0 \
		--slice solar_panel \
		--engine engines/brain.engine.yaml \
		--tasks 3 \
		--keep-infra

.PHONY: tasting-install tasting-shell tasting-test tasting-smoke
