#!/usr/bin/env bash
# Idempotent seed for BIRD-Interact (FULL image).
# The bird-interact-postgresql-full image ships each database as <db>_template
# directly (e.g. solar_panel_template). No rename gymnastics needed.
# The evaluator reset loop calls reset_and_restore_database(db_name) which clones
# from <db>_template — that template must exist, and a working <db> copy for the
# benchmark run must also exist.
set -euo pipefail

HOST="${BIRD_INTERACT_PG_HOST:-localhost}"
PORT="${BIRD_INTERACT_PG_PORT:-55432}"
USER="${BIRD_INTERACT_PG_USER:-root}"
PASS="${BIRD_INTERACT_PG_PASSWORD:-123123}"

export PGPASSWORD="$PASS"

psql_cmd() { psql -h "$HOST" -p "$PORT" -U "$USER" -d postgres "$@"; }
db_exists() { psql_cmd -tAc "SELECT 1 FROM pg_database WHERE datname = '$1'" | grep -q 1; }

echo "Seeding BIRD-Interact databases on $HOST:$PORT ..."

# Verify the FULL image shipped the solar_panel_template directly.
if ! db_exists solar_panel_template; then
  echo "ERROR: solar_panel_template not found — is the bird-interact-postgresql-full container running?"
  echo "       (Do not use the LITE image bird-interact-postgresql:latest with this benchmark package.)"
  exit 1
fi

# Create solar_panel as the working database for the benchmark run.
if ! db_exists solar_panel; then
  echo "Creating solar_panel from solar_panel_template ..."
  createdb -h "$HOST" -p "$PORT" -U "$USER" --template solar_panel_template solar_panel
  echo "solar_panel created."
fi

echo "Seed: OK"
exit 0
