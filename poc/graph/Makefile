VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo "dev")
COMMIT  ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")
LDFLAGS  = -ldflags "-X github.com/collibra/context-engine/internal/version.Version=$(VERSION) -X github.com/collibra/context-engine/internal/version.Commit=$(COMMIT)"

# Auto-load .env / .envrc so docker compose gets all CE_* and API key
# vars without the user having to manually source first.
LOAD_ENV = set -a; test -f .env && . ./.env; test -f .envrc && . ./.envrc; set +a;

# Defaults — override via env or make VAR=value
export CE_DATABASE_URL       ?= postgres://ce:ce@localhost:5432/ce?sslmode=disable
export CE_LISTEN_ADDR        ?= :8080
export CE_EMBEDDING_ENABLED  ?= true
export CE_EMBEDDING_URL      ?= http://127.0.0.1:8081
export CE_SEARCH_MODE        ?= hybrid
export CE_LLM_MODEL          ?= claude-haiku-4-5-20251001

.PHONY: build server cli test test-all test-coverage lint fmt fmt-check mutation-test clean run \
        install up dev down down-clean restart restart-clean restart-dev status logs demo demo-1 demo-2 demo-3

# ── Install ──────────────────────────────────────────────────────────────────
# "make install" — bootstrap all dependencies for local development

install:
	@echo "=== Context Engine dependency bootstrap ==="
	@echo ""
	@echo "[1/4] Installing toolchain (mise install) ..."
	@mise install 2>&1 && echo "  mise install       OK" || echo "  mise install       FAILED — is mise installed? (https://mise.jdx.dev)"
	@echo ""
	@echo "[2/4] Installing Python packages (embedding sidecar) ..."
	@pip install -q sentence-transformers torch 2>&1 && echo "  pip install        OK" || echo "  pip install        FAILED — run manually: pip install sentence-transformers torch"
	@echo ""
	@echo "[3/4] Installing Glaze UI deps ..."
	@cd ../glaze && pnpm install --silent 2>&1 && echo "  pnpm install       OK" || echo "  pnpm install       FAILED — run manually: cd poc/glaze && pnpm install"
	@echo ""
	@echo "[4/4] Checking Docker ..."
	@docker info > /dev/null 2>&1 && echo "  docker             OK" || echo "  docker             FAILED — is Docker/Rancher Desktop running?"
	@echo ""
	@echo "=== Bootstrap complete ==="

# ── Build ────────────────────────────────────────────────────────────────────

build: server cli

server:
	go build $(LDFLAGS) -o bin/server ./cmd/server

cli:
	go build $(LDFLAGS) -o bin/ce ./cmd/cli

test:
	go test ./... -race -count=1

test-all: test

test-coverage:
	go test ./... -race -count=1 -coverprofile=coverage.out
	go tool cover -html=coverage.out -o coverage.html

lint:
	go vet ./...

fmt:
	gofmt -w .

# Non-mutating format check — exits non-zero if anything needs formatting.
fmt-check:
	@bad=$$(find . -name '*.go' -exec gofmt -l {} +); \
	if [ -n "$$bad" ]; then echo "gofmt needs:"; echo "$$bad"; exit 1; fi

# Mutation testing — opt-in, slow (minutes-to-hours per package).
# Requires PKG to prevent accidental whole-module runs:
#   make mutation-test PKG=./internal/graph
mutation-test:
	@if [ -z "$(PKG)" ]; then \
		echo "error: PKG is required. Example: make mutation-test PKG=./internal/graph"; \
		exit 2; \
	fi
	gremlins unleash $(PKG)

clean:
	rm -rf bin/ coverage.out coverage.html

# ── Full Stack ───────────────────────────────────────────────────────────────
# "make up"      — Docker Compose: all services containerized (requires only Docker)
# "make dev"     — Local dev: Go server + Python embedder + pnpm UI (foreground)
# "make down"    — stop everything (both modes)
# "make restart" — down + up
#
# Prerequisites (installed once):
#   brew install docker node rustup-init
#   rustup default nightly
#   pip install sentence-transformers torch
#
# Then just:
#   make up

# Docker Compose — MPS embedder on host, everything else containerized.
up:
	@if ! curl -sf http://localhost:8081/health > /dev/null 2>&1; then \
		echo "Starting MPS embedder (embed/embed.py) ..."; \
		cd embed && python3 embed.py > /tmp/embed-sidecar.log 2>&1 & \
		for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do \
			if curl -sf http://localhost:8081/health > /dev/null 2>&1; then break; fi; \
			sleep 2; \
		done; \
		if curl -sf http://localhost:8081/health > /dev/null 2>&1; then \
			echo "  mps-embed       :8081 OK"; \
		else \
			echo "  mps-embed       :8081 FAILED — check /tmp/embed-sidecar.log"; \
			echo "  Install: pip install sentence-transformers torch flask"; \
			exit 1; \
		fi; \
	else \
		echo "  mps-embed       :8081 already running"; \
	fi
	$(LOAD_ENV) docker compose up --build

# Detached variant — for scripts and CI (no logs to terminal).
up-d:
	@if ! curl -sf http://localhost:8081/health > /dev/null 2>&1; then \
		echo "Starting MPS embedder (embed/embed.py) ..."; \
		cd embed && python3 embed.py > /tmp/embed-sidecar.log 2>&1 & \
		for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do \
			if curl -sf http://localhost:8081/health > /dev/null 2>&1; then break; fi; \
			sleep 2; \
		done; \
		if curl -sf http://localhost:8081/health > /dev/null 2>&1; then \
			echo "  mps-embed       :8081 OK"; \
		else \
			echo "  mps-embed       :8081 FAILED — check /tmp/embed-sidecar.log"; \
			echo "  Install: pip install sentence-transformers torch flask"; \
			exit 1; \
		fi; \
	else \
		echo "  mps-embed       :8081 already running"; \
	fi
	$(LOAD_ENV) docker compose up --build -d

GLAZE_DIR := $(shell cd ../glaze 2>/dev/null && pwd)

# Local dev: kill stale processes, embedder + postgres + server (foreground) + UI (background).
dev: server
	-@lsof -ti:8080 | xargs kill 2>/dev/null || true
	-@lsof -ti:5173 | xargs kill 2>/dev/null || true
	@echo "=== Starting stack ==="
	@echo ""
	@# ── Docker services (Postgres + Oxigraph) ──────────────────────────────
	@docker compose up -d postgres oxigraph 2>/dev/null
	@until docker compose exec -T postgres pg_isready -U ce > /dev/null 2>&1; do sleep 1; done
	@echo "  postgres        :5432 OK"
	@# Wait for Oxigraph health check.
	@for i in 1 2 3 4 5 6 7 8 9 10; do \
		if curl -sf http://localhost:7878/query?query=ASK%20%7B%20%3Fs%20%3Fp%20%3Fo%20%7D > /dev/null 2>&1; then break; fi; \
		sleep 1; \
	done
	@if curl -sf http://localhost:7878/query?query=ASK%20%7B%20%3Fs%20%3Fp%20%3Fo%20%7D > /dev/null 2>&1; then \
		echo "  oxigraph        :7878 OK"; \
	else \
		echo "  oxigraph        :7878 FAILED — check 'docker compose logs oxigraph'"; \
		exit 1; \
	fi
	@echo ""
	@# ── MPS embedder ────────────────────────────────────────────────────────
	@if ! curl -sf http://localhost:8081/health > /dev/null 2>&1; then \
		echo "Starting MPS embedder (embed/embed.py) ..."; \
		cd embed && python3 embed.py > /tmp/embed-sidecar.log 2>&1 & \
		sleep 2; \
		if curl -sf http://localhost:8081/health > /dev/null 2>&1; then \
			echo "  mps-embed       :8081 OK"; \
		else \
			echo "  mps-embed       :8081 FAILED — check /tmp/embed-sidecar.log"; \
			echo "  Install: pip install sentence-transformers torch flask"; \
		fi; \
	else \
		echo "  mps-embed       :8081 already running"; \
	fi
	@echo ""
	@# ── Glaze UI (auto-install deps if missing) ─────────────────────────────
	@if ! curl -sf http://localhost:5173 > /dev/null 2>&1; then \
		if [ ! -d "$(GLAZE_DIR)/node_modules" ]; then \
			echo "Installing Glaze UI dependencies ..."; \
			cd $(GLAZE_DIR) && npm install --silent 2>&1 | tail -3; \
		fi; \
		echo "Starting Glaze UI on :5173 ..."; \
		cd $(GLAZE_DIR) && pnpm run dev:db > /tmp/glaze.log 2>&1 & \
		until curl -sf http://localhost:5173 > /dev/null 2>&1; do sleep 1; done; \
		echo "  glaze UI        :5173 OK"; \
	else \
		echo "  glaze UI        :5173 already running"; \
	fi
	@echo ""
	@echo "Starting graph server on $(CE_LISTEN_ADDR) ..."
	@test -f .env && . ./.env; test -f .envrc && . ./.envrc; ./bin/server

# Stop everything — server + sidecars + UI.
down:
	-@pkill -f 'bin/server' 2>/dev/null || true
	-@pkill -f 'embed.py' 2>/dev/null || true
	-@pkill -f 'glaze.*vite' 2>/dev/null || true
	-@pkill -f 'node.*glaze' 2>/dev/null || true
	docker compose down
	@echo "All services stopped."


restart: down up

restart-clean: down-clean up

restart-clean-d: down-clean up-d

restart-dev: down dev

# Check what's running.
status:
	@echo "=== Docker containers ==="
	@docker compose ps
	@echo ""
	@echo "=== Service health ==="
	@curl -sf http://localhost:5432 2>/dev/null && echo "postgres        :5432  UP" || (docker compose exec -T postgres pg_isready -U ce > /dev/null 2>&1 && echo "postgres        :5432  UP" || echo "postgres        :5432  DOWN")
	@curl -sf "http://localhost:7878/query?query=ASK%20%7B%20%3Fs%20%3Fp%20%3Fo%20%7D" 2>/dev/null && echo "oxigraph        :7878  UP" || echo "oxigraph        :7878  DOWN"
	@curl -sf http://localhost:8081/health 2>/dev/null && echo "mps-embed       :8081  UP" || echo "mps-embed       :8081  DOWN"
	@curl -sf http://localhost:8080/healthz 2>/dev/null && echo "graph-server    :8080  UP" || echo "graph-server    :8080  DOWN"
	@curl -sf http://localhost:5173 > /dev/null 2>&1 && echo "glaze UI        :5173  UP" || echo "glaze UI        :5173  DOWN"

# Stream sidecar logs.
logs:
	docker compose logs -f

# Run just the Go server (sidecars must already be up).
run:
	-@lsof -ti:8080 | xargs kill 2>/dev/null || true
	@test -f .env && . ./.env; go run $(LDFLAGS) ./cmd/server

# ── Demos ───────────────────────────────────────────────────────────────────
# Showboat executable markdown — run with "make demo" or individually.
#
# To rebuild demos against a clean stack:
#   make restart-clean                              # Docker stack on :9090
#   bash demos/rebuild-01-harvest.sh                # rebuilds + verifies
#
# Override server URL for local dev:
#   CE_SERVER=http://localhost:8080 bash demos/rebuild-01-harvest.sh

demo: demo-1 demo-2 demo-3

demo-1:
	@test -f demos/01-harvest.md || { echo "demos/01-harvest.md not yet created — run: bash demos/rebuild-01-harvest.sh"; exit 0; }
	showboat verify demos/01-harvest.md

demo-2:
	@test -f demos/02-ask.md || { echo "demos/02-ask.md not yet created (see sauce-0hp)"; exit 0; }
	showboat verify demos/02-ask.md

demo-3:
	@test -f demos/03-prove.md || { echo "demos/03-prove.md not yet created (see sauce-nwr)"; exit 0; }
	showboat verify demos/03-prove.md
