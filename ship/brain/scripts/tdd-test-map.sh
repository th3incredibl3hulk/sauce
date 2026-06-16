#!/usr/bin/env bash
# tdd-test-map.sh — generates test-map.json mapping test files to source files.
# Run from the Brain project root: ./scripts/tdd-test-map.sh
# With --changed flag: ./scripts/tdd-test-map.sh --changed path/to/file.go ...
#
# Project root is the directory containing this script's parent (i.e. ship/brain/).
set -eo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

OUTPUT="test-map.json"
CHANGED_FILES=()
CHANGED_MODE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --changed)
      CHANGED_MODE=true
      shift
      while [[ $# -gt 0 && ! "$1" =~ ^-- ]]; do
        CHANGED_FILES+=("$1")
        shift
      done
      ;;
    *) shift ;;
  esac
done

# Collect all Go source and test files (excluding vendor, bin, .git)
mapfile -t ALL_GO_FILES < <(find . -name '*.go' -not -path './vendor/*' -not -path './bin/*' -not -path './.git/*' | sed 's|^\./||' | sort)

TEST_FILES=()
SOURCE_FILES=()
for f in "${ALL_GO_FILES[@]}"; do
  if [[ "$f" == *_test.go ]]; then
    TEST_FILES+=("$f")
  else
    SOURCE_FILES+=("$f")
  fi
done

# If --changed mode, filter to only affected files and their test/source counterparts
if $CHANGED_MODE && [[ ${#CHANGED_FILES[@]} -gt 0 ]]; then
  AFFECTED_DIRS=()
  for cf in "${CHANGED_FILES[@]}"; do
    cf="${cf#./}"
    dir="$(dirname "$cf")"
    AFFECTED_DIRS+=("$dir")
  done
  mapfile -t AFFECTED_DIRS < <(printf '%s\n' "${AFFECTED_DIRS[@]}" | sort -u)

  FILTERED_TEST=()
  FILTERED_SOURCE=()
  for tf in "${TEST_FILES[@]}"; do
    td="$(dirname "$tf")"
    for ad in "${AFFECTED_DIRS[@]}"; do
      if [[ "$td" == "$ad" ]]; then
        FILTERED_TEST+=("$tf")
        break
      fi
    done
  done
  for sf in "${SOURCE_FILES[@]}"; do
    sd="$(dirname "$sf")"
    for ad in "${AFFECTED_DIRS[@]}"; do
      if [[ "$sd" == "$ad" ]]; then
        FILTERED_SOURCE+=("$sf")
        break
      fi
    done
  done
  TEST_FILES=("${FILTERED_TEST[@]+"${FILTERED_TEST[@]}"}")
  SOURCE_FILES=("${FILTERED_SOURCE[@]+"${FILTERED_SOURCE[@]}"}")
fi

# Helper: convert a list of strings (one per line) to a JSON array.
to_json_array() {
  local input
  input="$(cat | grep -v '^[[:space:]]*$' || true)"
  if [[ -z "$input" ]]; then
    echo "[]"
  else
    echo "$input" | jq -R . | jq -s .
  fi
}

# Extract Go function/method names from a file via grep.
extract_functions() {
  local file="$1"
  grep -oE '^func (\([^)]+\) )?[A-Za-z_][A-Za-z0-9_]*' "$file" 2>/dev/null \
    | sed -E 's/^func (\([^)]+\) )?//' | sort -u || true
}

# Build JSON using jq
build_json() {
  local timestamp
  timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  # Build test_map: for each test file, find source files in same directory
  local test_map="{}"
  for tf in "${TEST_FILES[@]+"${TEST_FILES[@]}"}"; do
    [[ -z "$tf" ]] && continue
    local tdir
    tdir="$(dirname "$tf")"

    # Extract test function names
    local tests_json
    tests_json="$( (grep -oE '^func (Test[A-Za-z0-9_]+|Benchmark[A-Za-z0-9_]+)' "$tf" 2>/dev/null \
      | sed 's/^func //' | sort -u || true) | to_json_array)"

    # Covers: all non-test .go files in same directory
    local covers=""
    for sf in "${SOURCE_FILES[@]+"${SOURCE_FILES[@]}"}"; do
      [[ -z "$sf" ]] && continue
      if [[ "$(dirname "$sf")" == "$tdir" ]]; then
        covers+="${sf}"$'\n'
      fi
    done
    local covers_json
    covers_json="$(echo -n "$covers" | to_json_array)"

    test_map="$(echo "$test_map" | jq --arg key "$tf" --argjson tests "$tests_json" --argjson covers "$covers_json" \
      '. + {($key): {"tests": $tests, "covers": $covers}}')"
  done

  # Build source_map: for each source file, list functions and which test files cover it
  local source_map="{}"
  for sf in "${SOURCE_FILES[@]+"${SOURCE_FILES[@]}"}"; do
    [[ -z "$sf" ]] && continue
    local sdir
    sdir="$(dirname "$sf")"

    local funcs_json
    funcs_json="$(extract_functions "$sf" | to_json_array)"

    # Tested by: test files in same directory
    local tested_by=""
    for tf in "${TEST_FILES[@]+"${TEST_FILES[@]}"}"; do
      [[ -z "$tf" ]] && continue
      if [[ "$(dirname "$tf")" == "$sdir" ]]; then
        tested_by+="${tf}"$'\n'
      fi
    done
    local tested_by_json
    tested_by_json="$(echo -n "$tested_by" | to_json_array)"

    source_map="$(echo "$source_map" | jq --arg key "$sf" --argjson functions "$funcs_json" --argjson tested_by "$tested_by_json" \
      '. + {($key): {"functions": $functions, "tested_by": $tested_by}}')"
  done

  # Build untested: source files with no test file in their directory
  local untested=""
  for sf in "${SOURCE_FILES[@]+"${SOURCE_FILES[@]}"}"; do
    [[ -z "$sf" ]] && continue
    local sdir
    sdir="$(dirname "$sf")"
    local has_tests=false
    for tf in "${TEST_FILES[@]+"${TEST_FILES[@]}"}"; do
      [[ -z "$tf" ]] && continue
      if [[ "$(dirname "$tf")" == "$sdir" ]]; then
        has_tests=true
        break
      fi
    done
    if ! $has_tests; then
      untested+="${sf}"$'\n'
    fi
  done
  local untested_json
  untested_json="$(echo -n "$untested" | to_json_array)"

  jq -n \
    --arg generated "$timestamp" \
    --arg language "go" \
    --argjson test_map "$test_map" \
    --argjson source_map "$source_map" \
    --argjson untested "$untested_json" \
    '{
      generated: $generated,
      language: $language,
      test_map: $test_map,
      source_map: $source_map,
      untested: $untested
    }'
}

build_json > "$OUTPUT"
echo "Generated $OUTPUT ($(wc -l < "$OUTPUT" | tr -d ' ') lines)"
