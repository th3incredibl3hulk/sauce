#!/usr/bin/env bash
# scripts/tdd-test-map.sh — Bird (Rails/RSpec) test-code dependency graph.
#
# Generates test-map.json mapping spec files to the source files they cover.
# Used by bird-tdd-{red,green,refactor} agents at the start of every cycle.
#
# Mapping strategy (Rails/RSpec):
#   spec/<type>/<path>_spec.rb  -> app/<type>/<path>.rb            (primary heuristic)
#   spec/services/foo_spec.rb   -> app/services/foo.rb
#   spec/lib/<path>_spec.rb     -> lib/<path>.rb
#   Plus: parse `describe ClassName` to confirm class-under-test.
#
# Output schema mirrors the bootstrapper contract.
#
# Usage:
#   scripts/tdd-test-map.sh          # full graph
#   scripts/tdd-test-map.sh --changed FILE [FILE ...]  # subset

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT="${ROOT}/test-map.json"
TIMESTAMP="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# Collect spec files
SPECS=()
while IFS= read -r f; do SPECS+=("$f"); done < <(find spec -type f -name '*_spec.rb' 2>/dev/null | sort)

# Collect source files (app/ and lib/, excluding asset trees)
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(
  { find app -type f -name '*.rb' 2>/dev/null;
    find lib -type f -name '*.rb' 2>/dev/null; } | sort
)

# Build a mapping: spec -> covers (list of source files)
spec_covers() {
  local spec="$1"
  # Strip leading spec/ and trailing _spec.rb
  local rel="${spec#spec/}"
  rel="${rel%_spec.rb}"
  # Candidate locations
  local candidates=(
    "app/${rel}.rb"
    "lib/${rel}.rb"
  )
  # Also: parse `describe ClassName` and try to locate by underscored filename
  local class_name
  class_name="$(grep -E '^\s*RSpec\.describe\s+[A-Z]' "$spec" 2>/dev/null \
    | head -n1 \
    | sed -E 's/^\s*RSpec\.describe\s+([A-Za-z0-9:_]+).*/\1/')"
  if [[ -n "$class_name" ]]; then
    # Convert ClassName / Module::ClassName -> module/class_name.rb
    local file_guess
    file_guess="$(printf '%s' "$class_name" \
      | sed -E 's/::/\//g' \
      | sed -E 's/([a-z0-9])([A-Z])/\1_\2/g' \
      | tr '[:upper:]' '[:lower:]').rb"
    candidates+=("app/services/${file_guess}" "app/models/${file_guess}" "app/controllers/${file_guess}" "app/views/${file_guess}" "app/jobs/${file_guess}" "app/helpers/${file_guess}" "app/mailers/${file_guess}" "app/misc/${file_guess}" "lib/${file_guess}")
  fi
  for c in "${candidates[@]}"; do
    [[ -f "$c" ]] && printf '%s\n' "$c"
  done | sort -u
}

# Extract `describe`/`it` example names from a spec
spec_examples() {
  local spec="$1"
  grep -hE "^\s*(it|describe|context)\s+(['\"])" "$spec" 2>/dev/null \
    | sed -E "s/^\s*(it|describe|context)\s+(['\"])([^'\"]*)\\2.*/\3/" \
    | sed -E '/^\s*$/d'
}

# Extract method/class symbols from a Ruby source file
source_symbols() {
  local src="$1"
  grep -hE '^\s*(class|module|def)\s+[A-Za-z_]' "$src" 2>/dev/null \
    | sed -E 's/^\s*(class|module|def)\s+([A-Za-z0-9_:!?=]+).*/\2/' \
    | sort -u
}

# JSON-escape a single line
js() { python3 -c 'import json,sys; print(json.dumps(sys.stdin.read().rstrip("\n")))'; }

# ---- Build JSON ----
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

{
  printf '{\n'
  printf '  "generated": %s,\n' "$(printf '%s' "$TIMESTAMP" | js)"
  printf '  "language": "ruby",\n'
  printf '  "framework": "rspec",\n'

  # test_map
  printf '  "test_map": {\n'
  first=1
  for spec in "${SPECS[@]}"; do
    [[ $first -eq 0 ]] && printf ',\n'
    first=0
    printf '    %s: {\n' "$(printf '%s' "$spec" | js)"
    printf '      "tests": ['
    examples_list=()
    while IFS= read -r ex; do
      [[ -z "$ex" ]] && continue
      examples_list+=("$(printf '%s' "$ex" | js)")
    done < <(spec_examples "$spec")
    if [[ ${#examples_list[@]} -gt 0 ]]; then
      printf '%s' "${examples_list[0]}"
      for ((i=1; i<${#examples_list[@]}; i++)); do
        printf ', %s' "${examples_list[$i]}"
      done
    fi
    printf '],\n'
    printf '      "covers": ['
    covers_list=()
    while IFS= read -r c; do
      [[ -z "$c" ]] && continue
      covers_list+=("$(printf '%s' "$c" | js)")
    done < <(spec_covers "$spec")
    if [[ ${#covers_list[@]} -gt 0 ]]; then
      printf '%s' "${covers_list[0]}"
      for ((i=1; i<${#covers_list[@]}; i++)); do
        printf ', %s' "${covers_list[$i]}"
      done
    fi
    printf ']\n'
    printf '    }'
  done
  printf '\n  },\n'

  # source_map + untested
  printf '  "source_map": {\n'
  first=1
  untested_list=()
  for src in "${SOURCES[@]}"; do
    # Find specs that cover this source
    tested_by=()
    for spec in "${SPECS[@]}"; do
      while IFS= read -r c; do
        [[ "$c" == "$src" ]] && tested_by+=("$spec")
      done < <(spec_covers "$spec")
    done
    [[ $first -eq 0 ]] && printf ',\n'
    first=0
    printf '    %s: {\n' "$(printf '%s' "$src" | js)"
    printf '      "functions": ['
    syms_list=()
    while IFS= read -r s; do
      [[ -z "$s" ]] && continue
      syms_list+=("$(printf '%s' "$s" | js)")
    done < <(source_symbols "$src")
    if [[ ${#syms_list[@]} -gt 0 ]]; then
      printf '%s' "${syms_list[0]}"
      for ((i=1; i<${#syms_list[@]}; i++)); do printf ', %s' "${syms_list[$i]}"; done
    fi
    printf '],\n'
    printf '      "tested_by": ['
    if [[ ${#tested_by[@]} -gt 0 ]]; then
      # de-dupe
      uniq_tb=()
      while IFS= read -r u; do uniq_tb+=("$(printf '%s' "$u" | js)"); done < <(printf '%s\n' "${tested_by[@]}" | sort -u)
      printf '%s' "${uniq_tb[0]}"
      for ((i=1; i<${#uniq_tb[@]}; i++)); do printf ', %s' "${uniq_tb[$i]}"; done
    else
      untested_list+=("$src")
    fi
    printf ']\n'
    printf '    }'
  done
  printf '\n  },\n'

  printf '  "untested": ['
  if [[ ${#untested_list[@]} -gt 0 ]]; then
    printf '%s' "$(printf '%s' "${untested_list[0]}" | js)"
    for ((i=1; i<${#untested_list[@]}; i++)); do
      printf ', %s' "$(printf '%s' "${untested_list[$i]}" | js)"
    done
  fi
  printf ']\n'

  printf '}\n'
} > "$TMP"

mv "$TMP" "$OUT"
trap - EXIT
echo "Wrote $OUT (specs=${#SPECS[@]}, sources=${#SOURCES[@]}, untested=${#untested_list[@]})"
