#!/usr/bin/env bash
# check-prereqs.sh — verify the Context Engine stack is healthy
set -euo pipefail

SERVER_PORT="${CE_PORT:-8080}"
EMBED_PORT="${CE_EMBED_PORT:-8081}"
PROVE_PORT="${CE_PROVE_PORT:-8082}"
OXIGRAPH_PORT="${CE_OXIGRAPH_PORT:-7878}"
GLAZE_PORT="${CE_GLAZE_PORT:-5173}"
FAILED=0

check() {
  local name=$1 url=$2
  if curl -sf "$url" > /dev/null 2>&1; then
    printf "  %-22s OK\n" "$name"
  else
    printf "  %-22s FAILED\n" "$name" >&2
    FAILED=1
  fi
}

echo "Checking services..."
check "server       :${SERVER_PORT}" "http://localhost:${SERVER_PORT}/healthz"
check "embed-sidecar:${EMBED_PORT}" "http://localhost:${EMBED_PORT}/health"
check "prove-sidecar:${PROVE_PORT}" "http://localhost:${PROVE_PORT}/health"
check "oxigraph     :${OXIGRAPH_PORT}" "http://localhost:${OXIGRAPH_PORT}/query?query=ASK%20%7B%20%3Fs%20%3Fp%20%3Fo%20%7D"
check "glaze        :${GLAZE_PORT}" "http://localhost:${GLAZE_PORT}"

# Postgres health is implied by server being up (server connects on startup)

if [ "$FAILED" -ne 0 ]; then
  echo ""
  echo "Some services are not running. Start with: make up (Docker) or make dev (local)"
  exit 1
fi
echo ""
echo "All services healthy."
