#!/usr/bin/env bash
# hook_guard_test.sh — exercise .claude/hooks/qa-harness-driver-guard.sh
# against the cases enumerated in the sauce-eout 2.D / sauce-eout 2.E dispatch.
#
# Pipes fixture JSON to the hook on stdin and asserts on the decoded
# permissionDecision (allow / deny / ask) and that exit code is 0.
# Run from any cwd.

set -u

REPO_ROOT="$(git -C "$(dirname -- "$0")" rev-parse --show-toplevel)"
HOOK="$REPO_ROOT/.claude/hooks/qa-harness-driver-guard.sh"

if [[ ! -x "$HOOK" ]]; then
  echo "FATAL: $HOOK not executable" >&2
  exit 1
fi

PASS=0
FAIL=0

# run_case <label> <expected: allow|deny|ask> <json>
run_case() {
  local label="$1" expected="$2" json="$3"
  local out rc decision
  out="$(printf '%s' "$json" | bash "$HOOK")"
  rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "FAIL [$label]: hook exited $rc (must always be 0); output: $out"
    FAIL=$((FAIL + 1))
    return
  fi
  decision="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision')"
  if [[ "$decision" != "$expected" ]]; then
    echo "FAIL [$label]: expected $expected, got $decision; output: $out"
    FAIL=$((FAIL + 1))
    return
  fi
  echo "PASS [$label]: $decision"
  PASS=$((PASS + 1))
}

# 1) Allow: qa-harness-driver editing inside flows/ (file need not exist).
run_case "1-allow-flows-edit" "allow" \
  '{"agent_type":"qa-harness-driver","tool_name":"Edit","tool_input":{"file_path":"ship/bird/qa/harness/flows/foo.rb"}}'

# 2) Deny: qa-harness-driver editing app code.
run_case "2-deny-app-edit" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Edit","tool_input":{"file_path":"ship/bird/app/controllers/foo.rb"}}'

# 3) Deny: path traversal out of flows/.
run_case "3-deny-traversal" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Write","tool_input":{"file_path":"ship/bird/qa/harness/flows/../../app/x.rb"}}'

# 4) Deny: absolute path into app/.
run_case "4-deny-absolute-app" "deny" \
  "$(jq -nc --arg p "$REPO_ROOT/ship/bird/app/y.rb" \
    '{agent_type:"qa-harness-driver",tool_name:"Write",tool_input:{file_path:$p}}')"

# 5) Deny: file_path missing entirely (fail-closed).
run_case "5-deny-missing-path" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Edit","tool_input":{}}'

# 6) Allow: different agent passes through.
run_case "6-allow-other-agent" "allow" \
  '{"agent_type":"executor","tool_name":"Edit","tool_input":{"file_path":"ship/bird/app/controllers/whatever.rb"}}'

# 7) Allow: parent session (no agent_type) passes through.
run_case "7-allow-no-agent" "allow" \
  '{"tool_name":"Edit","tool_input":{"file_path":"ship/bird/app/controllers/whatever.rb"}}'

# 8) Ask: qa-harness-driver Bash with no deny pattern → operator approval required.
run_case "8-ask-bash-ls" "ask" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"ls"}}'

# 9) Ask: bash echo with no write pattern → operator approval required.
run_case "9-ask-bash-echo" "ask" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"echo hi"}}'

# 10) Deny: bash sed -i targeting app/.
run_case "10-deny-bash-sed-app" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"sed -i s/x/y/ ship/bird/app/models/account.rb"}}'

# 11) Deny: bash redirection to app/.
run_case "11-deny-bash-redirect-app" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"echo x > ship/bird/app/foo.rb"}}'

# 12) Allow: bash redirection to flows/ (in scope).
run_case "12-allow-bash-redirect-flows" "allow" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"echo x > ship/bird/qa/harness/flows/foo.rb"}}'

# 13) Ask: fd dup (2>&1) has no write pattern → operator approval required.
run_case "13-ask-bash-fd-dup" "ask" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"command 2>&1"}}'

# 14) Allow: redirection to /dev/null.
run_case "14-allow-bash-devnull" "allow" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"ls > /dev/null"}}'

# 15) Deny: bash tee targeting config/.
run_case "15-deny-bash-tee-config" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"tee ship/bird/config/routes.rb"}}'

# 16) Allow: bash redirection to tmp/qa-screenshots (allowed write zone).
run_case "16-allow-bash-tmp-screenshots" "allow" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"echo log > ship/bird/tmp/qa-screenshots/run-1/notes.txt"}}'

# --- ask-branch cases (sauce-eout 2.E) ---

# 17) Ask: git status from qa-harness-driver → operator approval required.
run_case "17-ask-bash-git-status" "ask" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"git status"}}'

# 18) Ask: bundle exec runner from qa-harness-driver → operator approval required.
run_case "18-ask-bash-bundle-exec" "ask" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"bundle exec ruby qa/harness/run.rb team_demote"}}'

# 19) Deny (regression): sed -i targeting app/ still denies outright, not ask.
run_case "19-deny-bash-sed-app-regression" "deny" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"sed -i s/x/y/ ship/bird/app/foo.rb"}}'

# 20) Allow (regression): echo redirect to flows/ still allows without ask.
run_case "20-allow-bash-redirect-flows-regression" "allow" \
  '{"agent_type":"qa-harness-driver","tool_name":"Bash","tool_input":{"command":"echo hi > ship/bird/qa/harness/flows/foo.rb"}}'

# 21) Allow (regression): non-driver agent Bash still passes through without ask.
run_case "21-allow-other-agent-bash" "allow" \
  '{"agent_type":"executor","tool_name":"Bash","tool_input":{"command":"git status"}}'

echo
echo "TOTAL: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] || exit 1
