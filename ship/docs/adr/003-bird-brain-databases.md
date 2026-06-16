# ADR-003: Bird and Brain own separate Postgres databases (not separate schemas)

## Status
Accepted — 2026-04-24

## Context

ADR-002 established Bird (Rails) and Brain (Go) as the two Finch services. The first scaffolding pass (sauce-ork, sauce-gp7) followed an earlier draft of `finch-architecture.md` §7.1, which split data isolation by *Postgres schema*: Bird wrote into `finch_control`, Brain into `finch_brain`, both inside a single `finch_dev` database.

This produced two problems:

1. **The Rails app required two custom workarounds** (`config/initializers/schema_dumper_patch.rb` and `lib/tasks/db_schema.rake`) just to make `db:prepare` and `db:test:prepare` work with a non-`public` schema. Both workarounds patched private Rails internals and were fragile across minor versions.
2. **The schema-only split was weaker than the architecture's stated goal.** §7.1 says "no cross-schema FKs … so the Phase 2+ split into two Postgres instances is config-only." But within one database, search-path-based separation is advisory — any Rails connection that did `SELECT * FROM finch_brain.notes` would succeed, defeating the isolation we wanted before Phase 2+ ever lands.

The critic review of sauce-ork (M1, M2) flagged both issues plus a separate convention drift: Brain reads `FINCH_DATABASE_URL` while Bird reads `FINCH_DB_HOST/PORT/USER/PASSWORD`. The two services disagreed on env-var shape.

## Decision

**Bird and Brain own separate logical Postgres databases inside a shared cluster.** Tables live in `public` of their respective database; the `finch_control` and `finch_brain` *schema* names are retired.

Database names match the service names exactly:

| Service | Dev database         | Test database  | Prod database     |
|---------|----------------------|----------------|-------------------|
| Bird    | `bird_development`   | `bird_test`    | `bird_production` |
| Brain   | `brain`              | `brain_test`*  | `brain_production`|

\* Brain's test DB lands when sauce-h6s.6 wires testcontainers-go.

In Phase 0, both databases live in the docker-compose `postgres` container at `ship/docker-compose.yaml`. An init script (`ship/init-db.sql`, mounted to `/docker-entrypoint-initdb.d/`) creates them on first container start and runs `CREATE EXTENSION vector` on the Brain DB only.

In Phase 2+, Brain ships to the customer's VPC. The customer Postgres still hosts a database called `brain`. The migration is a connection-string change — same SQL, same migrations, same database name.

**Cross-DB queries are physically impossible** in Postgres without dblink/FDW. This is the strong isolation we wanted from the start.

## Env-var convention (revises ADR-002 §4)

ADR-002 §4 established caller-prefix naming for shared secrets (`BIRD_BRAIN_SHARED_SECRET`). This ADR extends that rule to per-service config:

- **Brain (single Go binary, single env)** reads:
  - `BRAIN_DATABASE_URL` — full connection string. Default: `postgres://finch:finch@localhost:5432/brain?sslmode=disable`.
  - `FINCH_BRAIN_ADDR` — listen address. Default: `127.0.0.1:8080` (loopback; see architecture §1.1).
- **Bird (Rails, multi-env)** reads:
  - `BIRD_DB_HOST`, `BIRD_DB_PORT`, `BIRD_DB_USER`, `BIRD_DB_PASSWORD` — connection bits. The database name is per-Rails-env (`bird_development` / `bird_test` / `bird_production`), hardcoded in `config/database.yml`.

`FINCH_DATABASE_URL` and `FINCH_DB_*` are retired. Brain's previous default of `postgres://finch@localhost:5432/finch_dev` is replaced.

## Files changed by this ADR

- `ship/init-db.sql` (new) — creates `bird_development`, `bird_test`, `brain`; installs `vector` on `brain`.
- `ship/docker-compose.yaml` — mounts the init script; `POSTGRES_DB=postgres` (init script handles the rest).
- `ship/.envrc.example` — replaces `FINCH_DATABASE_URL` and `FINCH_DB_*` with `BRAIN_DATABASE_URL` + `BIRD_DB_*`.
- `ship/brain/internal/config/config.go` — reads `BRAIN_DATABASE_URL` instead of `FINCH_DATABASE_URL`; default points at `brain` database.
- `ship/bird/config/database.yml` — `bird_<env>` databases; drops `schema_search_path` and the `finch_control` references; reads `BIRD_DB_*`.
- `ship/bird/db/migrate/20260424220508_create_finch_control_schema.rb` (deleted) — schema bootstrap migration is no longer needed.
- `ship/bird/lib/tasks/db_schema.rake` (deleted) — pre-`db:migrate` schema-creation rake task is no longer needed.
- `ship/bird/config/initializers/schema_dumper_patch.rb` (deleted) — Rails private-API patch is no longer needed.
- `ship/bird/db/schema.rb` (deleted) — will regenerate on first `db:migrate`.
- `ship/bird/.github/workflows/ci.yml` — postgres service uses `finch:finch` + `bird_test`; env block uses `BIRD_DB_*`.
- `finch-architecture.md` §7.1 — rewrites "two schemas, one database" framing to "two databases, one cluster" (v0.7.0 bump).

## Consequences

**Easier:**
- Two Bird workaround files (`schema_dumper_patch.rb`, `db_schema.rake`) and one bootstrap migration disappear. `db/schema.rb` becomes vanilla Rails.
- Phase 2+ migration is "change `BRAIN_DATABASE_URL`" — no schema-extraction surgery.
- `pgvector` installs only on `brain`, matching ownership.
- CI's postgres service mirrors compose's user/password, so dev and CI environments stop drifting.
- New developers don't have to learn that "schema_search_path is finch_control,public except in test where it's …".

**Harder / tradeoffs:**
- One more Postgres database to provision. Compose handles this via init script; CI provisions via `POSTGRES_DB`. In Phase 2+, the customer-facing Brain runs the only database in its instance — provisioning is trivial.
- The architecture doc's old "no cross-schema FKs" framing needed rewording; the same intent ("no cross-DB references") is preserved.

## Pool plumbing and migration strategy (sauce-2ue)

`brain serve` now opens a `*pgxpool.Pool` against `BRAIN_DATABASE_URL` and
pings the database before binding the HTTP listener, so misconfigured URLs
cause a fast startup failure rather than silent runtime errors.

**Auto-migrate is opt-in.** `brain serve` does NOT run `goose MigrateUp` by
default. Multiple replicas starting concurrently would race on the goose lock,
risking partial migration states. `brain migrate up` remains the production
path (run it as a pre-deploy init container or CI step). Set
`BRAIN_AUTO_MIGRATE=true` only for single-replica dev/staging environments.

The pool is passed into `api.NewRouter` so that domain handlers (registered in
later beads) can close over it rather than reading it from request context.

## Open follow-ups

- Phase 2+ Brain instance bootstrap (the `CREATE EXTENSION vector` step needs to happen on the customer's Postgres) — not a Scope 0 concern.
- If Bird ever needs read-only visibility into Brain's data for an admin tool, that's a Foreign Data Wrapper job. Not Scope 0.
