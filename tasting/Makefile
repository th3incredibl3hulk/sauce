.DEFAULT_GOAL := help

TASTING_DIR := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))

.PHONY: help install dev test

help:
	@echo "tasting — available targets:"
	@echo ""
	@echo "  make install   Editable install with dev + db extras"
	@echo "  make test      Run V1 test suite"
	@echo "  make dev       install + test"
	@echo ""
	@echo "Quick start:"
	@echo "  make install"
	@echo "  tasting benchmark setup bird-interact@1.0.0"
	@echo "  tasting run --benchmark bird-interact@1.0.0 --engine examples/tasting.engine.yaml --tasks 3"

install:
	uv pip install -e '$(TASTING_DIR)[dev,db]'

dev: install test

test:
	cd $(TASTING_DIR) && python3 -m pytest tests/ -q
