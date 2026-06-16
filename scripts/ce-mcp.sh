#!/usr/bin/env bash
# ce-mcp.sh — Wrapper to launch the Octopodus MCP server.
# Resolves the binary relative to the repo root so .claude/settings.json
# works for anyone who clones the repo (no hardcoded paths).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$REPO_ROOT/poc/octopodus/.env"
if [ -f "$ENV_FILE" ]; then
  set -a
  source "$ENV_FILE"
  set +a
fi
BINARY="$REPO_ROOT/poc/octopodus/bin/server"

if [ ! -x "$BINARY" ]; then
  echo "MCP server binary not found at $BINARY" >&2
  echo "Run: cd $REPO_ROOT/poc/octopodus && make server" >&2
  exit 1
fi

exec "$BINARY" "$@"
