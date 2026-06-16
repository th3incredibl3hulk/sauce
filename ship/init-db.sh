#!/usr/bin/env bash
# Docker entrypoint wrapper for init-db.sql.
#
# The postgres docker image executes any *.sh in /docker-entrypoint-initdb.d/
# directly (it pipes *.sql to psql but exec's *.sh). init-db.sql requires
# the caller to pass --variable=BIRD_APP_PASSWORD; psql cannot read that
# from an env var on its own. This wrapper bridges the two.
#
# Mounted alongside init-db.sql by ship/docker-compose.yaml.
set -euo pipefail

: "${BIRD_APP_PASSWORD:?BIRD_APP_PASSWORD must be set on the postgres service env}"

# Path the SQL is mounted at — see ship/docker-compose.yaml volumes block.
# Kept out of /docker-entrypoint-initdb.d/ so the image doesn't also pipe
# it to psql without --variable.
SQL_PATH="${BIRD_INIT_SQL_PATH:-/opt/bird/init-db.sql}"

psql --username "$POSTGRES_USER" \
     --dbname "$POSTGRES_DB" \
     -v ON_ERROR_STOP=1 \
     --variable=BIRD_APP_PASSWORD="$BIRD_APP_PASSWORD" \
     -f "$SQL_PATH"
