#!/usr/bin/env bash
# ce-status.sh — Check Context Engine stack health.
# Exit 0 if everything is up, non-zero otherwise.
# When called with --quiet, only prints failures.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OCTO_DIR="$REPO_ROOT/poc/octopodus"
BINARY="$OCTO_DIR/bin/server"

quiet=false
[[ "${1:-}" == "--quiet" ]] && quiet=true

ok=0
fail=0

check() {
  local name="$1" cmd="$2"
  if eval "$cmd" > /dev/null 2>&1; then
    $quiet || echo "  ✓ $name"
    ((ok++))
  else
    echo "  ✗ $name"
    ((fail++))
  fi
}

$quiet || echo "Context Engine stack status:"
$quiet || echo ""

# Binary built?
check "server binary" "[ -x '$BINARY' ]"

# Docker services
check "postgres :5432" "docker compose -f '$OCTO_DIR/docker-compose.yml' exec -T postgres pg_isready -U octopodus"
check "embed-sidecar :8081" "curl -sf http://localhost:8081/health"
check "cluster-sidecar :8082" "curl -sf http://localhost:8082/health"

# Go server
check "octopodus :8080" "curl -sf http://localhost:8080/healthz"

# Glaze UI (optional)
check "glaze UI :5173" "curl -sf http://localhost:5173"

$quiet || echo ""

if [ "$fail" -gt 0 ]; then
  echo "⚠ $fail service(s) down. Run: cd poc/octopodus && make up"
  exit 1
else
  $quiet || echo "All services healthy."
  exit 0
fi
