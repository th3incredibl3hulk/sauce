#!/usr/bin/env bash
# tdd-guard-tests-only.sh — PreToolUse guard for the brain-tdd-red agent.
# Blocks edits to non-test files. Only *_test.go files are allowed.
# Used by: brain-tdd-red agent (via PreToolUse hook on Edit|Write)
#
# Claude Code PreToolUse hooks receive the tool input as JSON on stdin.
# Exit 0 = allow, exit 2 = block.
set -euo pipefail

INPUT="$(cat)"

# Extract file_path from the JSON input
FILE_PATH="$(echo "$INPUT" | jq -r '.file_path // .path // empty' 2>/dev/null || true)"

if [[ -z "$FILE_PATH" ]]; then
  # No file path found — allow (might be a non-file operation)
  exit 0
fi

# Check if the file is a Go test file
if [[ "$FILE_PATH" == *_test.go ]]; then
  exit 0
fi

echo "BLOCKED: brain-tdd-red cannot edit implementation files. Only test files (*_test.go) are allowed."
exit 2
