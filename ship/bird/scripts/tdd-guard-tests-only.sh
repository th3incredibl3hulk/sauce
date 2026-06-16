#!/usr/bin/env bash
# scripts/tdd-guard-tests-only.sh — PreToolUse guard for bird-tdd-red.
#
# Blocks any Edit/Write to a file outside spec/. RED only writes specs.
#
# Reads tool input JSON from stdin (Claude Code PreToolUse contract). Extracts
# the file_path field. Exits 2 (block) with a message on stderr if the path is
# not a spec, exits 0 (allow) otherwise.

set -euo pipefail

input="$(cat)"
# Try jq first; fall back to ruby (Bird always has Ruby).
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

# No path -> allow (let Claude Code handle it).
if [[ -z "$file_path" ]]; then
  exit 0
fi

# Normalize: strip absolute Bird-root prefix if present.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
rel="${file_path#"$ROOT/"}"

# Allow only spec/** and the test-map artifact.
case "$rel" in
  spec/*|*/spec/*)
    exit 0
    ;;
  test-map.json)
    exit 0
    ;;
  *)
    echo "BLOCKED: bird-tdd-red can only edit files under spec/ (attempted: $rel). Implementation files are off-limits in the RED phase." >&2
    exit 2
    ;;
esac
