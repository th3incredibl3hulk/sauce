#!/usr/bin/env bash
# throttle-smoke.sh — Manual smoke harness for sauce-23by (Rack::Attack throttle rules).
#
# PURPOSE
#   Walks all seven throttle rules configured in Bird's rack_attack initializer,
#   spoofs X-Forwarded-For per rule, and asserts the (limit+1)-th request returns
#   429 with a Retry-After header in the expected range.
#
# REQUIREMENTS
#   - BIRD_LOOPBACK_SAFELIST=0 MUST be set on the booted Bird process (inline,
#     not shell-wide). Without this, 127.0.0.1 is safelisted and throttles never
#     fire from loopback. There is no introspection endpoint — this script cannot
#     verify the server was started correctly; it can only check that Bird is up.
#   - First positional argument: base URL of the Bird server (default: http://localhost:3000).
#   - Optional: tail -f ship/bird/log/development.log | grep rack-attack in another
#     terminal to see throttle events in real time (best-effort, not required).
#
# WHAT IT DOES NOT DO
#   - This is NOT a CI test. Do NOT add it to `make test` or any Makefile target.
#   - It does not freeze time, so oauth/token/by_ip (rule 7) cannot be isolated in
#     a shell harness — it is documented and skipped.
#
# USAGE
#   BIRD_LOOPBACK_SAFELIST=0 bin/dev          # boot Bird with safelist off
#   ship/scripts/throttle-smoke.sh [BASE_URL]  # in another shell

set -euo pipefail

# ── Temp file management ───────────────────────────────────────────────────────

BODY_FILE="/tmp/throttle-body-$$"
HEADERS_FILE="/tmp/throttle-headers-$$"

cleanup() {
  rm -f "$BODY_FILE" "$HEADERS_FILE"
}
trap cleanup EXIT

# ── Argument parsing ───────────────────────────────────────────────────────────

BASE_URL="${1:-http://localhost:3000}"
# Strip trailing slash
BASE_URL="${BASE_URL%/}"

# ── Counters ───────────────────────────────────────────────────────────────────

PASS_COUNT=0
FAIL_COUNT=0
RESULTS=()

# ── Helpers ────────────────────────────────────────────────────────────────────

# fire_request <extra curl args...>
# Writes status code to stdout, body to $BODY_FILE, headers to $HEADERS_FILE.
# curl exit codes: 22 = HTTP error with --fail, but we don't use --fail here.
# A 429 is a valid response — don't let curl treat it as an error.
fire_request() {
  local status
  status=$(curl -s \
    -o "$BODY_FILE" \
    -w '%{http_code}' \
    -D "$HEADERS_FILE" \
    "$@") || true

  if [ -z "$status" ] || [ "$status" = "000" ]; then
    printf '\n' >&2
    printf 'ERROR: curl failed to get an HTTP response (status: empty/000).\n' >&2
    printf '       Likely connection refused, DNS failure, or Bird crashed mid-run.\n' >&2
    printf '       Check Bird is still up at %s/up and re-run.\n' "$BASE_URL" >&2
    exit 1
  fi

  printf '%s' "$status"
}

# retry_after_value — parse Retry-After integer from $HEADERS_FILE
retry_after_value() {
  grep -i '^retry-after:' "$HEADERS_FILE" \
    | head -1 \
    | sed 's/[Rr]etry-[Aa]fter:[[:space:]]*//' \
    | tr -d '[:space:]\r'
}

# record_pass <rule_name>
record_pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  RESULTS+=("[PASS] $1")
  printf '[PASS] %s\n' "$1"
}

# record_fail <rule_name> <reason>
record_fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  RESULTS+=("[FAIL] $1 — $2")
  printf '[FAIL] %s — %s\n' "$1" "$2"
}

# check_oauth_body — verifies body == {"error":"rate_limit_exceeded"}
check_oauth_body() {
  local body
  body=$(cat "$BODY_FILE")
  if [ "$body" = '{"error":"rate_limit_exceeded"}' ]; then
    return 0
  else
    return 1
  fi
}

# check_html_body — verifies body contains "Too many attempts"
check_html_body() {
  grep -q 'Too many attempts' "$BODY_FILE"
}

# validate_429 <rule_name> <period_secs> <is_oauth>
#   Expects $BODY_FILE and $HEADERS_FILE to be populated by the last request.
#   is_oauth: "1" → check JSON body; "0" → check HTML body.
validate_429() {
  local rule="$1"
  local period="$2"
  local is_oauth="$3"

  local ra
  ra=$(retry_after_value)

  if [ -z "$ra" ]; then
    record_fail "$rule" "no Retry-After header on 429"
    return
  fi

  # Must be an integer
  if ! printf '%s' "$ra" | grep -qE '^[0-9]+$'; then
    record_fail "$rule" "Retry-After not an integer: '$ra'"
    return
  fi

  if [ "$ra" -lt 1 ] || [ "$ra" -gt "$period" ]; then
    record_fail "$rule" "Retry-After=$ra out of range [1,$period]"
    return
  fi

  if [ "$is_oauth" = "1" ]; then
    if ! check_oauth_body; then
      local body
      body=$(cat "$BODY_FILE")
      record_fail "$rule" "wrong JSON body on 429: '$body'"
      return
    fi
  else
    if ! check_html_body; then
      record_fail "$rule" "body missing 'Too many attempts' on 429"
      return
    fi
  fi

  record_pass "$rule"
}

# ── Pre-flight ─────────────────────────────────────────────────────────────────

printf '=%.0s' {1..78}; printf '\n'
printf 'throttle-smoke.sh — sauce-23by Rack::Attack manual smoke harness\n'
printf '=%.0s' {1..78}; printf '\n'
printf 'Target:  %s\n' "$BASE_URL"
printf '\n'
printf 'IMPORTANT: BIRD_LOOPBACK_SAFELIST=0 must be set on the Bird process,\n'
printf 'NOT in this shell. Boot Bird with:\n'
printf '  BIRD_LOOPBACK_SAFELIST=0 bin/dev   (from ship/)\n'
printf '  or: BIRD_LOOPBACK_SAFELIST=0 bin/rails s   (from ship/bird/)\n'
printf '\n'
printf 'Probing Bird health at %s/up ...\n' "$BASE_URL"
if ! curl -fsSI "$BASE_URL/up" >/dev/null 2>&1; then
  printf 'ERROR: Bird is not reachable at %s/up. Aborting.\n' "$BASE_URL" >&2
  printf '       Boot Bird first: BIRD_LOOPBACK_SAFELIST=0 bin/rails s -p <PORT>\n' >&2
  exit 1
fi
printf 'Bird is up. Starting rule tests...\n\n'

# ── Rule 1: oauth/client_id ────────────────────────────────────────────────────
# Limit: 25/60s, discriminator: oauth_client_id (HTTP Basic)
# XFF: 203.0.113.21 (constant — oauth/ip ticks alongside but won't trip at 25 < 40)
# Send Basic auth on every request; do NOT send client_id= form param.
{
  RULE="oauth/client_id"
  LIMIT=25
  PERIOD=60
  XFF="203.0.113.21"
  BASIC_AUTH=$(printf 'smoke-client:smoke-secret' | base64)
  PATH_URL="$BASE_URL/oauth/token"

  printf 'Testing rule: %s (limit=%d period=%ds) ...\n' "$RULE" "$LIMIT" "$PERIOD"

  status="000"
  for i in $(seq 1 $LIMIT); do
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -H "Authorization: Basic $BASIC_AUTH" \
      "$PATH_URL")
    if [ "$status" = "429" ]; then
      record_fail "$RULE" "throttled early at request $i (expected first $LIMIT to be non-429)"
      printf '\n' >&2
      printf 'HINT: a previous smoke run may not have cooled down. Rack::Attack throttles\n' >&2
      printf '      use a 60s window — restart Bird to clear the in-memory counters, or\n' >&2
      printf '      wait at least 60s before re-running. Cascading further rules would\n' >&2
      printf '      produce the same misleading failure for every remaining rule, so aborting.\n' >&2
      exit 1
    fi
  done

  if [ "$status" != "429" ]; then
    # Fire the limit+1-th request
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -H "Authorization: Basic $BASIC_AUTH" \
      "$PATH_URL")

    if [ "$status" != "429" ]; then
      record_fail "$RULE" "request $((LIMIT+1)) returned $status, expected 429"
    else
      validate_429 "$RULE" "$PERIOD" "1"
    fi
  fi
}

# ── Rule 2: oauth/ip ──────────────────────────────────────────────────────────
# Limit: 40/30s, discriminator: bucket_ip → XFF
# Send NEITHER Basic auth NOR client_id= — oauth_client_id returns nil,
# so only oauth/ip and oauth/token/by_ip tick. oauth/ip's smaller bucket trips first.
{
  RULE="oauth/ip"
  LIMIT=40
  PERIOD=30
  XFF="203.0.113.22"
  PATH_URL="$BASE_URL/oauth/token"

  printf 'Testing rule: %s (limit=%d period=%ds) ...\n' "$RULE" "$LIMIT" "$PERIOD"

  status="000"
  for i in $(seq 1 $LIMIT); do
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      "$PATH_URL")
    if [ "$status" = "429" ]; then
      record_fail "$RULE" "throttled early at request $i (expected first $LIMIT to be non-429)"
      printf '\n' >&2
      printf 'HINT: a previous smoke run may not have cooled down. Rack::Attack throttles\n' >&2
      printf '      use a 60s window — restart Bird to clear the in-memory counters, or\n' >&2
      printf '      wait at least 60s before re-running. Cascading further rules would\n' >&2
      printf '      produce the same misleading failure for every remaining rule, so aborting.\n' >&2
      exit 1
    fi
  done

  if [ "$status" != "429" ]; then
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      "$PATH_URL")

    if [ "$status" != "429" ]; then
      record_fail "$RULE" "request $((LIMIT+1)) returned $status, expected 429"
    else
      validate_429 "$RULE" "$PERIOD" "1"
    fi
  fi
}

# ── Rule 3: invite_accept/ip ──────────────────────────────────────────────────
# Limit: 40/60s, discriminator: bucket_ip → XFF
# Path uses a smoke token that won't exist in DB — 404/422 is fine for non-429 requests.
{
  RULE="invite_accept/ip"
  LIMIT=40
  PERIOD=60
  XFF="203.0.113.23"
  PATH_URL="$BASE_URL/invites/finch/smoke-token/accept"

  printf 'Testing rule: %s (limit=%d period=%ds) ...\n' "$RULE" "$LIMIT" "$PERIOD"

  status="000"
  for i in $(seq 1 $LIMIT); do
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      "$PATH_URL")
    if [ "$status" = "429" ]; then
      record_fail "$RULE" "throttled early at request $i (expected first $LIMIT to be non-429)"
      printf '\n' >&2
      printf 'HINT: a previous smoke run may not have cooled down. Rack::Attack throttles\n' >&2
      printf '      use a 60s window — restart Bird to clear the in-memory counters, or\n' >&2
      printf '      wait at least 60s before re-running. Cascading further rules would\n' >&2
      printf '      produce the same misleading failure for every remaining rule, so aborting.\n' >&2
      exit 1
    fi
  done

  if [ "$status" != "429" ]; then
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      "$PATH_URL")

    if [ "$status" != "429" ]; then
      record_fail "$RULE" "request $((LIMIT+1)) returned $status, expected 429"
    else
      validate_429 "$RULE" "$PERIOD" "0"
    fi
  fi
}

# ── Rule 4: login/email ───────────────────────────────────────────────────────
# Limit: 20/60s, discriminator: normalised email
# Rotate XFF per request (203.0.113.24 ... 203.0.113.44) so auth/ip (80/60s)
# doesn't trip first. Same email throughout exercises the email bucket.
{
  RULE="login/email"
  LIMIT=20
  PERIOD=60
  EMAIL="smoke-test@example.com"
  PATH_URL="$BASE_URL/login"
  XFF_BASE="203.0.113"
  XFF_START=24

  printf 'Testing rule: %s (limit=%d period=%ds) ...\n' "$RULE" "$LIMIT" "$PERIOD"

  # Bucket discriminator is the `login` form param normalised
  # (downcase + strip), parsed at rack_attack.rb:199 via Rack::Utils.parse_nested_query.
  # The rodauth login route uses top-level `login`/`password` params, not user[email].
  status="000"
  for i in $(seq 1 $LIMIT); do
    XFF_OCTET=$((XFF_START + i - 1))
    XFF="${XFF_BASE}.${XFF_OCTET}"
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -d "login=${EMAIL}&password=wrong-${i}" \
      "$PATH_URL")
    if [ "$status" = "429" ]; then
      record_fail "$RULE" "throttled early at request $i (expected first $LIMIT to be non-429)"
      printf '\n' >&2
      printf 'HINT: a previous smoke run may not have cooled down. Rack::Attack throttles\n' >&2
      printf '      use a 60s window — restart Bird to clear the in-memory counters, or\n' >&2
      printf '      wait at least 60s before re-running. Cascading further rules would\n' >&2
      printf '      produce the same misleading failure for every remaining rule, so aborting.\n' >&2
      exit 1
    fi
  done

  if [ "$status" != "429" ]; then
    # limit+1-th request: use next IP
    XFF_OCTET=$((XFF_START + LIMIT))
    XFF="${XFF_BASE}.${XFF_OCTET}"
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -d "login=${EMAIL}&password=wrong-final" \
      "$PATH_URL")

    if [ "$status" != "429" ]; then
      record_fail "$RULE" "request $((LIMIT+1)) returned $status, expected 429"
    else
      validate_429 "$RULE" "$PERIOD" "0"
    fi
  fi
}

# ── Rule 5: auth/ip ───────────────────────────────────────────────────────────
# Limit: 80/60s, discriminator: bucket_ip → XFF
# Use a distinct email per request to avoid login/email (20/60s) tripping first.
{
  RULE="auth/ip"
  LIMIT=80
  PERIOD=60
  XFF="203.0.113.50"
  PATH_URL="$BASE_URL/login"

  printf 'Testing rule: %s (limit=%d period=%ds) ...\n' "$RULE" "$LIMIT" "$PERIOD"

  status="000"
  for i in $(seq 1 $LIMIT); do
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -d "login=authip-${i}@example.com&password=wrong" \
      "$PATH_URL")
    if [ "$status" = "429" ]; then
      record_fail "$RULE" "throttled early at request $i (expected first $LIMIT to be non-429)"
      printf '\n' >&2
      printf 'HINT: a previous smoke run may not have cooled down. Rack::Attack throttles\n' >&2
      printf '      use a 60s window — restart Bird to clear the in-memory counters, or\n' >&2
      printf '      wait at least 60s before re-running. Cascading further rules would\n' >&2
      printf '      produce the same misleading failure for every remaining rule, so aborting.\n' >&2
      exit 1
    fi
  done

  if [ "$status" != "429" ]; then
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -d "login=authip-final@example.com&password=wrong" \
      "$PATH_URL")

    if [ "$status" != "429" ]; then
      record_fail "$RULE" "request $((LIMIT+1)) returned $status, expected 429"
    else
      validate_429 "$RULE" "$PERIOD" "0"
    fi
  fi
}

# ── Rule 6: remember/ip ───────────────────────────────────────────────────────
# Limit: 80/60s, discriminator: bucket_ip → XFF
# Requires Cookie: _remember=smoke to enter the remember-me path.
# Use distinct emails to avoid login/email bucket; distinct from auth/ip XFF.
{
  RULE="remember/ip"
  LIMIT=80
  PERIOD=60
  XFF="203.0.113.51"
  PATH_URL="$BASE_URL/login"

  printf 'Testing rule: %s (limit=%d period=%ds) ...\n' "$RULE" "$LIMIT" "$PERIOD"

  status="000"
  for i in $(seq 1 $LIMIT); do
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -H "Cookie: _remember=smoke" \
      -d "login=rememberip-${i}@example.com&password=wrong" \
      "$PATH_URL")
    if [ "$status" = "429" ]; then
      record_fail "$RULE" "throttled early at request $i (expected first $LIMIT to be non-429)"
      printf '\n' >&2
      printf 'HINT: a previous smoke run may not have cooled down. Rack::Attack throttles\n' >&2
      printf '      use a 60s window — restart Bird to clear the in-memory counters, or\n' >&2
      printf '      wait at least 60s before re-running. Cascading further rules would\n' >&2
      printf '      produce the same misleading failure for every remaining rule, so aborting.\n' >&2
      exit 1
    fi
  done

  if [ "$status" != "429" ]; then
    status=$(fire_request \
      -X POST \
      -H "X-Forwarded-For: $XFF" \
      -H "Cookie: _remember=smoke" \
      -d "login=rememberip-final@example.com&password=wrong" \
      "$PATH_URL")

    if [ "$status" != "429" ]; then
      record_fail "$RULE" "request $((LIMIT+1)) returned $status, expected 429"
    else
      validate_429 "$RULE" "$PERIOD" "0"
    fi
  fi
}

# ── Rule 7: oauth/token/by_ip (SKIP) ─────────────────────────────────────────
{
  RULE="oauth/token/by_ip"
  RESULTS+=("[SKIP] $RULE")
  printf '[SKIP] %s — transitively covered by oauth/ip (40/30s) — sharing the bucket_ip discriminator with the same XFF, oauth/ip always trips first at request 41. Independent isolation requires freeze_time which a shell harness cannot provide.\n' "$RULE"
}

# ── Best-effort log check ──────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LOG_FILE="$SCRIPT_DIR/../bird/log/development.log"

if [ -f "$LOG_FILE" ]; then
  # Grep last 500 lines for rack-attack matches
  matched_count=$(tail -500 "$LOG_FILE" | grep -c '\[rack-attack\]' || true)
  printf '\nlog subscriber emitted %d [rack-attack] matched= lines (last 500 log lines)\n' "$matched_count"
else
  printf '\n(ship/bird/log/development.log not found — skipping log check)\n'
fi

# ── Summary ────────────────────────────────────────────────────────────────────

printf '\n'
printf '=%.0s' {1..78}; printf '\n'
printf 'Summary\n'
printf '=%.0s' {1..78}; printf '\n'
printf 'Total rules tested: 6 (rule 7 skipped)\n'
printf 'PASS: %d   FAIL: %d\n' "$PASS_COUNT" "$FAIL_COUNT"
printf '\n'
for r in "${RESULTS[@]}"; do
  printf '  %s\n' "$r"
done
printf '\n'

printf 'Reminder: unset BIRD_LOOPBACK_SAFELIST and restart Bird before normal operation.\n'

if [ "$FAIL_COUNT" -gt 0 ]; then
  exit 1
fi

exit 0
