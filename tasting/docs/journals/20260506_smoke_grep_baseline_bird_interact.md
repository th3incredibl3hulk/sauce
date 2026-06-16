# Smoke test — Grep-only baseline on BIRD-Interact

> **Date:** 2026-05-06
> **Branch:** `feature/tasting`
> **Slice:** `selected_database=solar_panel`, `--limit 3` (hkb_json) and
> `--limit 5` (finch corpus), `--official`
> **Status:** First end-to-end run of the grep cells — retrieval-only
> and agentic — against live Postgres + Anthropic SDK. Plumbing
> validates; **task completion (real `exec_accuracy` ≠ sentinel) is
> demonstrated**, but the agent scores 0% correct on this baseline by
> design. Three real gaps surfaced (one in trace shape, two in trace
> reconstructability).

---

## TL;DR

- The grep baseline ships with **two cells** (retrieval-only +
  agentic), a **Postgres docker-compose stack** with all 22
  BIRD-Interact `<db>_template` databases preloaded, and a single
  `make up && make wait` to bring it online.
- Two latent bugs unrelated to grep but uncovered by it were
  fixed in this round:
  - `bird_interact.resolve_reference` was returning `"kb-{id}"`
    unconditionally — the BM25/vector/hybrid cells silently scored
    zero recall as a result. Fix mirrors the WixQA pattern (engine-id
    aware). BM25 jumped from `recall@10 = 0.000` → `0.767` overnight.
  - `sql_exec.py` was using a `search_path` trick against a layout
    that hasn't existed since the upstream loader switched to
    one-database-per-template. Rewrote to parse the DSN and swap the
    path segment.
- **Three runs** in this session: 10 retrieval-only on hkb_json, 3
  agentic on hkb_json, 5 agentic on the canonical finch markdown
  corpus.
- **Headline numbers:**

  | Run | Cells | exec_acc | recall@5 | mrr | col_f1 | $ |
  |---|---|---|---|---|---|---|
  | retrieval-only / hkb_json (n=10) | 1 | n/a | 0.250 | 0.398 | n/a | $0.00 |
  | agentic / hkb_json (n=3) | 1 | 0/3 | 0.89 | 0.75 | ~0 | $0.36 |
  | agentic / finch corpus (n=5) | 1 | 0/5 | 0.80 | 0.69 | **0.29** | $1.63 |

- **Why 0% correct.** The agent retrieves the right concepts but
  makes domain-logic errors and (without DDL in the corpus) fabricates
  column names. Adding DDL via the finch corpus moved `col_f1` from
  ~0 → 0.29 (real columns referenced) but didn't fix exec_accuracy —
  the bottleneck is now downstream of retrieval.
- **`exec_accuracy` is a real result, not the `-1.0` sentinel.** A
  hand-fed gold SQL through the same evaluator returned `1.0` against
  the loaded Postgres — proof the entire DSN → exec → row-compare
  pipeline works. The 0/N is grep being grep.

---

## Why this baseline exists

Plan §3 promises "a non-MCP engine wraps itself in a ~50-line MCP
shim before plugging in." The grep cell is that example, made
concrete:

- **No context engine setup, no ingestion, no embeddings.** Pure
  literal-substring search over a sandboxed corpus directory. ~180
  lines of pure-stdlib Python.
- **Floor for the leaderboard.** Any engine claiming "intelligent
  retrieval" must beat grep on recall, MRR, and on downstream
  agentic correctness. If it doesn't, the engine is paying for
  itself only in latency and cost.
- **End-to-end smoke for the harness.** The cell exercises every
  plug-in surface: dataset loader, MCP stdio engine, runner
  (anthropic-sdk), all evaluators including the live-Postgres
  `sql-exec`, and both reporter shapes. If grep agentic works, the
  external-partner onboarding promise (plan §16) holds.
- **Reference cell for partners.** "Copy `bird-interact-grep-agentic.yaml`
  and change three lines" is now a true statement.

The headline acceptance criterion was tightened from "agentic mode
works" to "agentic mode produces a real `exec_accuracy` ≠ `-1.0`
sentinel and the harness writes the full artifact set" — i.e. the
plumbing must be honest, not whether grep can solve text-to-SQL.

---

## What we built

| Component | Path | Notes |
|---|---|---|
| Grep MCP shim | `tasting/baselines/grep/shim.py` | Pure stdlib, single `search` tool. Three corpus modes: `node_*.json` (hkb_json), `*.jsonl` (chunks), `**/*.md` (markdown-conceptnote). Frontmatter-aware ID extraction. Optional `TASTING_GREP_SANDBOX` for path-prefix containment. |
| Cells (×3) | `tasting/cells/bird-interact-grep-{retrieval-only,agentic,finch-corpus-agentic}.yaml` | retrieval-only and agentic point at upstream `hkb_json/solar_panel/`. The `finch-corpus-agentic` cell points at the canonicalised `tasting/datasets/solar-panel-finch@1.0.0/corpus/` (concepts + DDL + jsonb-paths + joins). |
| Postgres docker-compose | `tasting/scripts/bird-interact-db/{docker-compose.yml,Makefile,README.md}` | Postgres 16 on port `55432` (deliberately non-standard to avoid Brain/Octopodus collisions). Mounts the upstream `init-databases_postgresql.sh` and dump dir. `PGDATABASE=postgres` env to work around an upstream wait-loop bug. |
| System prompt | `tasting/harness/system_prompts/bird_interact_grep.md` | Strict ```sql ... ``` answer contract. Tells the model schemas live in `<db>_template`. |
| Tests | `tasting/tests/test_grep_shim.py` (9), `tasting/tests/test_sql_exec_dsn.py` (4), updated `test_resolve_reference.py` | All pass. Total tasting tests: 200 passing, 2 skipped (vector/hybrid extras). |
| Runbook | `tasting/docs/grep_baseline.md` | Step-by-step from clean checkout to finished run. |
| Latent fixes | `tasting/harness/datasets/bird_interact.py:58-72`, `tasting/harness/evaluators/sql_exec.py:47-64,90-91` | Engine-id-aware `resolve_reference`; DSN per-task database rewrite. |

---

## Results matrix

| # | Cell | Slice / limit | exec_acc | recall@5 | mrr | col_f1 | rs | cost | run dir |
|---|---|---|---|---|---|---|---|---|---|
| 1 | `bird-interact-grep-retrieval-only` | solar_panel / 10 | n/a | 0.250 (mean) | 0.398 | n/a | n/a | $0 | `runs/run_2026-05-06_114017/` |
| 2 | `bird-interact-grep-agentic` | solar_panel / 3 | 0/3 | 0.89 | 0.75 | ≈0 | 3/3 ✓ | $0.36 | `runs/run_2026-05-06_114721/` |
| 3 | `bird-interact-grep-finch-corpus-agentic` | solar_panel / 5 | 0/5 | 0.80 | 0.69 | **0.29** | 5/5 ✓ | $1.63 | `runs/run_2026-05-06_115550/` |
| — | `bird-interact-bm25-retrieval-only` (regression) | solar_panel / 10 | n/a | 0.65 | 0.69 | n/a | n/a | $0 | `runs/run_2026-05-06_114033/` |

`rs` = `retrieval_sufficient` (plan §6.7) — the gold KB node was in
the agent's union of retrieved ids. **Every agentic task had
`rs=true`** — the failure mode is not retrieval.

The BM25 row is included to show the `resolve_reference` fix had a
visible effect: BM25 went from `recall@10 = 0.0` (silently zero, smoke
test G4) to `0.77` without any code change in BM25 itself.

---

## Observations

### O1 — Adding DDL flips `col_f1` but not `exec_accuracy`

Going from the upstream `hkb_json` corpus (50 concept JSON nodes, no
DDL) to the finch markdown corpus (77 files including `schema/tables/*.md`
DDL):

- `col_f1` mean: ≈0 → **0.29**. The agent now references real columns
  ~30% of the time instead of inventing names like `availability_percent`
  or `plant_name` that don't exist in the schema.
- `exec_accuracy`: stayed at 0.

For `solar_panel_1` (the "downtime score for Solar Plant West Davidport"
task) the agent **correctly retrieved kb-04 ("System Unavailability")
at the top of its results** — but then ignored the formula in that
file (`MTTR/(MTBF+MTTR)`) and substituted a cousin concept's formula
(`100 - availability_percent`), querying `electrical_performance`
instead of `operational_metrics`. The information was on disk and
ranked first; the agent didn't read it carefully.

### O2 — Retrieval is not the bottleneck on this baseline

Across both agentic runs, `retrieval_sufficient = true` on **every
task** (8/8). Recall@5 ≥ 0.67 on 7/8 tasks, recall@5 = 1.0 on 6/8.
Whatever is keeping `exec_accuracy = 0`, it isn't "the agent never
saw the right concept."

The two natural follow-ons (both out of scope for this round):

- **Sharper system prompt** — "before writing SQL, paste the formula
  from the highest-ranked retrieved kb-* file verbatim." Cheap and
  measurable.
- **Tool affordance** — add a `get(id)` MCP tool on the grep shim that
  returns the full markdown body, not just the 200-char snippet
  baked into ranked hits. Moves the agent from skim-from-snippet to
  read-from-file. Closer to plan §7.2's three-tool interface
  (`search`/`get`/`traverse`).

### O3 — Cost scales with corpus richness

| Corpus | Avg cost/task | Avg turns | Notes |
|---|---|---|---|
| hkb_json (50 nodes) | $0.12 | 6 | Smaller search space → fewer follow-ups |
| finch (77 md files, DDL + concepts) | $0.33 | 9 | Richer hits invite more drill-downs |

`solar_panel_2` on the finch corpus burned $0.67 over 14 turns and
24 tool calls before settling on a wrong answer — a single task
came within ⅔ of the per-task budget ceiling ($1.00). At 600
tasks across the full BIRD-Interact corpus, the order-of-magnitude
estimate becomes $200–400 for a full agentic sweep on this baseline.
For a *floor* engine, that's expensive — the per-cell
`cost_estimate_usd_per_run: 0.50` is too tight; bumping the agentic
ceiling to `$1.50` with `max_turns: 25` is more honest.

### O4 — The harness end-to-end is honest

Verifying each box on plan §6.5's "self-describing run" checklist
against `runs/run_2026-05-06_115550/run.json`:

| Field | Present | Notes |
|---|---|---|
| `run_id` | ✓ | `run_2026-05-06_115550` |
| `actor`, `tenant`, `started`, `finished` | ✓ | |
| `cell_config` (frozen) | ✓ | `${ENV_VAR}` references stay raw — secrets test (`tests/test_run_record_secrets.py`) still green |
| `corpus_hash` | ✓ | `65c9522c…` (SHA-256 over the finch corpus) |
| `config_hash` | ✓ | `df41186e…` (covers runner.model + prompt SHA + corpus_hash + evaluator set) |
| `[OFFICIAL — sealed holdout]` badge | ✓ | renders on `report.md` row when `--official` |
| Stratified report — per-DB, per-difficulty, p50/p95/p99 latency, retrieval-vs-generation 2×2 | ✓ | `report.md` Table 1–5; n<30 → `n/a` cluster-bootstrap CIs |
| Cost-vs-estimate | ✓ | `73%` (finch run came in under estimate, hkb_json run came in well under) |

### O5 — Trace events are 80% complete; 20% missing matters

Audit of `runs/run_2026-05-06_115550/traces/` (193 events across 5
tasks) against `tasting/harness/schemas/trace_event.schema.json`:

**Present and correct:** `assistant`, `tool_call`, `tool_result` —
all timestamped, all carrying tokens/cost on assistant turns, full
tool I/O preserved verbatim, tool_call ↔ tool_result counts balance.

**Missing relative to the schema enum:**

| Missing | Severity | Symptom |
|---|---|---|
| `kind: user` event | medium | Initial task query never written to trace; reader must join against `verdicts.jsonl` to know what was asked. |
| `kind: result` event | medium | Final answer/SQL lives in `RunnerResult.answer` only. Trace ends with the *last* `assistant` event; nothing marks "this was the final one." |
| `retrieved_ids` on `tool_result` | medium | Schema supports it. `anthropic_sdk.py:206-209` parses hits and accumulates ids globally, but never attaches per-call ids to the trace event. Per-call retrieval-rank diagnostic is therefore impossible from the trace alone. |
| Stop-reason signal | medium | Loop exits on `end_turn`, `max_budget`, or `max_turns`. None emit a trace event. From the trace, "the model decided to stop" looks identical to "we ran out of money mid-tool-call." |
| `kind: progress` events | n/a here | Correct absence — no setup tool emits MCP `notifications/progress`. |

These three fixes are surgical (≤30 LOC in `anthropic_sdk.py`) and
change recording, not behavior. Recommended for the next round.

---

## Gaps surfaced

### G1 — `bird_interact.resolve_reference` ignored `engine_id` (FIXED)

**Was:** `f"kb-{ref_id}"` regardless of engine. BIRD gold refs are
integer KB node ids; BM25/vector/hybrid/grep shims emit raw integer
strings; comparison silently failed. Confirmed in the previous
smoke (`20260506_smoke_octopodus_brain_bird_interact.md`, gap G4)
but the fix was deferred there.

**Now:** Engine-id branch mirroring `wixqa.py`. Identity for
`{grep, bm25, vector, hybrid}`, slug for `{octopodus, brain}`.
`tests/test_resolve_reference.py:test_bird_interact_resolve_reference_engine_aware`.

**Visible impact:** BM25 retrieval-only on 10 solar_panel tasks went
from `recall@10 = 0.0` → `0.767`, MRR `0.0` → `0.687`. The bug was
hiding for two cells before this rollout.

### G2 — `sql_exec` schema-vs-database mismatch (FIXED)

**Was:** `connect(dsn, options=-c search_path={db}_template,public)`.
Worked against a long-defunct schema-per-db layout. Against the
upstream loader's database-per-template layout it connects to the
default DB and every gold SQL fails with `relation … does not exist`,
returning `exec_accuracy = -1.0` (sentinel = "unevaluated"). All 3
agentic verdicts in the first attempt showed this.

**Now:** `_per_task_dsn` parses the DSN, swaps the path segment to
`/<db>_template`, connects to the right database. 4 unit tests in
`tests/test_sql_exec_dsn.py`.

**Visible impact:** `exec_accuracy` is now a real `0.0` or `1.0`,
not the sentinel. Hand-fed gold SQL through the evaluator confirmed
the path produces `1.0` on the live Postgres.

### G3 — Postgres init-script wait-loop deadlock (DOCUMENTED, mitigated)

**Was:** The upstream `init-databases_postgresql.sh` runs
`psql -U root` (no `-d`), which the postgres container resolves to a
database named `root` that doesn't exist. Init script loops forever;
Docker entrypoint never switches Postgres to TCP listening; host
connections fail with `server closed connection unexpectedly`.

**Now:** `docker-compose.yml` sets `PGDATABASE=postgres`, which papers
over the bug **on a fresh volume**. On a stale volume,
`make wipe && make up && make wait` is required (documented in the
runbook).

**Why not patch upstream:** The init script is verbatim from the
BIRD-Interact repo. Editing it would mean maintaining a fork and
losing automatic upgrades. The env-var workaround is portable.

### G4 — `localhost` vs `127.0.0.1` race on macOS Docker Desktop

**Was:** psycopg2 resolves `localhost` to `::1` first, hits an IPv6
TCP issue with Docker Desktop, retries `127.0.0.1` and intermittently
gets `server closed the connection unexpectedly`. Cost ~10 min of
debugging during this smoke.

**Now:** Runbook and README both specify `TASTING_DB_DSN=postgres://root:root@127.0.0.1:55432/postgres`
explicitly with a one-paragraph "why".

### G5 — Per-task placeholders unresolvable in cell-scope env

**Was:** First grep cell drafts had `corpus.source: …/{selected_database}`.
The MCP env block resolves at cell start where `{selected_database}`
is per-task-only; the shim got the literal templated string and
indexed zero files. Same shape as smoke-test G1 from the
Octopodus/Brain run, but in the corpus path rather than the project
id.

**Now:** Cells hardcode `solar_panel`. To run grep against a different
DB, copy the cell. (Per-task corpus paths require either a multi-cell
sweep manifest or a shim that re-loads per query — both out of scope
for v0.)

### G6 — Trace gaps (NEW, see §O5)

Three open items: missing `user` event, missing `result` event,
unset `retrieved_ids` on `tool_result`. None block the smoke, all
limit the trace's usefulness as an audit artifact. Recommended for
the next round.

### G7 — System prompt under-specified for "read what you retrieve"

**Was:** The grep system prompt says "call `search` once or twice
with focused keyword queries." Models obey this; what they *don't*
do is treat the snippet they get back as a partial reading of a
file they should now read in full. On the finch corpus the agent
ranks kb-04 first, gets a 200-char snippet, and writes SQL based on
the snippet rather than the full formula in the file body.

**Mitigation (deferred):** Either (a) tighten the prompt to demand a
verbatim quote of the formula from the top retrieved file before
writing SQL, or (b) add a `get(id)` tool that returns the full markdown
body. Option (b) is closer to plan §7.2's `search`/`get`/`traverse`
shape and would also benefit BM25/vector/hybrid baselines.

---

## Skipped runs (intentional)

**Full P1 done-gate run** (`--slice "difficulty in (medium, hard)" --official`,
96 tasks, budget ≤ $15) — not executed in this session. With per-task
costs at $0.33 mean / $0.67 max on the finch corpus, the realistic
ceiling is closer to $30–60. Recommended only after G6 (trace gaps)
and G7 (prompt/tool affordance) lands so the data is interpretable.

**Cross-DB sweep** — only `solar_panel` was tested. Adapting the cell
to other DBs requires per-DB cells or a sweep manifest. The
docker-compose stack has all 22 `<db>_template` databases loaded, so
this is yaml-only work.

---

## Operator runbook (what got us to a green pipeline)

```bash
# 1. Postgres
cd tasting/scripts/bird-interact-db
make up && make wait                       # ~5 min on first boot
                                            # if it deadlocks: make wipe && make up && make wait

# 2. Env
export TASTING_DB_DSN=postgres://root:root@127.0.0.1:55432/postgres   # 127.0.0.1, NOT localhost
set -a && source .env && set +a            # ANTHROPIC_API_KEY

# 3. Validate
python3 -m tasting.harness.cli validate \
   tasting/cells/bird-interact-grep-retrieval-only.yaml
python3 -m tasting.harness.cli validate \
   tasting/cells/bird-interact-grep-agentic.yaml
python3 -m tasting.harness.cli validate \
   tasting/cells/bird-interact-grep-finch-corpus-agentic.yaml

# 4. Retrieval-only smoke (no LLM cost)
python3 -m tasting.harness.cli run \
   --cell bird-interact-grep-retrieval-only \
   --slice "selected_database=solar_panel" --limit 10 --official

# 5. Agentic smoke — hkb_json corpus
python3 -m tasting.harness.cli run \
   --cell bird-interact-grep-agentic \
   --slice "selected_database=solar_panel" --limit 3 --official

# 6. Agentic smoke — finch markdown corpus (DDL + concepts)
python3 -m tasting.harness.cli run \
   --cell bird-interact-grep-finch-corpus-agentic \
   --slice "selected_database=solar_panel" --limit 5 --official
```

---

## Recommended fix order (highest ROI first)

1. **Land the three trace fixes (G6).** ≤30 LOC in
   `tasting/harness/runners/anthropic_sdk.py`. Emit `kind: user` at
   loop start, `kind: result` at loop end with `stop_reason`, and
   set `retrieved_ids` on each `tool_result` event. Turns the trace
   into a self-contained audit artifact and unlocks the per-call
   retrieval-rank diagnostic the §6.7 reporter could surface.
2. **Add a `get(id)` tool to the grep shim (G7).** Returns the full
   markdown body. Bumps the grep baseline from "skim-from-snippet"
   to "read-from-file" — same as plan §7.2's `search`/`get`/`traverse`
   shape. Will also benefit BM25/vector/hybrid baselines once they
   ship a `get` tool.
3. **Sharpen the system prompt (G7).** "Quote the formula from the
   top retrieved kb-* file verbatim before writing SQL." Cheap, easy
   to A/B against the existing prompt, and reveals whether the
   bottleneck is retrieval-quality or read-quality.
4. **Bump per-cell `cost_estimate_usd_per_run` to $1.50.** Today's
   `0.50` is below realistic mean, which makes the cost-vs-estimate
   reporter signal misleading.
5. **Run the P1 done-gate** (`difficulty in (medium, hard)`, 96
   tasks, budget ≤ $30 with the bumped ceiling). Only after fixes
   1–3 land — otherwise the failure mode is uninterpretable from
   the trace.

---

## What this does *not* tell us

- **Nothing about whether grep would ever cross 0% on agentic
  text-to-SQL.** The data only spans 8 agentic tasks on solar_panel.
  Some queries are pure schema lookups where grep with a `get` tool
  could plausibly succeed; others require multi-hop reasoning that
  no zero-context-engine baseline will ever solve. The `0/8` doesn't
  generalise either way.
- **Nothing about cross-DB performance.** Solar_panel's hkb has 50
  nodes, 50 KB. Some BIRD-Interact DBs (e.g. `museum_artifact`,
  `mental_health`) are larger and have richer schemas. Grep's
  literal-substring scoring degrades as the corpus grows.
- **Nothing about parity with the historical `claude-sonnet-4-6/grep_full`
  cell** (n=40, 57.5% correct, recall@5 = 0.492). That historical run
  fed the agent the *full DDL in-context*, not via a search tool. It's
  an upper bound for grep-class retrieval, not a parity target for
  this baseline.
- **Nothing about other engines.** Octopodus and Brain agentic cells
  remain blocked on the gaps documented in
  `20260506_smoke_octopodus_brain_bird_interact.md` (G1, G3, G4, G5,
  G6 in that doc). The grep cell does not depend on them and does
  not unblock them.

A second smoke pass after fixes 1–3 above land would settle the
bigger question: **is grep capable of nonzero `exec_accuracy` on
text-to-SQL when the corpus contains DDL and the agent is told to
read what it retrieves**, or is the floor genuinely 0%?
