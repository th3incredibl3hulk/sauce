# ship/Makefile — top-level entry point for Finch (Bird + Brain)
#
# Delegates language-specific work to ship/brain/Makefile (and, when it
# exists, ship/bird/Makefile). Run `make help` to see all targets.

.DEFAULT_GOAL := help

# ── Colours ────────────────────────────────────────────────────────────────────
BOLD  := $(shell tput bold 2>/dev/null || true)
RESET := $(shell tput sgr0 2>/dev/null || true)

.PHONY: help install dev up down db-up db-down db-prepare db-reset test-prepare build test clean \
        doctor envrc-check \
        finch-build finch-up finch-down finch-logs \
        finch-reset finch-healthcheck finch-migrate-recover \
        demo demo-token demo-cleanup

# ── Two paths for local dev ────────────────────────────────────────────────────
#
# The `dev` / `up` / `down` targets run Brain and Bird as host processes via
# overmind, with only Postgres in Docker. This is the inner-loop path —
# rebuilds are seconds, not minutes.
#
# The `finch-*` targets build a single combined container (Dockerfile.finch)
# that runs both Brain and Bird under s6-overlay, mirroring the appliance
# shape. Use it for integration tests, demo runs, and parity checks. See
# README.md "Two paths for local dev".
#
# The two paths use SEPARATE compose projects so they don't fight over the
# Postgres volume. `db-*` targets use the default project; `finch-*` use
# project name `finch` against `docker-compose.finch.yaml`.

FINCH_COMPOSE := docker compose -f docker-compose.finch.yaml -p finch

## help: print this target list (default)
help:
	@echo ""
	@echo "$(BOLD)Finch — ship/ Makefile$(RESET)"
	@echo ""
	@grep -E '^## ' $(MAKEFILE_LIST) | sed 's/## /  /' | column -t -s ':'
	@echo ""

# ── Bootstrap ──────────────────────────────────────────────────────────────────

## install: one-time dev setup — install pinned tools, create .envrc, bundle Bird, fetch Brain modules
install: .envrc envrc-check
	@command -v mise   >/dev/null 2>&1 || { echo "mise not found — install: brew install mise"; exit 1; }
	@command -v docker >/dev/null 2>&1 || { echo "docker not found — install: https://docs.docker.com/get-docker/"; exit 1; }
	mise install
	$(MAKE) -C bird install
	cd brain && go mod download
	@echo ""
	@echo "Run 'direnv allow' inside ship/ to activate the environment."

## envrc-check: warn loudly if .envrc is missing variables that .envrc.example defines
# Catches the case where .envrc was generated before a later .envrc.example addition
# (e.g., the BIRD_DB_ADMIN_USER split when bird_app/finch roles were separated).
# Compares the set of `export FOO=` keys; flags any in .envrc.example but not in .envrc.
# Note: this check is one-way. Keys in .envrc but absent from .envrc.example
# are silently ignored — we only flag .envrc.example-defined keys missing from .envrc.
envrc-check:
	@if [ ! -f .envrc ]; then echo ".envrc missing — run 'make install'"; exit 1; fi
	@example_keys=$$(grep -E '^export [A-Z_]+=' .envrc.example | sed -E 's/^export ([A-Z_]+)=.*/\1/' | sort -u); \
	envrc_keys=$$(grep -E '^export [A-Z_]+=' .envrc | sed -E 's/^export ([A-Z_]+)=.*/\1/' | sort -u); \
	missing=$$(printf '%s\n%s\n%s\n' "$$example_keys" "$$envrc_keys" "$$envrc_keys" | sort | uniq -u); \
	if [ -n "$$missing" ]; then \
	  echo ""; \
	  echo "WARNING: ship/.envrc is missing vars that .envrc.example defines:"; \
	  echo "$$missing" | sed 's/^/  - /'; \
	  echo ""; \
	  echo "Your .envrc is likely stale. Diff against .envrc.example and add the"; \
	  echo "missing vars (then 'direnv allow'). Common cause: .envrc was created"; \
	  echo "before .envrc.example gained new variables for a new feature."; \
	  exit 1; \
	fi
	@if grep -qE '^export BIRD_DB_USER=("finch"|'"'"'finch'"'"'|finch)([[:space:]]|$$)' .envrc; then \
	  echo ""; \
	  echo "WARNING: .envrc sets BIRD_DB_USER=finch — the migration superuser (BYPASSRLS)."; \
	  echo "The Rails app should connect as bird_app (NOBYPASSRLS) so RLS policies are"; \
	  echo "enforced. See .envrc.example for the correct split between BIRD_DB_USER and"; \
	  echo "BIRD_DB_ADMIN_USER."; \
	  exit 1; \
	fi
	@echo "envrc OK"

.envrc:
	@cp .envrc.example .envrc
	@secret=$$(openssl rand -hex 32); \
		sed -i.bak 's|BIRD_BRAIN_SHARED_SECRET=""|BIRD_BRAIN_SHARED_SECRET="'"$$secret"'"|' .envrc; \
		rm -f .envrc.bak
	@echo "wrote ship/.envrc — run 'direnv allow' to activate"

# ── Dev lifecycle ──────────────────────────────────────────────────────────────

## dev: install, bring up Postgres, prepare DBs, then start all processes via Procfile
dev: install db-up db-prepare
	overmind start

## up: alias for dev
up: dev

## down: stop Procfile processes and Postgres
down:
	@overmind quit 2>/dev/null || true
	$(MAKE) db-down

# ── Database ───────────────────────────────────────────────────────────────────

## db-up: start Postgres container and wait for it to be healthy
db-up:
	docker compose up -d postgres
	@echo "Waiting for Postgres to be ready..."
	@until docker compose exec postgres pg_isready -U finch -d postgres -q 2>/dev/null; do \
		sleep 1; \
	done
	@echo "Postgres is ready."

## db-down: stop and remove Postgres container
db-down:
	docker compose down

## db-prepare: create + migrate BOTH services' databases (requires Postgres running)
# Bird and Brain share the same Postgres cluster (separate logical DBs per ADR-003).
# `make dev`/`make up` chains through here, so Brain's goose migrations MUST run
# here too — otherwise `make dev` boots a Brain process whose DB has zero tables
# and every API call returns 500 "internal: create failed". The previous shape
# (Brain migrate only in db-reset) was a silent foot-gun for anyone running
# `make up` after a `docker compose down -v`.
db-prepare:
	$(MAKE) -C bird db-prepare
	$(MAKE) -C brain build
	brain/bin/brain migrate up

## test-prepare: prepare Bird's serial test DB (create + schema + grant + assets)
# The serial-test analogue of db-prepare; `make test` runs it automatically.
# Surfaced here so a fresh clone can run it from ship/ without cd'ing into bird/.
test-prepare:
	$(MAKE) -C bird test-prepare

## db-reset: destroy the volume and start fresh, then re-prepare both services
db-reset:
	docker compose down -v
	$(MAKE) db-up
	$(MAKE) db-prepare

## doctor: verify dev environment is wired correctly (env vars, db roles, RLS posture, Brain reachable)
# Run after `make dev` or `make db-prepare` when something is acting strange. Read-only.
# Exits non-zero on the first failure so CI / scripts can gate on it.
# Targets the default docker compose project (the `make dev` path). The `finch-up`
# appliance path uses a separate compose project — use `make finch-healthcheck` there.
doctor: envrc-check
	@echo "→ checking Postgres reachability..."
	@docker compose exec -T postgres pg_isready -U finch -d bird_development -q \
	  || { echo "FAIL: bird_development not reachable. Run 'make db-up'."; exit 1; }
	@echo "→ checking bird_app role exists..."
	@docker compose exec -T postgres psql -U finch -d postgres -tAc \
	  "SELECT 1 FROM pg_roles WHERE rolname='bird_app'" | grep -q 1 \
	  || { echo "FAIL: bird_app role missing. Volume predates init-db.sql changes — run 'make db-reset'."; exit 1; }
	@echo "→ checking bird_app has table grants on bird_development..."
	@grants=$$(docker compose exec -T postgres psql -U finch -d bird_development -tAc \
	  "SELECT count(*) FROM information_schema.role_table_grants WHERE grantee='bird_app' AND table_schema='public'"); \
	if [ "$$grants" -lt 1 ]; then \
	  echo "FAIL: bird_app has zero grants on bird_development public schema."; \
	  echo "      Run 'make -C bird db-prepare' to (re-)apply grants."; \
	  exit 1; \
	fi; \
	echo "      bird_app has grants on $$grants public tables"
	@echo "→ checking bird_app is NOBYPASSRLS..."
	@bypass=$$(docker compose exec -T postgres psql -U finch -d postgres -tAc \
	  "SELECT rolbypassrls FROM pg_roles WHERE rolname='bird_app'" | tr -d '[:space:]'); \
	if [ "$$bypass" != "f" ]; then \
	  echo "FAIL: bird_app has BYPASSRLS=$$bypass — RLS policies will not be enforced."; \
	  echo "      Run 'make db-reset' to rebuild from init-db.sql."; \
	  exit 1; \
	fi; \
	echo "      bird_app is NOBYPASSRLS"
	@echo "→ checking source_documents has FORCE ROW LEVEL SECURITY and a policy..."
	@rls_posture=$$(docker compose exec -T postgres psql -U finch -d bird_development -tAc \
	  "SELECT relrowsecurity::text || ':' || relforcerowsecurity::text || ':' || (SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename='source_documents') FROM pg_class WHERE relname='source_documents' AND relnamespace=(SELECT oid FROM pg_namespace WHERE nspname='public')" | tr -d '[:space:]'); \
	case "$$rls_posture" in \
	  true:true:0) echo "FAIL: source_documents has RLS+FORCE on but zero policies — all reads will be blocked, no tenant logic enforced."; exit 1 ;; \
	  true:true:)  echo "FAIL: RLS posture probe returned empty policy count — psql parse failure or canary missing."; exit 1 ;; \
	  true:true:*) echo "      source_documents: RLS=on, FORCE=on, policies present" ;; \
	  true:false:*) echo "FAIL: source_documents has RLS on but FORCE off — table owner (finch) bypasses RLS, manual QA proves nothing."; exit 1 ;; \
	  false:*)   echo "FAIL: source_documents has RLS disabled. Run pending migrations or 'make db-reset'."; exit 1 ;; \
	  *)     echo "WARN: could not determine RLS posture (got '$$rls_posture'); does source_documents exist yet?" ;; \
	esac
	@echo "→ checking bird_app sees 0 rows without app.tenant_id GUC..."
	@rls_check=$$(docker compose exec -T -e PGPASSWORD=$$BIRD_DB_PASSWORD postgres \
	  psql -U bird_app -d bird_development -tAc "SELECT count(*) FROM source_documents" 2>&1 | tr -d '[:space:]' || true); \
	# Arm ordering is load-bearing: *permission*denied* must precede the non-numeric
	# catch-all, otherwise permission-denied errors get reclassified as WARN.
	case "$$rls_check" in \
	  0) echo "      bird_app sees 0 rows (RLS denies unscoped reads)" ;; \
	  *permission*denied*) echo "FAIL: bird_app cannot SELECT — grants missing or role unreachable. Detail: $$rls_check"; exit 1 ;; \
	  ''|*[!0-9]*) echo "WARN: unexpected output from RLS probe: '$$rls_check'" ;; \
	  *) echo "FAIL: bird_app saw $$rls_check rows without setting app.tenant_id — RLS is not blocking unscoped reads."; exit 1 ;; \
	esac
	@echo "→ checking Brain healthcheck (process liveness)..."
	@curl -fsS http://localhost:8080/healthz >/dev/null 2>&1 \
	  && echo "      Brain process OK" \
	  || echo "WARN: Brain not reachable at localhost:8080 (start with 'make dev')"
	@echo "→ checking Brain DB has migrations applied..."
	@brain_tables=$$(docker compose exec -T postgres psql -U finch -d brain -tAc \
	  "SELECT count(*) FROM pg_tables WHERE schemaname='public'" 2>/dev/null | tr -d '[:space:]'); \
	case "$$brain_tables" in \
	  ''|0) echo "FAIL: Brain DB has zero public tables — migrations never ran. Run 'make db-prepare' (which now includes 'brain migrate up')."; exit 1 ;; \
	  *[!0-9]*) echo "WARN: could not determine Brain table count (got '$$brain_tables')" ;; \
	  *) echo "      Brain DB has $$brain_tables tables" ;; \
	esac
	@echo ""
	@echo "doctor: OK"

# ── Build / test ───────────────────────────────────────────────────────────────

## build: build Brain binary and precompile Bird assets
build:
	$(MAKE) -C brain build
	$(MAKE) -C bird build

## test: run Brain and Bird test suites
test:
	$(MAKE) -C brain test
	$(MAKE) -C bird test

## clean: remove Brain and Bird build artifacts
clean:
	$(MAKE) -C brain clean
	$(MAKE) -C bird clean

# ── Finch combined-container path (appliance/demo/CI) ──────────────────────────
#
# These targets stand up the same shape Finch ships as: Brain + Bird in one
# container, Postgres alongside. Slower to iterate than `make dev` but the
# only way to verify the appliance actually boots clean.

## finch-build: build the combined Brain+Bird container image
finch-build:
	@missing=""; \
	for v in BIRD_BRAIN_SHARED_SECRET; do \
		eval val=\$$$$v; \
		if [ -z "$$val" ]; then missing="$$missing $$v"; fi; \
	done; \
	if [ -n "$$missing" ]; then \
		echo "missing required env var(s):$$missing"; \
		echo "run 'direnv allow' in ship/ or 'make install' first."; \
		exit 1; \
	fi
	$(FINCH_COMPOSE) build

## finch-up: build (if needed) and bring up postgres + finch container
finch-up:
	@missing=""; \
	for v in BIRD_BRAIN_SHARED_SECRET; do \
		eval val=\$$$$v; \
		if [ -z "$$val" ]; then missing="$$missing $$v"; fi; \
	done; \
	if [ -n "$$missing" ]; then \
		echo "missing required env var(s):$$missing"; \
		echo "run 'direnv allow' in ship/ or 'make install' first."; \
		exit 1; \
	fi
	$(FINCH_COMPOSE) up -d --build
	@echo "finch is starting — tail with 'make finch-logs' or wait with 'make finch-healthcheck'"

## finch-down: stop the finch stack (volumes preserved)
finch-down:
	$(FINCH_COMPOSE) down

## finch-reset: stop and remove volumes (destroys DB state)
finch-reset:
	$(FINCH_COMPOSE) down -v

## finch-logs: tail logs from both finch processes
finch-logs:
	$(FINCH_COMPOSE) logs -f finch


## finch-healthcheck: poll Bird (and Brain via Bird) until healthy or timeout
finch-healthcheck:
	@echo "polling http://localhost:3000/up ..."
	@tries=30; \
	until curl -fsS http://localhost:3000/up >/dev/null 2>&1; do \
		tries=$$((tries - 1)); \
		if [ $$tries -le 0 ]; then \
			echo "finch did not become healthy in time"; \
			$(FINCH_COMPOSE) ps; \
			exit 1; \
		fi; \
		sleep 2; \
	done
	@echo "Bird OK — checking Brain via container exec..."
	@$(FINCH_COMPOSE) exec -T finch curl -fsS http://127.0.0.1:8080/healthz >/dev/null && echo "Brain OK"

# ── Demo (sauce-h6s.10) ────────────────────────────────────────────────────────
#
# `make demo` provisions a fresh Finch demo project, ingests the curated docs/
# corpus listed in ship/demo/manifest.txt through the real Claude Haiku
# extraction path, mints an OAuth Bearer for Claude Desktop, and renders the
# Claude Desktop config under ship/demo/. See ship/demo/README.md for the
# operator playbook (talk-track, dry-run checklist, troubleshooting).

## demo: bootstrap the end-of-April Finch demo (project + corpus + OAuth + Claude Desktop config)
demo:
	@missing=""; \
	for v in ANTHROPIC_API_KEY BIRD_BRAIN_SHARED_SECRET BRAIN_DATABASE_URL; do \
		eval val=\$$$$v; \
		if [ -z "$$val" ]; then missing="$$missing $$v"; fi; \
	done; \
	if [ -n "$$missing" ]; then \
		echo "missing required env var(s):$$missing"; \
		echo "run 'direnv allow' in ship/ first."; \
		exit 1; \
	fi
	@curl -fsS http://localhost:3000/up >/dev/null 2>&1 || { \
		echo "Bird is not healthy on localhost:3000 — run 'make finch-up' or 'make dev' first"; \
		exit 1; \
	}
	cd bird && bundle exec rails demo:bootstrap

## demo-token: re-mint the Claude Desktop Bearer token using the prior bootstrap state
demo-token:
	cd bird && bundle exec rails demo:remint_token

## demo-cleanup: delete prior 'Finch Demo …' projects from Brain (keeps the current one)
demo-cleanup:
	cd bird && bundle exec rails demo:cleanup

## finch-migrate-recover: roll back the most-recent Brain migration to clear goose dirty state
finch-migrate-recover:
	@echo "Rolling back the most-recently-applied Brain migration to clear goose"
	@echo "dirty state from a partial migration. Bird's databases are untouched."
	@echo ""
	@echo "Spawns an ephemeral container with the entrypoint overridden so it"
	@echo "bypasses the failing finch-init oneshot. The main finch container can"
	@echo "be up or restart-looping; either is fine."
	@echo ""
	@$(FINCH_COMPOSE) run --rm --entrypoint /usr/local/bin/brain finch migrate down
	@echo ""
	@echo "Done. Restart with: make finch-down && make finch-up"
