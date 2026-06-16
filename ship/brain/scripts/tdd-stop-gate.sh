#!/usr/bin/env bash
# tdd-stop-gate.sh -- Stop hook: verify all tests pass before an agent completes.
# Blocks the agent from finishing if any test fails.
# Input: JSON on stdin from Claude Code Stop hook.
#
# Project root is the directory containing this script's parent (ship/brain/).

set -euo pipefail

# Consume stdin
cat > /dev/null

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

# Check if there are any test files at all
TEST_COUNT=$(find . -name '*_test.go' -not -path './vendor/*' | wc -l | tr -d ' ')
if [[ "$TEST_COUNT" -eq 0 ]]; then
  echo "No test files found. Stop gate passed (no tests to verify)."
  exit 0
fi

# Run the full test suite from ship/brain/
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

PASS_COUNT=$(echo "$TEST_OUTPUT" | grep -c '^ok' || echo "0")
echo "All tests pass ($PASS_COUNT packages). Stop gate passed."
exit 0
