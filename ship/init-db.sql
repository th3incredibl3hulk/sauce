-- Postgres init script — runs on container start AND from CI as a step.
-- Idempotent: re-running is safe (no-ops if databases exist).
-- See ADR-003 for the database-per-service rationale.
--
-- INVOCATION: caller MUST pass BIRD_APP_PASSWORD as a psql variable:
--   psql --variable=BIRD_APP_PASSWORD="$BIRD_DB_PASSWORD" -f init-db.sql
-- The docker-compose path uses ship/init-db.sh as a wrapper to ensure
-- the variable is always set; see that script for the entrypoint.

SELECT 'CREATE DATABASE bird_development'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_development')\gexec
SELECT 'CREATE DATABASE bird_development_queue'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_development_queue')\gexec
SELECT 'CREATE DATABASE bird_test'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_test')\gexec
SELECT 'CREATE DATABASE bird_production'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_production')\gexec
SELECT 'CREATE DATABASE bird_production_queue'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_production_queue')\gexec
SELECT 'CREATE DATABASE bird_production_cache'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_production_cache')\gexec
SELECT 'CREATE DATABASE bird_production_cable'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bird_production_cable')\gexec
SELECT 'CREATE DATABASE brain'
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'brain')\gexec

-- ─────────────────────────────────────────────────────────────────────────────
-- bird_app: non-BYPASSRLS runtime role for the Bird Rails process.
--
-- SECURITY: the password MUST be supplied by the caller. Do NOT hardcode
-- a default. format('%L', ...) in the CREATE ROLE block below handles any
-- printable character safely (single quotes are doubled per the SQL literal
-- spec). Null bytes and backslashes in passwords may behave inconsistently
-- across psql client versions during the SET app.bird_app_password = :'VAR'
-- substitution; prefer alphanumeric passwords in practice.
-- ─────────────────────────────────────────────────────────────────────────────
\if :{?BIRD_APP_PASSWORD}
\else
\warn 'ERROR: BIRD_APP_PASSWORD psql variable is not set.'
\warn 'Invoke with: psql --variable=BIRD_APP_PASSWORD="$BIRD_DB_PASSWORD" -f init-db.sql'
-- Force a SQL error so ON_ERROR_STOP=1 actually trips. `\quit` exits psql
-- with status 0 and silently bails — past CI runs were green even though
-- bird_app was never created.
SELECT 1/0 AS bird_app_password_missing;
\endif

-- psql variable substitution (`:'VAR'`) does NOT work inside dollar-quoted
-- blocks (`$$ ... $$`). Stash the password in a session GUC at the top
-- level (where psql DOES substitute) and read it via current_setting()
-- inside DO blocks.
SET app.bird_app_password = :'BIRD_APP_PASSWORD';

-- Defined-but-empty (--variable=BIRD_APP_PASSWORD="") slips past
-- `\if :{?VAR}` and would otherwise create bird_app with an empty
-- password. Abort here.
DO $$ BEGIN
  IF length(current_setting('app.bird_app_password')) = 0 THEN
    RAISE EXCEPTION 'BIRD_APP_PASSWORD must be non-empty';
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'bird_app') THEN
    EXECUTE format(
      'CREATE ROLE bird_app LOGIN PASSWORD %L NOBYPASSRLS NOSUPERUSER NOCREATEDB NOCREATEROLE',
      current_setting('app.bird_app_password')
    );
  END IF;
END $$;

GRANT CONNECT ON DATABASE bird_development       TO bird_app;
GRANT CONNECT ON DATABASE bird_development_queue TO bird_app;
GRANT CONNECT ON DATABASE bird_test              TO bird_app;
GRANT CONNECT ON DATABASE bird_production        TO bird_app;
GRANT CONNECT ON DATABASE bird_production_queue  TO bird_app;
GRANT CONNECT ON DATABASE bird_production_cache  TO bird_app;
GRANT CONNECT ON DATABASE bird_production_cable  TO bird_app;

-- ─────────────────────────────────────────────────────────────────────────────
-- Per-database grants. ALTER DEFAULT PRIVILEGES and GRANT ON ALL TABLES are
-- BOTH database-scoped — running them in `postgres` has no effect on
-- bird_development et al. We must `\connect` into each target database and
-- repeat. GRANT USAGE ON SCHEMA public is required since PG15 (default schema
-- USAGE was revoked from PUBLIC).
--
-- The GRANT ON ALL TABLES line covers anything already created in the
-- database (no-op on fresh DBs). ALTER DEFAULT PRIVILEGES covers everything
-- the migration role (finch) will create later. Both are needed.
-- ─────────────────────────────────────────────────────────────────────────────

\connect bird_development
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect bird_development_queue
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect bird_test
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect bird_production
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect bird_production_queue
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect bird_production_cache
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect bird_production_cable
GRANT USAGE ON SCHEMA public TO bird_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO bird_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO bird_app;
ALTER DEFAULT PRIVILEGES FOR ROLE finch IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO bird_app;

\connect brain
CREATE EXTENSION IF NOT EXISTS vector;

-- Clear the password from the session GUC so it doesn't linger on the
-- superuser connection that wraps this script. The script runs in an
-- isolated context today (no concurrent finch sessions during boot), so
-- this is hygiene rather than a real exposure — but reset on principle.
\connect postgres
RESET app.bird_app_password;
