# ship/bird/Makefile — Bird (Rails control plane) build targets
#
# Invoked by the top-level ship/Makefile: make -C bird <target>
# Run `make help` for a target summary.

.DEFAULT_GOAL := help

BOLD  := $(shell tput bold 2>/dev/null || true)
RESET := $(shell tput sgr0 2>/dev/null || true)

.PHONY: help install db-prepare db-prepare-parallel test-prepare run css worker test test-system test-parallel spec-quality fmt build clean verify-pg-tools

# Run rails commands as the migration admin user so DDL / superuser-only tasks succeed.
# bird_app (the runtime role) is NOBYPASSRLS and lacks DDL grants.
DB_ADMIN_ENV := BIRD_DB_USER="$$BIRD_DB_ADMIN_USER" BIRD_DB_PASSWORD="$$BIRD_DB_ADMIN_PASSWORD"

## help: print this target list (default)
help:
	@echo ""
	@echo "$(BOLD)Bird — Rails control plane Makefile$(RESET)"
	@echo ""
	@grep -E '^## ' $(MAKEFILE_LIST) | sed 's/## /  /' | column -t -s ':'
	@echo ""

## install: bundle install (no DB calls — Postgres may not be up yet)
install:
	bundle install

## db-prepare: rails db:prepare (create + migrate) + grant runtime privileges to bird_app.
# Requires Postgres running. The grant step is idempotent and (re-)issues
# GRANT SELECT/INSERT/UPDATE/DELETE on every public table for the
# NOBYPASSRLS bird_app runtime role. init-db.sql grants on container-init,
# but any table created by a later migration needs this follow-up — without
# it the app silently falls back to the BYPASSRLS migration admin user and
# RLS policies are not enforced. See ship/bird/lib/tasks/db_grant.rake.
# Used by `make test` (serial). For parallel worker DBs use `make db-prepare-parallel`.
# WARNING: if TEST_ENV_NUMBER is set in the environment, db:prepare silently
# targets bird_test<N> instead of bird_test — schema drift, invisible. Ensure
# TEST_ENV_NUMBER is unset before running this target.
db-prepare:
	env -u TEST_ENV_NUMBER \
	  $(DB_ADMIN_ENV) \
	  bundle exec rails db:prepare
	$(MAKE) db-load-secondary-schemas
	env -u TEST_ENV_NUMBER bundle exec rails db:grant_app_role

# Internal: db:prepare with schema_format=:sql expects queue_structure.sql /
# cable_structure.sql / cache_structure.sql for the secondary databases, but the
# repo only ships their Ruby schema files. On a fresh DB this silently leaves
# the secondary databases empty, and SolidQueue fails to boot with
# PG::UndefinedTable on solid_queue_processes. Iterate the configurations and
# load the matching Ruby schema for any secondary DB that's empty. Idempotent.
# Tracked for proper resolution in sauce-sxs6 (generate per-DB SQL dumps or
# move secondary DBs to per-DB schema_dump=:ruby).
db-load-secondary-schemas:
	@env -u TEST_ENV_NUMBER \
	  $(DB_ADMIN_ENV) \
	  bundle exec rails runner '\
ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).each do |cfg|; \
  next if cfg.name == "primary"; \
  schema = Rails.root.join("db/#{cfg.name}_schema.rb"); \
  next unless schema.exist?; \
  ActiveRecord::Base.establish_connection(cfg.name.to_sym); \
  next unless ActiveRecord::Base.connection.tables.empty?; \
  puts "Loading #{schema.basename} into #{cfg.database}..."; \
  load schema; \
end'

## run: start the Rails server on PORT (default 3000)
run:
	bundle exec rails server -p $${PORT:-3000}

## css: rebuild Tailwind CSS into app/assets/builds on every source change.
# Without this, the Propshaft load path has no tailwind.css and every page
# 500s with Propshaft::MissingAssetError. Invoked from the root Procfile so
# `make up` produces a usable web app out of the box.
css:
	bundle exec rails tailwindcss:watch

## worker: run the Solid Queue background job worker
worker:
	bundle exec bin/jobs

## test: prepare the serial test DB, auto-correct rubocop offenses, then run RSpec
test: test-prepare fmt
	bundle exec rspec

## test-system: run only system specs
test-system:
	bundle exec rspec spec/system/

## db-prepare-parallel: create, migrate, seed per-worker test databases + grant bird_app on all of them
# db:grant_app_role auto-discovers parallel worker DBs (bird_test, bird_test2, …) by
# querying pg_database, so one invocation covers every worker created by parallel:prepare.
db-prepare-parallel:
	bundle exec rails parallel:prepare
	bundle exec rails parallel:seed
	bundle exec rails db:grant_app_role

## test-prepare: create + load schema for the serial bird_test DB, grant bird_app, build Tailwind.
# The serial-test analogue of db-prepare. `make test` depends on this so a fresh
# clone reaches green RSpec with no manual incantation. Each step exists because:
#  - db:test:prepare recreates bird_test from schema and needs DDL privileges,
#    so it runs as the migration admin (bird_app is NOBYPASSRLS, cannot purge).
#  - db-load-secondary-schemas is a deliberate no-op in test today (the test
#    config in database.yml is single-database — no queue/cache/cable DBs), but
#    is kept so test gains secondary DBs without a Makefile change, matching
#    db-prepare. It reloads any secondary DB db:test:prepare leaves empty under
#    schema_format=:sql (see that target).
#  - db:grant_app_role re-grants the NOBYPASSRLS bird_app role on bird_test;
#    without it specs run as the wrong role and RLS assertions are meaningless.
#    (In test env the primary config IS bird_test, so this covers it.)
#  - tailwindcss:build produces app/assets/builds/tailwind.css; without it every
#    request spec 500s with Propshaft::MissingAssetError.
# TEST_ENV_NUMBER must be unset so this targets bird_test, not a bird_test<N>
# parallel worker DB (use db-prepare-parallel for those).
test-prepare:
	env -u TEST_ENV_NUMBER \
	  $(DB_ADMIN_ENV) \
	  RAILS_ENV=test bundle exec rails db:test:prepare
	env -u TEST_ENV_NUMBER RAILS_ENV=test $(MAKE) db-load-secondary-schemas
	env -u TEST_ENV_NUMBER RAILS_ENV=test bundle exec rails db:grant_app_role
	env -u TEST_ENV_NUMBER RAILS_ENV=test bundle exec rails tailwindcss:build

## test-parallel: run RSpec across all available cores (auto-detected via Parallel.processor_count)
# Requires db-prepare-parallel to have been run first (worker DBs + seed data).
# NOTE: bypasses bin/spec-quality — no SimpleCov report generated.
#       For full quality gate: PARALLEL_TESTS=1 bundle exec bin/spec-quality
# --serialize-stdout groups per-worker output to avoid interleaved lines.
test-parallel: db-prepare-parallel
	bundle exec parallel_rspec spec/ --runtime-log tmp/parallel_runtime.log --serialize-stdout

## spec-quality: run the spec quality gate (specs + rubocop-rspec + coverage check)
spec-quality:
	bundle exec bin/spec-quality

## fmt: auto-correct rubocop offenses (rubocop -A)
fmt:
	bundle exec rubocop -A

## build: precompile assets (no-op for importmap; compiles Tailwind CSS)
build:
	bundle exec rails assets:precompile

## clean: remove compiled assets and tmp files
clean:
	bundle exec rails assets:clobber
	rm -rf tmp/cache tmp/pids

## verify-pg-tools: check that pg_dump is PostgreSQL 18 (required for structure.sql parity with CI)
# Install on macOS: brew install postgresql@18
verify-pg-tools:
	@pg_dump --version | grep -q 'pg_dump (PostgreSQL) 18' \
	  || (echo "ERROR: pg_dump must be PostgreSQL 18 — install via: brew install postgresql@18" && exit 1)
	@echo "pg_dump version OK: $$(pg_dump --version)"
