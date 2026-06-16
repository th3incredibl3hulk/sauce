# Smoke test — Octopodus & Finch on BIRD-Interact

> **Date:** 2026-05-06
> **Branch:** `feature/tasting`
> **Slice:** `selected_database=solar_panel`, `--limit 2`, `--official`
> **Status:** First end-to-end run of the four `bird-interact-*` cells
> against live engines. Pipeline-wiring smoke passes; metric-side gaps
> surfaced. No production claims made — this is a wiring-check, not an
> evaluation.

---

## TL;DR

- **`tasting validate` passes for all four cells** (after the Octopodus
  cell-yaml fix below).
- **Pipeline plumbing works end-to-end** on both engines: orchestrator
  loop, MCP transport (stdio + HTTP), evaluator dispatch, run-dir
  layout, `verdicts.jsonl` and `report.{md,json}`.
- **Retrieval metrics are 0 across the board.** The plumbing executes;
  the data flow has multiple breaks below the metrics line.
- **Two of four `tasting run` runs were skipped** to avoid burning ~$2
  of API spend on configurations that are known broken at the runner /
  setup level (see §"Skipped runs").
- **Six real gaps surfaced** — all have concrete file/line pointers and
  ordered fix recommendations at the bottom.

---

## Results matrix

| # | Cell | validate | run | recall@5 / correct | run dir |
|---|---|---|---|---|---|
| 1 | `bird-interact-retrieval-only` (Octopodus) | ✅ after fix | ✅ executed | 0 / 0-of-2, $0, ~12 ms / task | `runs/run_2026-05-06_064604/` |
| 2 | `bird-interact-agentic` (Octopodus) | ✅ after fix | ⏭ skipped | — | — |
| 3 | `bird-interact-brain-retrieval-only` | ✅ | ✅ executed | 0 / 0-of-2, $0, ~7 ms / task | `runs/run_2026-05-06_110117/` |
| 4 | `bird-interact-brain-agentic` | ✅ | ⏭ skipped | — | — |

---

## What works (verified)

| Surface | Evidence |
|---|---|
| Cell schema + placeholder resolution | `tasting validate` exits 0 on all four cells once env vars set |
| Octopodus stdio MCP probe | `tools/list` returns 10 tools; required `{search, get, traverse}` all present |
| Brain Streamable-HTTP MCP | `initialize` + `tools/call search_notes` round-trip; bearer + `X-Finch-Tenant` enforced |
| Setup-trace emission (Wave 2D) | `setup_trace.jsonl` captured 6 `notifications/progress` events from Octopodus `ontologist` |
| Holdout gating (Wave 1C) | Smoke slice intersected the 30% deterministic holdout; CLI refused without `--official`. Ladder works. |
| Run-dir layout | `config.json`, `run.json`, `verdicts.jsonl`, `report.{md,json}`, `setup_trace.jsonl`, `traces/<task>.jsonl` all present and parseable |
| Brain bulk-import seeding | `import_to_finch.py` (pulled from `feature/bird-interact-full`) created project + imported 35 notes; pass-2 wikilink edges = 0 (corpus has no `[[wikilinks]]`) |

---

## Gaps surfaced

### G1 — Octopodus cells: `setup.mcp` uses task-level placeholders unresolvable at cell-level setup

**Location:** `tasting/cells/bird-interact-retrieval-only.yaml:36-43`,
`tasting/cells/bird-interact-agentic.yaml:50-56`.

```yaml
setup:
  mcp:
    tool: ontologist
    args:
      project: "{project}"        # → "proj-bird-{selected_database}-{run_id}"
      source: "{corpus.source}"   # → ".../hkb_json/{selected_database}"
```

The orchestrator runs `setup` once at cell scope, not per task. But
`{project}` and `{corpus.source}` both still contain task-level
`{selected_database}` (and `{run_id}`). At setup time those are
unresolved, so `ontologist` gets the literal strings `"proj-bird-{selected_database}-{run_id}"`
and `".../hkb_json/{selected_database}"`. End result: setup runs against
whatever pre-existing project the Octopodus stack has loaded, never
against the smoke slice.

This is already documented as an open item in `status.md`:

> The agentic cell setup is now a two-step operator flow (corpus convert →
> curate+ontologist via Octopodus's own MCP tools). End-to-end automation
> pending a multi-step `setup` schema or an engine-side wrapper script.

### G2 — Octopodus cells: missing `--mcp` arg + 7 env vars (PATCHED IN-PLACE)

**Location (before fix):** `bird-interact-retrieval-only.yaml:24-28` and
`bird-interact-agentic.yaml:27-31`.

Both cells set:

```yaml
mcp:
  transport: stdio
  command: ["./scripts/ce-mcp.sh"]
  env:
    OCTOPODUS_PROJECT: "{project}"
```

But `.mcp.json` (the canonical, working config) calls
`./scripts/ce-mcp.sh --mcp` with `OCTOPODUS_DATABASE_URL`,
`OCTOPODUS_EMBEDDING_URL`, `OCTOPODUS_LLM_API_KEY`,
`OCTOPODUS_SEARCH_MODE`, `OCTOPODUS_SEARCH_MAX_LIMIT`,
`OCTOPODUS_EMBEDDING_ENABLED`, `OCTOPODUS_LLM_MODEL`,
`OCTOPODUS_GRAPH_NAME`, `OCTOPODUS_LOG_LEVEL`. Without these the spawned
binary closes stdout immediately and the MCP probe dies with
`MCP server closed stdout unexpectedly`.

**Patch applied (uncommitted):** mirrored the `.mcp.json` env block into
both cells, including `--mcp` arg. After the patch both cells validate
green when the Octopodus stack is up.

### G3 — Brain returns `note_id`; harness expects `id`

**Location:** `tasting/harness/core/models.py:73-77` —
`Hit.from_dict` reads `d["id"]`. Brain's `search_notes` MCP tool returns
items shaped `{note_id, title, score, snippet, ...}`. No translation
happens between them, so even when `search_notes` returns hits, the
list-comprehension at `orchestrator.py:237` either silently produces
nothing (when the JSON parse fell through to `[]`) or would `KeyError`
on a populated list.

### G4 — `bird-interact` `resolve_reference` is not engine-id-aware

**Location:** `tasting/harness/datasets/bird_interact.py:58-65`. Returns
`f"kb-{ref_id}"` regardless of engine. BIRD-Interact gold refs are
integer KB node IDs (e.g. `4`), so the dataset emits `"kb-4"`. That
matches the Octopodus slug shape and the BM25 baseline shape; it does
**not** match Brain UUIDs.

For comparison, `tasting/harness/datasets/wixqa.py` does branch on
engine id (Octopodus/Brain → `wix-kb-{id}` slug; BM25/vector → identity).
The same pattern needs to be applied here, either via a slug column the
import sets on Brain notes, or a wrapper that maps UUID → integer.

Together with G3, this is why the `solar_panel_1`/`_2` runs scored 0
even after Brain's MCP returned valid responses.

### G5 — `claude_code_cli` runner does not support HTTP MCP transport

**Location:** `tasting/harness/runners/claude_code_cli.py:63-69`.

```python
if mcp.get("transport") != "stdio" or not mcp.get("command"):
    yield None
    return
```

For HTTP cells (Brain), `_temp_mcp_config` returns `None`, so the
spawned `claude` process is launched without `--mcp-config`. The agent
runs with **no Brain tools at all**, then either refuses or hallucinates
a SQL answer from training data. Brain-agentic is a no-op for
tool-use until this is fixed. Worth noting `claude` CLI itself does
support HTTP MCP via `mcpServers.<name>.url`; the runner just isn't
emitting that block.

### G6 — Brain `mcp_servers` activation has no public API

The Brain MCP route returns
`{"code":"not_found","error":"not found"}` for any project that has no
row in `mcp_servers`. There's no `POST /v1/projects/{pid}/mcp-servers/{server_id}`
endpoint — `mcp_admin_test.go:251` activates servers in tests via a
fake-store helper, and there's no equivalent on the public surface.

For this smoke I activated explore + admin manually:

```sql
INSERT INTO mcp_servers(project_id, server_id, active, description, updated_at)
VALUES ('<pid>', 'explore', true, 'smoke test', now()),
       ('<pid>', 'admin',   true, 'smoke test', now())
ON CONFLICT (project_id, server_id) DO UPDATE SET active = true;
```

This blocks any "external team plugs in within one working day" claim
from plan §16. An onboarding REST endpoint is required.

### G7 (cosmetic) — `scripts/ce-status.sh` exits 1 on success

**Location:** `scripts/ce-status.sh`. `set -euo pipefail` combined with
`((ok++))` (which returns the *pre-increment* value, `0`, on the first
call) trips `set -e` after the binary check. Result: the script prints
`✓ server binary` and exits 1 before checking Postgres / sidecars /
server. Doesn't affect functionality but defeats its own purpose.

Fix: `((ok=ok+1)) || true` or `ok=$((ok+1))`.

---

## Skipped runs (intentional)

**`bird-interact-agentic` (Octopodus):** same setup gap as #1 (G1). The
agent would do tool calls against an empty Octopodus project for the
solar_panel slice. Cost ~$2 with no incremental signal. Skipped.

**`bird-interact-brain-agentic`:** runner gap G5 means the agent has no
Brain tools at all. Even if it had, G3+G4 would zero-score retrieval
metrics. Cost ~$2 with no incremental signal. Skipped.

Both should be re-run after the corresponding gap is fixed.

---

## Operator runbook (what actually got us to a green pipeline)

```bash
# 1. Octopodus: bring stack up
cd poc/octopodus && make dev    # Postgres + sidecars + :8080 server

# 2. Convert solar_panel corpus → markdown-conceptnote
poc/octopodus/bin/octopodus-import-bird-interact \
  --corpus benchmarks/external/bird-interact/dataset/corpus/hkb_json/solar_panel \
  --out /tmp/bi-solar --db-id solar_panel --json
# 35 .md files emitted

# 3. Octopodus retrieval-only smoke
set -a && source poc/octopodus/.env && set +a   # OCTOPODUS_LLM_API_KEY
python3 -m tasting.harness.cli validate tasting/cells/bird-interact-retrieval-only.yaml
python3 -m tasting.harness.cli run --cell bird-interact-retrieval-only \
  --slice "selected_database=solar_panel" --limit 2 --official

# 4. Tear down Octopodus (port conflict with Brain on :8080 + :5432)
cd poc/octopodus && make down

# 5. Brain: bring up
cd ship && set -a && source .envrc && set +a
make db-up
docker exec ship-postgres-1 psql -U finch -d postgres -c "CREATE DATABASE brain;"
cd brain && make build
BRAIN_DATABASE_URL="postgres://finch:finch@localhost:5432/brain?sslmode=disable" ./bin/brain migrate up
./bin/brain serve &

# 6. Seed corpus (script lifted from feature/bird-interact-full)
git show origin/feature/bird-interact-full:benchmarks/external/bird-interact/import_to_finch.py \
  > /tmp/bi-tools/import_to_finch.py && chmod +x /tmp/bi-tools/import_to_finch.py
TENANT=$(uuidgen | tr A-Z a-z)
/tmp/bi-tools/import_to_finch.py \
  --notes-dir /tmp/bi-solar/solar_panel \
  --project-name "bi-solar-smoke" \
  --brain-url http://127.0.0.1:8080 \
  --tenant-id "$TENANT"
PID=$(curl -s http://127.0.0.1:8080/v1/projects \
       -H "Authorization: Bearer ${BIRD_BRAIN_SHARED_SECRET}" \
       -H "X-Finch-Tenant: ${TENANT}" \
       | jq -r '.projects[] | select(.name=="bi-solar-smoke") | .id')

# 7. Activate the explore MCP server (no public API — direct DB)
docker exec ship-postgres-1 psql -U finch -d brain -c \
  "INSERT INTO mcp_servers(project_id, server_id, active, description, updated_at)
   VALUES ('${PID}', 'explore', true, 'smoke', now())
   ON CONFLICT (project_id, server_id) DO UPDATE SET active = true;"

# 8. Brain retrieval-only smoke
export BRAIN_PROJECT_ID="$PID"
export BRAIN_TOKEN="${BIRD_BRAIN_SHARED_SECRET}"
export FINCH_TENANT="$TENANT"
python3 -m tasting.harness.cli run --cell bird-interact-brain-retrieval-only \
  --slice "selected_database=solar_panel" --limit 2 --official
```

---

## Recommended fix order (highest ROI first)

1. **Fix `claude_code_cli._temp_mcp_config` to emit HTTP MCP blocks**
   (`runners/claude_code_cli.py:63-99`). Unlocks every HTTP-transport
   agentic cell, not just Brain. Probably <30 lines.
2. **Engine-id-aware `resolve_reference` + Brain `note_id` adapter.**
   Either:
   (a) extend `bird_interact.py:58-65` to branch on `engine_id` and emit
   the right slug per engine, *and* materialize a `note_id ↔ kb-{int}`
   mapping at import time (e.g. set the `kb-{int}` slug as an alias on
   each Brain note so search response carries it as `id`); or
   (b) generalize `Hit.from_dict` to accept a configurable id-field name
   from the cell `tools.search`.
   Option (a) is closer to the Wave-2E design intent.
3. **Restructure Octopodus cell `setup`.** Either move setup to per-task
   scope so task-level placeholders resolve, or replace it with a
   `setup.command:` step that invokes `octopodus-import-bird-interact`
   then a small wrapper that calls `curate(path:)` and `ontologist`.
   The latter is closer to plan §3 spirit and makes the corpus shape
   explicit.
4. **Add `POST /v1/projects/{pid}/mcp-servers/{server_id}` to Brain.**
   The current "must INSERT into a private table" requirement is
   directly counter to the plan-§16 onboarding promise.
5. **`scripts/ce-status.sh` exit-code fix.** Trivial, but the script
   currently lies about service health — every smoke test starts with
   misleading information.

---

## What this does *not* tell us

- Nothing about agentic-mode behavior on either engine — both agentic
  runs were skipped pending G5.
- Nothing about retrieval *quality* — the 0/2 score is dominated by
  G1 / G3 / G4, not by the underlying engines' search ability. Brain's
  raw `search_notes` did return correct hits when given matching
  keywords (e.g. `"power capacity factor"` → 1 hit on the right note);
  the harness just couldn't score them.
- Nothing about parity with the historical baseline. P1's
  `runs/historical_solar_bench_20260504T180551/` parity check from
  `status.md` requires a working retrieval-or-agentic path first.

A second smoke pass after fixes 1-3 above land would settle most of
these.
