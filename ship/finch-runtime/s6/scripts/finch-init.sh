#!/command/with-contenv bash
# finch-init — one-shot setup invoked by s6-rc before any longrun starts.
#
# Phases (each must succeed; set -e aborts the boot on any failure):
#   1. wait for Postgres to accept connections
#   2. ensure SECRET_KEY_BASE is set (generate one if not)
#   3. run Brain's goose migrations
#   4. run Bird's rails db:prepare
#
# The s6-rc graph wires every longrun (brain, bird, future workers) to depend
# on this oneshot, so migrations are guaranteed to be in place before any
# process opens a connection.
#
# To export an env var so the longruns inherit it via /command/with-contenv,
# write a single-line file under /run/s6/container_environment/<NAME>.
set -euo pipefail

: "${BRAIN_DATABASE_URL:?BRAIN_DATABASE_URL must be set}"
: "${BIRD_BRAIN_SHARED_SECRET:?BIRD_BRAIN_SHARED_SECRET must be set}"
: "${BIRD_PUBLIC_URL:?BIRD_PUBLIC_URL must be set (scheme + host, e.g. https://finch.example.com)}"

wait_for_postgres() {
  local host="${BIRD_DB_HOST:-postgres}"
  local port="${BIRD_DB_PORT:-5432}"
  local user="${BIRD_DB_USER:-finch}"
  local tries=30
  until PGPASSWORD="${BIRD_DB_PASSWORD:-finch}" psql -h "$host" -p "$port" -U "$user" -d postgres -c 'select 1' >/dev/null 2>&1; do
    tries=$((tries - 1))
    if [ "$tries" -le 0 ]; then
      echo "finch-init: postgres not reachable at ${host}:${port}" >&2
      exit 1
    fi
    sleep 1
  done
}

ensure_secret_key_base() {
  # In this appliance image we don't ship Rails encrypted credentials —
  # RAILS_MASTER_KEY is intentionally not required. Rails 7+ accepts a raw
  # SECRET_KEY_BASE env var for session signing. If the operator hasn't
  # provided one, mint a fresh 64-byte hex value per container lifetime.
  # Sessions don't survive container restarts, which is the correct
  # behaviour for a stateless appliance.
  if [ -z "${SECRET_KEY_BASE:-}" ]; then
    # 64 bytes of random hex from /dev/urandom — matches `openssl rand -hex 64`
    # but doesn't require openssl in the runtime image. od reads exactly N
    # bytes (avoids pipe-close / SIGPIPE under set -o pipefail).
    SECRET_KEY_BASE=$(od -An -tx1 -N 64 /dev/urandom | tr -d ' \n')
    echo "finch-init: generated ephemeral SECRET_KEY_BASE for this container lifetime"
  fi
  mkdir -p /run/s6/container_environment
  printf '%s' "$SECRET_KEY_BASE" > /run/s6/container_environment/SECRET_KEY_BASE
  chmod 640 /run/s6/container_environment/SECRET_KEY_BASE
  chown root:finch /run/s6/container_environment/SECRET_KEY_BASE
  chmod 750 /run/s6/container_environment
  chown root:finch /run/s6/container_environment
  export SECRET_KEY_BASE
}

run_brain_migrations() {
  # `brain migrate up` exits non-zero on a goose dirty state (an earlier
  # partial migration). Catch that specifically and surface a recovery
  # hint instead of letting the container restart-loop opaquely.
  if ! /usr/local/bin/brain migrate up 2>&1; then
    cat >&2 <<'HINT'
finch-init: brain migrate up FAILED.

If the failure is a goose "dirty database version" error, a previous run
crashed mid-migration and the schema_migrations table is in an inconsistent
state. Recover from the host with:

  make finch-migrate-recover

That target shells into the running container and rolls back the dirty
version so finch-init can complete on the next restart.
HINT
    exit 1
  fi
}

echo "finch-init: waiting for postgres..."
wait_for_postgres

echo "finch-init: ensuring SECRET_KEY_BASE..."
ensure_secret_key_base

echo "finch-init: running brain migrations (goose)..."
run_brain_migrations

echo "finch-init: running bird db:prepare..."
( cd /rails && ./bin/rails db:prepare )

echo "finch-init: ready"
