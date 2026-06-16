#!/usr/bin/env bash
# tdd-guard-no-tests.sh — PreToolUse guard for the brain-tdd-green agent.
# Blocks edits to test files. Only implementation files are allowed.
# Used by: brain-tdd-green agent (via PreToolUse hook on Edit|Write)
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
  echo "BLOCKED: brain-tdd-green cannot edit test files. Only implementation files are allowed."
  exit 2
fi

exit 0
