#!/usr/bin/env bash
# scripts/tdd-guard-no-tests.sh — PreToolUse guard for bird-tdd-green.
#
# Blocks any Edit/Write to spec/**. GREEN only writes implementation in app/ or lib/.
#
# Reads tool input JSON from stdin (Claude Code PreToolUse contract). Extracts
# the file_path field. Exits 2 (block) with a message on stderr if the path is
# under spec/, exits 0 (allow) otherwise.

set -euo pipefail

input="$(cat)"
file_path=""
if command -v jq >/dev/null 2>&1; then
  file_path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.path // empty' 2>/dev/null || true)"
fi
if [[ -z "$file_path" ]]; then
  file_path="$(printf '%s' "$input" | ruby -rjson -e '
    begin
      d = JSON.parse(STDIN.read)
      ti = d["tool_input"] || {}
      print(ti["file_path"] || ti["path"] || "")
    rescue
      print ""
    end' 2>/dev/null || true)"
fi

if [[ -z "$file_path" ]]; then
  exit 0
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
rel="${file_path#"$ROOT/"}"

# Block spec/ edits. Allow everything else (app/, lib/, config/, etc.).
case "$rel" in
  spec/*|*/spec/*)
    echo "BLOCKED: bird-tdd-green cannot edit spec files (attempted: $rel). Test files are off-limits in the GREEN phase — write implementation in app/ or lib/." >&2
    exit 2
    ;;
  *)
    exit 0
    ;;
esac
