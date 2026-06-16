#!/usr/bin/env bash
# run_ce_arms.sh — Context Engine value factorial experiment runner
#
# Runs five controlled arms for bird-interact to isolate the CE's contribution
# to success rate and token consumption:
#
#   A0  noop  + disable all kb_oracle tools  + user_sim on   (schema+user only)
#   A1  noop  + kb_oracle on                 + user_sim on   (flat KB + sim — baseline)
#   A2  Brain + kb_oracle off                + user_sim on   (CE + sim — PRIMARY)
#   A3  Brain + kb_oracle off                + ask_user off  (CE only, no sim)
#   A4  noop  + kb_oracle on                 + ask_user off  (flat KB, no sim)
#
# Primary verdict: A2 − A1 (pure CE value, content and sim held constant)
# Secondary:       A3 − A4 (CE value without disambiguation crutch)
# Floor:           A0 (schema-only baseline)
#
# Prerequisites:
#   tasting benchmark setup bird-interact@1.0.0
#   Brain running (make dev in ship/) — BRAIN_PROJECT_MCP_URL exported
#   ANTHROPIC_API_KEY exported
#
# Usage:
#   ./scripts/run_ce_arms.sh [--slice SLICE] [--tasks N] [--seed N] [--arms A0,A1,A2]
#   ./scripts/run_ce_arms.sh --slice solar_panel --tasks 10    # quick smoke
#   ./scripts/run_ce_arms.sh --slice solar_panel              # full slice
#   ./scripts/run_ce_arms.sh                                  # all 10 domains
#
# After a run:
#   tasting run diff <A1-run-id> <A2-run-id>
#   — look for infra_state_hash match, exec_accuracy [sto], retrieval_pct_invoked

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TASTING_DIR="$(dirname "$SCRIPT_DIR")"
BENCHMARK="bird-interact@1.0.0"
ENGINE_BRAIN="${TASTING_DIR}/engines/brain.engine.yaml"
ENGINE_NOOP="${TASTING_DIR}/engines/noop.engine.yaml"
PROMPT_NEUTRAL="${TASTING_DIR}/benchmarks/${BENCHMARK}/system_prompt_neutral.txt"

# ── defaults ──────────────────────────────────────────────────────────────────
SLICE="all"
TASKS_FLAG=""
SEED_FLAG=""
ARMS="A0,A1,A2,A3,A4"  # run all arms by default
WORKERS=1

# ── parse args ────────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case $1 in
        --slice)        SLICE="$2"; shift 2 ;;
        --tasks)        TASKS_FLAG="--tasks $2"; shift 2 ;;
        --seed)         SEED_FLAG="--seed $2"; shift 2 ;;
        --arms)         ARMS="$2"; shift 2 ;;
        --engine-brain) ENGINE_BRAIN="$2"; shift 2 ;;
        --workers)      WORKERS="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,35p' "$0"; exit 0 ;;
        *)
            echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

# ── guards ────────────────────────────────────────────────────────────────────
if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
    echo "Error: ANTHROPIC_API_KEY not set" >&2; exit 1
fi
if ! command -v tasting &>/dev/null; then
    echo "Error: tasting not found — activate venv: source .venv/bin/activate" >&2; exit 1
fi

# A2/A3 require Brain to be configured
need_brain=false
[[ "$ARMS" == *A2* ]] && need_brain=true
[[ "$ARMS" == *A3* ]] && need_brain=true
if $need_brain && [[ -z "${BRAIN_PROJECT_MCP_URL:-}" ]]; then
    echo "Error: BRAIN_PROJECT_MCP_URL not set (needed for A2/A3 arms)" >&2; exit 1
fi

# ── common flags ──────────────────────────────────────────────────────────────
WORKERS_FLAG=""
[[ "$WORKERS" -gt 1 ]] && WORKERS_FLAG="--workers $WORKERS"
COMMON="--benchmark $BENCHMARK --slice $SLICE ${TASKS_FLAG} ${SEED_FLAG} \
    --system-prompt $PROMPT_NEUTRAL --keep-infra ${WORKERS_FLAG}"

# Track run IDs for summary
declare -A RUN_IDS

run_arm() {
    local arm=$1; shift
    local label=$1; shift
    local extra_flags="$*"

    # Unset TASTING_DB_NAME so the orchestrator always injects the correct
    # database for this slice. Without this, a leftover value from a previous
    # run or the shell environment silently poisons every db_exec call.
    unset TASTING_DB_NAME

    echo ""
    echo "═══════════════════════════════════════════"
    echo " Running arm ${arm}: ${label}"
    echo "═══════════════════════════════════════════"

    # Capture the run ID from tasting output (last line containing "run_report:")
    local output
    # shellcheck disable=SC2086
    output=$(tasting run ${COMMON} ${extra_flags} 2>&1 | tee /dev/stderr)
    local run_id
    run_id=$(echo "$output" | grep -oE 'run_[0-9a-f]{12}' | tail -1 || true)
    if [[ -n "$run_id" ]]; then
        RUN_IDS[$arm]="$run_id"
        echo "[${arm}] run_id: ${run_id}"
    fi
}

# ── tool disable sets ─────────────────────────────────────────────────────────
# A0: kb_oracle tools disabled (no KB, schema only)
KB_ORACLE_TOOLS="--disable-tool get_all_external_knowledge_names \
    --disable-tool get_knowledge_definition \
    --disable-tool get_all_knowledge_definitions"

# A2/A3 (Brain arms): db_exec schema-inspection tools disabled.
# Brain already contains schema notes and column meanings. Keeping get_schema/
# get_column_meanings in Brain arms would give them two schema channels and
# inflate their advantage unfairly. Only execute_sql and submit_sql remain
# from db_exec — the minimum needed to run and submit SQL.
DB_SCHEMA_TOOLS="--disable-tool get_schema \
    --disable-tool get_column_meanings \
    --disable-tool get_all_column_meanings \
    --disable-tool get_column_meaning"

# ── run selected arms ─────────────────────────────────────────────────────────
echo "Experiment: $BENCHMARK / $SLICE"
echo "Arms to run: $ARMS"
echo "Neutral system prompt: $PROMPT_NEUTRAL"
echo ""
echo "Tool surfaces:"
echo "  A0: db_exec schema + user_sim  (no KB)"
echo "  A1: db_exec schema + kb_oracle + user_sim"
echo "  A2: Brain (domain KB + schema) + user_sim  [no db_exec schema tools]"
echo "  A3: Brain (domain KB + schema)  [no db_exec schema tools, no sim]"
echo "  A4: db_exec schema + kb_oracle  [no sim]"
echo ""

[[ "$ARMS" == *A0* ]] && run_arm A0 "noop + no KB + user_sim (schema+user floor)" \
    "--engine $ENGINE_NOOP ${KB_ORACLE_TOOLS}"

[[ "$ARMS" == *A1* ]] && run_arm A1 "noop + kb_oracle + user_sim (specialised-tools baseline)" \
    "--engine $ENGINE_NOOP"

[[ "$ARMS" == *A2* ]] && run_arm A2 "Brain + user_sim (pure CE — PRIMARY)" \
    "--engine $ENGINE_BRAIN ${DB_SCHEMA_TOOLS}"

[[ "$ARMS" == *A3* ]] && run_arm A3 "Brain only (no sim, no schema tools)" \
    "--engine $ENGINE_BRAIN ${DB_SCHEMA_TOOLS} --disable-tool ask_user"

[[ "$ARMS" == *A4* ]] && run_arm A4 "noop + kb_oracle + no user_sim (control for A3)" \
    "--engine $ENGINE_NOOP --disable-tool ask_user"

# ── summary ───────────────────────────────────────────────────────────────────
echo ""
echo "═══════════════════════════════════════════"
echo " Arm run IDs"
echo "═══════════════════════════════════════════"
for arm in A0 A1 A2 A3 A4; do
    if [[ -n "${RUN_IDS[$arm]:-}" ]]; then
        echo "  ${arm}: ${RUN_IDS[$arm]}"
    fi
done

echo ""
echo "═══════════════════════════════════════════"
echo " Primary comparison (A1 vs A2 — pure CE value)"
echo "═══════════════════════════════════════════"
if [[ -n "${RUN_IDS[A1]:-}" && -n "${RUN_IDS[A2]:-}" ]]; then
    tasting run diff "${RUN_IDS[A1]}" "${RUN_IDS[A2]}"
    echo ""
    echo "Key checks:"
    echo "  infra_state_hash      — must match (same DB state)"
    echo "  retrieval_pct_invoked — A2 must be >> 0 (trust gate; prompt change must work)"
    echo "  retrieval_recall@5    — did Brain retrieve the right KB items?"
    echo "  exec_accuracy         — A2−A1 is the CE value number"
    echo "  cost_usd_per_task     — A2 vs A1 token cost"
else
    echo "  (A1 and/or A2 not run — skipping diff)"
fi

if [[ -n "${RUN_IDS[A3]:-}" && -n "${RUN_IDS[A4]:-}" ]]; then
    echo ""
    echo "═══════════════════════════════════════════"
    echo " Secondary comparison (A4 vs A3 — CE vs flat KB, no sim)"
    echo "═══════════════════════════════════════════"
    tasting run diff "${RUN_IDS[A4]}" "${RUN_IDS[A3]}"
fi
