#!/usr/bin/env bash
# tdd-stop-gate.sh -- Stop hook: verify all tests pass before an agent completes.
# Blocks the agent from finishing if any test fails.
# Input: JSON on stdin from Claude Code Stop hook.

set -euo pipefail

# Consume stdin (required but we don't need the stop event data)
cat > /dev/null

PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$PROJECT_DIR"

# Check if there are any test files at all
TEST_COUNT=$(find . -name '*_test.go' -not -path './vendor/*' | wc -l | tr -d ' ')
if [[ "$TEST_COUNT" -eq 0 ]]; then
  echo "No test files found. Stop gate passed (no tests to verify)."
  exit 0
fi

# Run the full test suite
TEST_OUTPUT=$(go test ./... -race -count=1 -timeout=120s 2>&1) || true

if echo "$TEST_OUTPUT" | grep -q "^FAIL"; then
  echo "$TEST_OUTPUT" | tail -20
  echo ""
  jq -n '{
    "decision": "block",
    "reason": "Tests are failing. Fix all test failures before completing."
  }'
  exit 0
fi

# Tests pass
PASS_COUNT=$(echo "$TEST_OUTPUT" | grep -c '^ok' || echo "0")
echo "All tests pass ($PASS_COUNT packages). Stop gate passed."
exit 0
