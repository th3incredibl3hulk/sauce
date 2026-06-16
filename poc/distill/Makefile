.PHONY: build ingest mcp test clean tidy graph

# Database URL — defaults to the CE DB used by poc/graph.
# Override: make demo DB_URL=postgres://user:pass@host:5432/db
DB_URL    ?= postgres://ce:ce@localhost:5432/ce?sslmode=disable
PROJECT   ?= distill-demo
UC        ?=
USE_CASE  ?= $(UC)
ONT       ?=
ONTOLOGY  ?= $(ONT)
DATA_DIR  ?=
WORKERS   ?= 8

# Auto-load .env for API keys.
LOAD_ENV = set -a; test -f .env && . ./.env; set +a;

build: ingest mcp

ingest:
	go build -o bin/ingest ./cmd/ingest

mcp:
	go build -o bin/distill-mcp ./cmd/mcp

test:
	go test -race ./...

clean:
	rm -rf bin/

tidy:
	go mod tidy

# ── Graph ───────────────────────────────────────────────────────────────────
# Full ingest + search/traverse test in one command.
#
# Prerequisites: poc/graph stack running (make dev from poc/graph/)
#
# Usage:
#   make graph DATA_DIR=/path/to/docs USE_CASE="solar panel monitoring"
#   make graph DATA_DIR=/path/to/docs USE_CASE="text2sql for sales data" PROJECT=sales
#
# After ingest completes, run:
#   ../../scripts/ce-search.sh "your query"
#   ../../scripts/ce-traverse.sh "entity-slug" 2

graph: ingest
	@if [ -z "$(DATA_DIR)" ]; then \
		echo "Usage: make graph DATA_DIR=/path/to/docs [ONTOLOGY=analytics] [USE_CASE=\"...\"] [PROJECT=name]"; \
		exit 1; \
	fi
	@echo "=== Distill Ingest ==="
	@echo "  database:  $(DB_URL)"
	@echo "  project:   $(PROJECT)"
	@echo "  data:      $(DATA_DIR)"
	@echo "  ontology:  $(or $(ONTOLOGY),default)"
	@echo "  use_case:  $(USE_CASE)"
	@echo "  workers:   $(WORKERS)"
	@echo ""
	$(LOAD_ENV) ./bin/ingest dir "$(DATA_DIR)" \
		--database-url "$(DB_URL)" \
		--project "$(PROJECT)" \
		--workers $(WORKERS) \
		$(if $(ONTOLOGY),--ontology "$(ONTOLOGY)",) \
		$(if $(USE_CASE),--use-case "$(USE_CASE)",)
	@echo ""
	@echo "=== Done! Test with: ==="
	@echo "  ../../scripts/ce-search.sh \"your query\""
	@echo "  ../../scripts/ce-traverse.sh \"entity-slug\" 2"
