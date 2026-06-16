# Tasting — Benchmark Platform Design Plan

> **Status:** Draft for team review (revised after PR #97 design review).
> **Author:** erkan.turut@collibra.com — original 2026-05-04, design-review remediation 2026-05-05.

---

## 1. Why we need this

Three ad-hoc harnesses lived under `benchmarks/` before `tasting` was built:

| Harness | Lives at | Drives | Datasets | Retrievers |
|---|---|---|---|---|
| BIRD-Interact ablation | `external/bird-interact/run_eval.py` | Claude Code CLI (stream-json + MCP) | BIRD-Interact (~22 DBs) | Octopodus MCP (5 modes) |
| Solar-panel head-to-head | `external/bird-interact/solar_bench.py` | Anthropic SDK (in-proc) | `solar_panel` only | grep / bm25 / vector / hybrid / Octopodus / Brain |
| RAG/CC/CE comparison | `internal/{structured,unstructured}/` | Claude Code CLI | feta / squad / herb500 / structured DBs | Octopodus, Claude Context, raw RAG |

Each one redefines task shape, retriever protocol, runner, scorer, and report format. **We cannot compare results across them**, and an external team has no contract to plug into.

## 2. Goal & non-goals

**Goal.** A single platform — **`tasting`** — to specify, run, and compare evals across `{dataset, context engine, runner, metric set}`. One YAML file describes one experiment; one CLI verb runs it; one normalised record lands on a leaderboard. Internal Collibra teams and external partners plug their own engine or their own dataset into the same harness and produce results comparable to ours.

The name follows the `sauce` / `glaze` cooking-theme convention. A "tasting" already means a comparative evaluation, and the metaphor extends naturally: a **tasting flight** = a benchmark sweep across cells; a **blind tasting** = an anonymized leaderboard run; **tasting notes** = the verdict + trace; a **tasting menu** = a published evaluation suite (e.g. `bird-interact@1.0.0` + recommended evaluators).

**Non-goals (v0–v1).**
- Building new retrieval methods. The platform *runs* engines; it doesn't invent them.
- Hosting datasets. Datasets live on disk or behind a URL the submitter provides.
- Replacing engine ingestion logic. Octopodus and Brain own their importers; the platform never parses, chunks, or transforms a corpus.
- Research-grade statistical significance testing. Cluster-bootstrap CIs are enough for v1.
- A code-as-plugin SDK ("upload your Python class"). MCP is the contract; if you can speak MCP you can plug in.

### 2.1 Hard architectural rule — the harness does NOT ingest

Both `poc/octopodus/` and `ship/brain/` already own complete ingestion pipelines. The benchmark platform therefore:

- Produces a canonical markdown corpus per dataset (§7.1.4).
- Hands that corpus to each engine via **a single MCP setup tool the engine owns** (§7.2). No engine-specific orchestration (no A0–A5 profiles, no two-pass walks, no ontologist sequencing) lives inside `tasting/`. If a profile matters, it's a parameter on the engine's own tool.
- Never parses, chunks, transforms, or otherwise inspects corpus content.

This is non-negotiable. If you find yourself adding a chunker, an embedder, or a graph-builder to the harness, you're solving the wrong problem.

---

## 3. Central thesis — MCP is the only contract

The platform answers exactly one architectural question: **how do we plug N context engines into M datasets without writing N×M adapters?**

The answer: **the harness only speaks MCP to context engines.** Period.

- Your engine is an MCP server (stdio or HTTP transport).
- The harness reads a `.mcp.json`-style block, calls `tools/list` to discover capability, and calls the tools.
- **Engine setup uses MCP too.** No HTTP `/curate` block in cell YAML, no `/api/v1/...` URLs, no `import_trigger.method` field. Setup is one MCP tool call (or, for engines that prefer a CLI, a subprocess) — see §7.2. Plan v0.1 removed the HTTP form from the schema after the PR #97 design review caught the §3↔§7.2 contradiction.
- A non-MCP engine wraps itself in a ~50-line MCP shim before plugging in. We ship a Python template.
- There is **no `OctopodusAdapter`**, no `BrainAdapter`, no `YourTeamAdapter` inside `tasting/`. Ever. If you find yourself writing one, the harness is wrong, not the engine.

This decision converges the ecosystem on one standard, keeps the harness one-shaped, and makes the plug experience identical for our engines and external ones.

The same MCP server is used for both eval modes (§5): in retrieval-only mode the harness directly invokes a search-shaped tool; in agentic mode the runner agent gets the full tool list.

---

## 4. Vocabulary

| Term | Definition |
|---|---|
| **Eval** | One execution of a Runner against one Task from a Dataset, using one ContextEngine, scored by one or more Evaluators. Produces one Verdict and one Trace. |
| **Task** | One question/problem with optional gold answer(s), gold references, and test cases. The atomic unit a benchmark scores. |
| **Dataset** | A versioned, named collection of Tasks plus a Corpus they reference. Has a fixed schema; pluggable loader. Ships a `holdout_slice` predicate (§6.6) and a `resolve_reference()` mapping (§7.6). |
| **Corpus** | A directory of canonical markdown files (`markdown-conceptnote` format, §7.1.4) — or any other declared `corpus.kind` (§14d8). The body of source material an engine ingests once per cell. |
| **ContextEngine** | An MCP server. The only way to plug retrieval/context capability into the harness. |
| **Runner** | The agent loop. v0: Claude Code CLI subprocess; Anthropic SDK in-process. Produces `(answer, trace, cost, turns, ms)`. Used only in agentic mode. |
| **Trace** | Ordered list of normalised events `{tool, input, output, retrieved_ids?, ts, tokens?, kind}`. The audit log of one eval. |
| **Evaluator** | A scorer: pure function `(task, run_output, retrieved_ids, resolve_reference?) -> {metric: score}`. Composable per cell. |
| **Verdict** | Merged scoring output for one task: `{correct, completed, retrieval_sufficient, error_type?, scores{}, cost_usd, turns, ms}`. |
| **Cell** | A frozen tuple `(dataset_slice, corpus, engine, mode, runner_cfg, evaluator_set, reporter_set)`. The unit a `Run` executes. |
| **Run** | One execution of one or more cells over a dataset slice. Has an ID, an actor, a tenant, a timestamp, a `corpus_hash`, a `config_hash`, and N Verdicts. |
| **Report** | A reduction over Verdicts: stratified leaderboard tables, retrieval-vs-generation 2×2, latency percentiles, cost summaries. Multiple reporters can read the same Run. |

---

## 5. Two eval modes — orthogonal, both first-class

Today's harnesses mix retrieval-only metrics (recall@k, MRR) and agentic metrics (answer correctness, cost) inside one run, which makes it hard to isolate where wins come from. The platform splits them.

| Mode | What runs | What it measures | Cost | Determinism |
|---|---|---|---|---|
| **`retrieval-only`** | Harness calls `engine.search(q, k)` directly. No LLM. | recall@k, precision@k, MRR, NDCG, latency. | Cheap (~$0/task). | High. |
| **`agentic`** | Runner agent (Claude Code or SDK) gets the full MCP tool list, answers the question. | Answer correctness (SQL exec, exact-match) + retrieval audit (hops, gold within budget) + cost-per-correct + retrieval-vs-generation attribution + calibration / abstention. | Expensive ($0.01–$1/task). | Lower (model variance). |

Mode is a single field on the Cell config (`mode: retrieval-only | agentic`). Evaluators declare which modes they accept.

This split:
- Lets us run cheap, deterministic, daily retrieval regressions across all engines.
- Reserves expensive agentic runs for full ablations and release-candidate evaluation.
- Powers the **retrieval-vs-generation 2×2** (§6.7): in agentic mode, every Verdict carries a `retrieval_sufficient` flag so reporters can split failure modes into "retrieval miss" vs "generation miss." Retrieval-only mode emits `retrieval_sufficient: null` (no generation step).
- Matches the BEIR (retrieval-only) vs RAGAS/LangSmith (agentic) framing the rest of the field has converged on.

---

## 6. Standard data shapes

All shapes are JSON. JSON Schemas live in `tasting/harness/schemas/` and are enforced at adapter boundaries. Every shape carries `schema_version: 1`.

### 6.1 Task

```json
{
  "task_id": "solar_panel_1",
  "dataset_id": "bird-interact@1.0.0",
  "kind": "text-to-sql",
  "query": "Which plants underperformed in Q3?",
  "context": { "selected_database": "solar_panel", "difficulty": "medium" },
  "gold": {
    "answers":     ["..."],
    "sql":         ["SELECT ..."],
    "references":  ["kb-23", "kb-45"],
    "test_cases":  ["..."]
  },
  "follow_up": null,
  "tags": ["jsonb", "aggregation"]
}
```

`kind` is open-ended (`text-to-sql`, `qa`, `multi-hop-qa`, `agentic-tool-use`...). Each Evaluator declares which kinds it can score.

`gold.references` are stable canonical string IDs emitted directly by the dataset's `_to_task` (e.g. `"kb-4"`). `Dataset.resolve_reference` is a no-op identity for all current datasets — gold is already canonical.

### 6.2 Hit (engine search output)

```json
{ "id": "kb-23", "score": 0.78, "title": "Plant unavailability rules",
  "snippet": "...", "raw": {} }
```

The MCP search tool returns these (or a structurally equivalent shape). The harness extracts the canonical ID using the cell-declared `engine.tools.search.id_field` dotted path (default `"id"`). Brain uses `"aliases.0"` because its hits expose the canonical `kb-{N}` slug at `hit["aliases"][0]`. `raw` is opaque pass-through for engine-specific fields.

### 6.3 Trace event

```json
{
  "ts": 1714838400.123,
  "kind": "tool_call",
  "tool": "mcp__octopodus__search",
  "input": {"q": "..."},
  "output": {"hits": [...]},
  "retrieved_ids": ["kb-23", "kb-45"],
  "tokens_in": 1234,
  "tokens_out": 56
}
```

`kind ∈ {tool_call, tool_result, assistant, user, result, progress}`. The `progress` kind (added in Wave 2D of the remediation) carries `{stage, percent, message}` and captures MCP `notifications/progress` emitted by long-running setup tools — Octopodus's `ontologist` emits 6 stages from `mcp.go:1212–1321`, all of which now land in `runs/{id}/setup_trace.jsonl`.

### 6.4 Verdict

```json
{
  "task_id": "solar_panel_1",
  "cell_id": "ontologist+graph",
  "run_id": "run_2026-05-04_173021",
  "mode": "agentic",
  "correct": true,
  "completed": true,
  "retrieval_sufficient": true,
  "error_type": null,
  "answer": "...",
  "scores": {
    "exec_accuracy": 1.0,
    "sql_exec_error_kind": 0,
    "kb_recall_at_5": 0.66,
    "precision_at_5": 0.4,
    "mrr": 0.5,
    "column_f1": 0.83,
    "gold_seen_within_first_N_calls": 0.66,
    "refused": 0.0,
    "exact_match": 0.0,
    "f1": 0.83,
    "judge_correct": 1.0,
    "judge_score": 0.92
  },
  "cost_usd": 0.0142,
  "turns": 6,
  "ms": 14320
}
```

`retrieval_sufficient` (Wave 2G) is `true` iff at least one tool call in the agentic trace surfaced a hit whose `resolve_reference()` matches `task.gold.references`. `null` for retrieval-only.

`sql_exec_error_kind` (Wave 8) encodes *why* a task was unevaluated when `exec_accuracy: -1.0`, so reporters can split infra failures from real model errors. Values: `0=OK` (real 0/1), `1=NO_DSN`, `2=CONNECT_FAILED`, `3=GOLD_FAILED`, `4=NO_GOLD`. `0` whenever `exec_accuracy` is a real value.

### 6.5 Run record

```json
{
  "run_id":  "run_2026-05-04_173021",
  "actor":   { "kind": "user", "id": "erkan@collibra.com" },
  "tenant":  "default",
  "started": "2026-05-04T17:30:21Z",
  "finished": "...",
  "cell_config":  { /* frozen Cell YAML — ${ENV_VAR} refs stay raw */ },
  "dataset": { "id": "bird-interact@1.0.0", "version": "1.0.0",
               "slice": "difficulty=medium", "official": false },
  "corpus_hash":   "<sha256>",
  "config_hash":   "<sha256>",
  "totals":  { "n": 96, "correct": 71, "cost_usd": 1.78 },
  "artifacts": {
    "verdicts": "runs/run_2026-05-04_173021/verdicts.jsonl",
    "traces":   "runs/run_2026-05-04_173021/traces/"
  }
}
```

The frozen `cell_config` makes every run self-describing and reproducible. **Secrets stay raw** — `${ENV_VAR}` references are never resolved into the artifact (regression test: `tests/test_run_record_secrets.py`).

**Comparability invariant.** Two runs are comparable iff their `config_hash` matches. The hash is SHA256 over canonical-JSON of:

```
dataset_id, dataset_version, slice, mode,
evaluator_set (list of {id, config} sorted by id; per-evaluator
    config is canonicalized; the orchestrator injects derived
    fields like the llm-judge prompt SHA),
engine.id, engine.tools (canonicalized),
runner.adapter, runner.model, runner.system_prompt_template,
runner.system_prompt_body_sha256, runner.max_turns, runner.max_budget_usd,
corpus.kind, corpus_hash
```

The decomposed fields (dataset_id, slice, mode) remain on RunRecord for filtering — but the `config_hash` is the single canonical comparability key. The earlier draft's "match on dataset_id, slice, mode, evaluator_set" was insufficient: a run with `claude-sonnet-4-6` and one with `claude-opus-4-7` passed the invariant despite producing materially different scores.

`corpus_hash` is SHA256 over the sorted `(relative_path, sha256(file_bytes))` list of the corpus directory. Empty string for cells without a corpus.

`config_hash` folds in `runner.system_prompt_body_sha256` — the orchestrator computes the SHA of the resolved system-prompt body at run start (Wave 2H). Year-over-year comparisons survive prompt-file edits because the body itself is captured.

`tenant` is a benchmark-side namespace independent of Brain's tenants (§14d7). The header name `X-Finch-Tenant` is reused; the value spaces are not coupled.

### 6.6 Holdout policy

Without a sealed holdout, every leaderboard run trains future submissions and reported numbers inflate over time.

- Each published dataset declares an optional `holdout_slice` predicate (e.g. `task_id_sha256 % 100 < 30` covering ~30% of tasks) on its `dataset_manifest.json`. The predicate lives in dataset code, not in the manifest text — submitters cannot derive which tasks are holdout without execution.
- The public leaderboard NEVER executes against holdout. Reporters refuse to render holdout numbers as headline unless the run's `dataset.official == true`.
- `tasting run --official` toggles holdout access. Without `--official`, slices that intersect holdout fail with `HoldoutAccessError` before any tasks execute. (Today's check is local; v1 service-side authorization gates `--official` per actor.)
- Reporters render `[dev]` / `[OFFICIAL]` badges per row.
- For `bird-interact@1.0.0`: 30% deterministic holdout via `SHA256(task_id) % 100 < 30` (`tasting/harness/datasets/bird_interact.py`).

### 6.7 Retrieval-vs-generation attribution

Every agentic Verdict carries `retrieval_sufficient: bool | null`:

| | `correct` | `incorrect` |
|---|---|---|
| `retrieval_sufficient: true` | model used good context well | **generation failure** — model had what it needed |
| `retrieval_sufficient: false` | lucky guess — flag for review | **retrieval failure** |

Computed in the orchestrator (`run_cell`): the union of `retrieved_ids` across the agentic trace is checked against `task.gold.references` (already canonical — no `resolve_reference` mapping needed). Reporters surface the 2×2 in agentic-mode leaderboards. This is the single most actionable diagnostic the platform produces for engine-improvement teams.

---

## 7. Plug-in surfaces

Six narrow interfaces (Wave 2E added the sixth). Anyone implementing one can extend the platform without touching core.

### 7.1 Dataset

A directory (or remote manifest URL) with three things:

- `manifest.json` — id, version, kinds, license, default evaluators, `corpus_kind`, `holdout_slice`, optional corpus path.
- `tasks.jsonl` — one Task per line (§6.1).
- `corpus/` — directory of files in the declared `corpus_kind` format (§7.1.4 / §14d8).

Datasets implement the `Dataset` ABC (`tasting/harness/datasets/base.py`):

```python
class Dataset(ABC):
    id: str
    def load_tasks(slice_expr=None, limit=None) -> Iterator[Task]: ...
    def resolve_reference(ref_id, engine_id=None) -> str: ...
    def is_holdout(task) -> bool: ...   # default returns False
```

#### 7.1.4 The canonical corpus format

`markdown-conceptnote` is the default `corpus_kind`. Files are markdown with YAML frontmatter and `[[wikilink]]` references — the convention `generate_solar_panel_finch.py` already emits and Brain's parser already consumes. Other corpus kinds (`jsonl-chunks`, `github-repo`, `raw-text`) are declared on the dataset manifest; reporters segment the leaderboard by kind and refuse cross-kind comparison without `--cross-kind` (plan §14d8).

For the published tasting menu (curated datasets such as `bird-interact@1.0.0`) the format is mandatory, ensuring every engine eats the same food. V0 cells outside the published menu trust the engine's own importer — the harness never inspects corpus content (§2.1).

### 7.2 ContextEngine — MCP server only

To register an engine, declare it in the Cell YAML:

```yaml
engine:
  id: octopodus
  mcp:
    transport: stdio
    command:   ["octopodus", "mcp"]
    env:       { OCTOPODUS_PROJECT: "{project}" }
  tools:
    search:
      name: "search"
      args: { q: "{query}", limit: "{k}" }
      canonical_description: "Find concepts in the knowledge graph by keyword. Returns ranked hits."
    get:
      name: "get"
      args: { id: "{id}" }
      canonical_description: "Fetch a concept's full detail by id."
    traverse:
      name: "traverse"
      args: { id: "{id}", depth: 1 }
      canonical_description: "Explore neighbors of a concept by traversing related-concept edges."
  # MCP-only setup (one of two forms):
  setup:
    mcp:
      tool: ontologist
      args: { project: "{project}", source: "{corpus.source}" }
      timeout_s: 600
  # Optional symmetric teardown — best-effort cleanup at run end.
  teardown:
    mcp:
      tool: publish
      args: { op: delete-project, project: "{project}" }
```

Two `setup` forms only — schema-enforced via `oneOf`:

- `mcp:` — call a registered MCP tool with templated args. Default form. The engine owns the entire ingestion pipeline behind one tool.
- `command:` — subprocess form for engine-owned CLIs. Documented escape hatch when the engine prefers a CLI over an MCP tool. Must exit 0.

There is no third HTTP form. The earlier draft had one; removing it was the central fix in PR #97's design review.

The harness:
1. Spawns/connects to the MCP server.
2. Calls `tools/list` to verify the named tools exist.
3. Invokes `setup` once per cell (if declared). Failure aborts the cell.
4. In `retrieval-only` mode, calls the `search` tool per task.
5. In `agentic` mode, hands the full tool list to the runner — **with `canonical_description` substituted in place of the engine's prose** (Wave 2H). This neutralizes engine-side bias on tool selection: an engine cannot win by naming its tool "brilliant_search" or describing it more persuasively than a competitor.
6. Drains MCP `notifications/progress` into `kind: progress` trace events (Wave 2D).
7. Invokes `teardown` (if declared) at run end as best-effort cleanup. Teardown failures are logged warnings, not fatal.

**The only required tool is `search`** (whatever the engine names it; the cell config maps it). `get` and `traverse` are optional and surfaced when declared.

External teams that don't speak MCP today wrap their engine in an MCP shim. We ship `tasting/harness/templates/mcp_shim.py` — a ~50-line reference implementation that takes a `def search(q: str, k: int) -> list[Hit]` callable and exposes it as an MCP server.

### 7.3 Runner

```
Runner.run(task, engine_tools, system_prompt, budget) -> {
  answer: str, trace: list[TraceEvent], cost_usd: float, turns: int, ms: int,
  retrieved_ids: list[str]
}
```

V0 ships two runners:
- `claude-code-cli` — subprocess to `claude -p ... --output-format stream-json --mcp-config ...`.
- `anthropic-sdk` — in-process loop using the Anthropic SDK, dispatching tools via `MCPStdioEngine.call_tool()`. **Honors `canonical_description` substitution** — the SDK runner rewrites the engine's tool descriptions before passing them to the model. (The CLI runner inherits whatever the engine declares; canonical-description enforcement on the CLI path requires a wrapper MCP shim — tracked but not v0.)

External agent frameworks plug in by adding a Runner. PR-only in v0; not an external API surface yet.

### 7.4 Evaluator

```
Evaluator.score(task, run_output, retrieved_ids, resolve_reference=None) -> dict[str, float]
Evaluator.accepts_kinds: set[str]
Evaluator.accepts_modes: set[str]   # {"retrieval-only", "agentic"}
```

Gold IDs are emitted as canonical strings by `_to_task` (e.g. `"kb-4"` for BIRD-Interact). Retrieved IDs are extracted from search hits using the cell-declared `engine.tools.search.id_field` path (§6.2). Evaluators compare these directly — no `resolve_reference` translation needed. `resolve_reference` remains in the `Dataset` ABC as a no-op identity for compatibility.

V0 evaluators:

| Evaluator | Modes | Kinds | Score keys |
|---|---|---|---|
| `sql-exec` | agentic | text-to-sql | `exec_accuracy`, `completed`, `match_kind`, `sql_exec_error_kind`. Per-task savepoint isolation (Wave 2I). Error-kind enum (Wave 8) splits unevaluated `-1.0` into NO_DSN / CONNECT_FAILED / GOLD_FAILED / NO_GOLD. |
| `exact-match` | agentic | qa, multi-hop-qa | `exact_match`, `f1`, `correct`. SQuAD-style normalization (lowercase, drop articles, strip punctuation). Multi-gold best-match. |
| `llm-judge` | agentic | qa, multi-hop-qa, * | `judge_correct`, `judge_score`, `correct`. Anthropic SDK call; default model `claude-sonnet-4-6`. Per-cell config `{model, prompt_template, temperature, max_tokens}` folded into `config_hash`. `TASTING_LLM_JUDGE_MOCK=1` skips API for CI/dev. |
| `recall@k` | both | * | `recall_at_1/5/10` |
| `precision@k` | both | * | `precision_at_1/5/10` (Wave 3F) |
| `mrr` | both | * | `mrr` |
| `ndcg@k` | retrieval-only | * | `ndcg_at_5/10` |
| `column-f1` | agentic | text-to-sql | `col_precision/recall/f1` |
| `cost-and-turns` | agentic | * | `cost_usd`, `turns` (`cost_per_correct` and `completion_below_floor` rendered by reporters) |
| `kb-coverage` | both | * | `gold_seen`, `hops_to_all_kb`, `gold_seen_within_first_N_calls` (budget-bounded; Wave 3F) |
| `calibration` | agentic | * | `refused`, `abstain_rate` (false-confidence rate computed at the reporter from `(refused, correct)` pairs; Wave 3F) |

A Cell declares `evaluators: [...]`. Entries are bare strings (no per-cell config) or `{id, config}` objects when an evaluator takes parameters (e.g. `{id: llm-judge, config: {model: claude-opus-4-7}}`). The merged score map populates `Verdict.scores`.

**`Verdict.correct` precedence ladder.** When several evaluators emit a binary correctness key, the orchestrator resolves `Verdict.correct` in this order, taking the first key present:

1. `exec_accuracy` (sql-exec)
2. `task_success` (task-success)
3. `correct` (exact-match)
4. `judge_correct` (llm-judge)

Deterministic scorers always win; the judge is the last fallback so a cell that mixes scorer types stays rooted in deterministic ground truth. Helper: `tasting.harness.orchestrator.compute_verdict_correct`.

**SQL-exec isolation** (Wave 2I). `sql_exec.isolation` cell field defaults to `per_task_savepoint` — each generated SQL execution wraps in a `BEGIN…ROLLBACK` so write-side gen SQL cannot mutate state visible to subsequent tests. `per_cell_ephemeral_db` is the heavier alternative.

### 7.5 Reporter

```
Reporter.render(run_record, verdicts, traces_by_task) -> Artifact
SweepReporter.render(sweep_data, sweep_dir) -> Artifact
```

Reporter contract (Wave 3F):

- **Stratified by default.** Single-cell reporters emit per-difficulty AND per-`db_id` (or per-`dataset_id` for sweeps) tables. A pooled aggregate is rendered last.
- **CIs are cluster-bootstrap.** `tasting/harness/reporters/_bootstrap.py:cluster_bootstrap_ci` resamples DB clusters with replacement before sampling within them — naïve task-level resampling is anti-conservative when tasks cluster by DB (BIRD-Interact: 22 DBs × ~50 tasks).
- **Sample-size honest.** Below `MIN_N_FOR_CI = 30` per cluster, reporters print `n/a` instead of a misleading interval.
- **Latency p50/p95/p99** rendered from `Verdict.ms` (Wave 3F — required because production cares about catastrophic-tail behavior).
- **Retrieval-vs-generation 2×2** rendered in agentic-mode reports (§6.7).
- **Calibration** rendered when the calibration evaluator ran. False-confidence rate = `answered_and_wrong / answered`.
- **Cost vs. estimate.** Cell config declares `cost_estimate_usd_per_run`; the reporter surfaces actual/estimated ratio. Per-leaderboard run-cost ceilings sit in §13 phasing.
- **Dev/official badge** per row, derived from `RunRecord.dataset.official`.

V0 reporters:
- `markdown-leaderboard` — single-cell stratified report with all the tables above.
- `cli-table` — live progress during a run.
- `json-export` — machine-readable archive.
- `sweep-leaderboard` — multi-cell head-to-head, segmented by `corpus.kind` (refuses cross-kind comparison without `--cross-kind`, plan §14d8).
- `ontology-audit` — today's `ontology_quality.py`, reading from a completed Run (deferred; depends on agentic-mode P1 validation).

### 7.6 Reference resolution (the sixth plug-in surface)

Datasets bridge their gold-id-space to the engine's return-id-space:

```python
class Dataset(ABC):
    def resolve_reference(self, ref_id: str, engine_id: str | None = None) -> str: ...
```

`engine_id` lets one dataset support multiple engines with different id conventions (slug vs UUID vs content hash).

**Current status:** `resolve_reference` is a no-op identity in all shipped datasets. Gold is canonical at emission (`_to_task`). Engines comply by declaring `id_field` in their cell (§6.2) rather than relying on dataset-side translation. The ABC method is retained for future datasets where gold and engine id-spaces genuinely differ.

---

## 8. The Cell manifest

One YAML file = one experiment. Frozen into the Run record on execution.

```yaml
schema_version: 1
cell:
  id: ontologist+graph-agentic
  label: "BIRD-Interact / ontologist corpus / agentic graph traversal"

  dataset:    bird-interact@1.0.0
  slice:      "difficulty in (medium, hard)"
  mode:       agentic

  cost_estimate_usd_per_run: 15.00

  corpus:
    source:  benchmarks/external/bird-interact/dataset/corpus/hkb_json/{db_id}/
    project: proj-bird-{db_id}-{run_id}
    kind:    markdown-conceptnote

  engine:
    id: octopodus
    mcp:
      transport: stdio
      command:   ["octopodus", "mcp"]
      env:       { OCTOPODUS_PROJECT: "{project}" }
    tools:
      search:
        name: "search"
        args: { q: "{query}", limit: "{k}" }
        canonical_description: "Find concepts in the knowledge graph by keyword."
      get:
        name: "get"
        args: { id: "{id}" }
        canonical_description: "Fetch a concept's full detail by id."
      traverse:
        name: "traverse"
        args: { id: "{id}", depth: 1 }
        canonical_description: "Explore neighbors of a concept."
    setup:
      mcp:
        tool: ontologist
        args: { project: "{project}", source: "{corpus.source}" }
        timeout_s: 600

  runner:
    adapter:                claude-code-cli
    model:                  claude-sonnet-4-6
    max_turns:              25
    max_budget_usd:         1.00
    system_prompt_template: ontology_rag
    completion_rate_floor:  0.5

  sql_exec:
    isolation: per_task_savepoint

  evaluators: [sql-exec, recall@k, precision@k, mrr, column-f1, cost-and-turns, kb-coverage, calibration]
  reporters:  [markdown-leaderboard, json-export]
```

A `Run` references one or more cells; sweeps are expressed as `cells: [a, b, c]`.

### 8.1 Template placeholders

Anything in `{...}` inside a cell is substituted at run time. Available variables:

| Placeholder | Source | Example value |
|---|---|---|
| `{query}` | The current Task's `query` field | `"Which plants underperformed in Q3?"` |
| `{k}` | Retrieval limit (defaults to 10; overridable per cell) | `10` |
| `{id}` | A Hit ID, when calling `get`/`traverse` follow-ups | `"kb-23"` |
| `{task_id}` | The current Task's `task_id` | `"solar_panel_1"` |
| `{db_id}`, `{difficulty}`, ... | Any field on `Task.context` | `"solar_panel"`, `"medium"` |
| `{corpus.source}`, `{corpus.project}` | The cell's `corpus.*` fields | `"/path/to/solar_panel/"` |
| `{project}` | Shorthand for `{corpus.project}` | `"proj-bird-solar_panel-run_..."` |
| `{run_id}` | The current Run ID | `"run_2026-05-04_173021"` |
| `${ENV_VAR}` | OS environment variables (for secrets) | bearer tokens, API keys |

Placeholders resolve recursively in this order: env vars → cell-static fields (`corpus.*`, `engine.*`) → per-task fields (`{query}`, `{task_id}`, ...) → per-call fields (`{id}`, `{k}`). Unresolved placeholders fail validation, never silently pass through as literal text. **Resolved secret values never reach `runs/{id}/config.json`** — only the raw `${ENV_VAR}` reference is frozen.

`{project}` should embed `{run_id}` (e.g. `proj-bird-solar_panel-{run_id}`) so concurrent cells don't share dirty engine state.

---

## 9. External-team flow — the headline use case

The platform's success metric: external teams produce a leaderboard entry in **one to three working days, assuming the team already speaks MCP**. The "one working day" claim from the v0 draft was tightened after the architect review — realistic failure modes (stdio MCP deadlocks, reference id-space alignment, placeholder scoping) usually cost a day.

We will validate the claim by onboarding two external teams in P3 before publishing the leaderboard.

Walkthrough — Team Alpha runs their RAG-over-Salesforce engine against `bird-interact`:

1. **Wrap engine in MCP** (~30 min — half-day if not familiar with MCP). Use `harness/templates/mcp_shim.py`. Their `def search(q, k)` already exists; the shim turns it into an MCP server.
2. **Author cell config** (~30 min). Copy `harness/cells/example.yaml`, point `engine.mcp.command` at their shim, set `engine.setup` to `null` (their engine indexed offline).
3. **Validate locally** (`tasting validate cells/team-alpha.yaml`). Schema check; MCP probe; sample `tools/list` call; framed stdio dump on `--verbose`.
4. **Submit run.** `tasting run --cell team-alpha --slice "difficulty=medium"` — local. Or `POST /v1/runs {cell_id, slice, budget}` against the service.
5. **Poll & compare.** `GET /v1/runs/{id}` for verdicts. `GET /v1/leaderboard?dataset=bird-interact@1.0.0&slice=difficulty=medium` shows them next to Octopodus, Brain, BM25 baseline (filtered to dev unless they own an `--official` token).

No code in the harness changed. No adapter shipped. One YAML file.

---

## 10. API surface (v1 service)

JSON over HTTPS. Bearer auth. Per-tenant scoping mirrors Brain's `X-Finch-Tenant` header **as a name only** — the tasting tenant namespace is independent of Brain's. Tasting tenant `T` is not implicitly Brain tenant `T`. Cross-system correlation requires an explicit mapping (out of scope v1).

```
# Datasets
POST   /v1/datasets                  register dataset (manifest JSON or upload)
GET    /v1/datasets                  list
GET    /v1/datasets/{id}             details + schema
GET    /v1/datasets/{id}/tasks       stream tasks (paginated)

# Cells & Runs
POST   /v1/cells                     save a cell config
GET    /v1/cells/{id}                fetch
POST   /v1/runs                      kick off a run {cell_id, slice, budget, tenant, official}
GET    /v1/runs/{id}                 status + summary
GET    /v1/runs/{id}/verdicts        per-task verdicts (paginated)
GET    /v1/runs/{id}/traces/{task}   full trace for one task

# Leaderboard
GET    /v1/leaderboard               filter: dataset, mode, slice, engine, official
```

Twelve endpoints. Read-only leaderboard ships first; submit-run gates behind quota and `--official` requires actor-level authorization.

There is no `/v1/retrievers` endpoint. Engines are referenced by their MCP server config inside a cell — registration is the cell registration.

---

## 11. Storage & artifacts

**v0 (CLI-only).** Filesystem under `tasting/runs/{run_id}/`:
```
config.json          # frozen Cell snapshot — ${ENV_VAR} refs raw
run.json             # RunRecord including tenant, corpus_hash, config_hash
verdicts.jsonl       # one Verdict per line
setup_trace.jsonl    # progress events from the setup tool (if any)
traces/{task_id}.jsonl
report.md
report.json
```

**v1 (service).** A dedicated `tasting` Postgres database indexes Run/Verdict for cross-run queries and leaderboard generation. Trace files move to object storage (S3/MinIO). Decision: **dedicated tasting DB, not shared with Brain.** Tasting has different access patterns and tenant scope.

The CLI talks to the service when `TASTING_SERVICE_URL` is set; otherwise it writes to disk only. Both modes produce identical artifact layouts.

---

## 12. Migration path

| Today | Becomes |
|---|---|
| `bird-interact/run_eval.py` | `BirdInteractDataset` + `MCPStdioEngine(octopodus)` + `claude-code-cli` runner + `[sql-exec, kb-recall@5, mrr, column-f1]` evaluators |
| `bird-interact/solar_bench.py` | Same dataset, `solar_panel` slice; baseline cells (BM25, vector, hybrid) wrap their retrievers in MCP shims |
| `bird-interact/cells.yaml` | Auto-converted to `harness/cells/*.yaml` (v1 schema) |
| `bird-interact/ingest_hkb.py` + `_schema_ingest_lib.py` | **Moves to `poc/octopodus/cmd/import-bird-interact/` or behind `mcp__octopodus__ontologist`.** Harness only invokes setup. A0–A5 become a `profile` parameter. |
| `bird-interact/ontology_quality.py` | `ontology-audit` Reporter, reads a completed Run |
| `internal/structured/` (Go) | `EnterpriseStructuredDataset` + reused problem schema |
| `internal/unstructured/` (Python) | `FetaDataset`, `SquadDataset`, `Herb500Dataset` |
| `import_to_finch.py` | **Moves to `ship/brain/cmd/import/`** (or becomes `POST /v1/projects/{id}/import`). |
| `generate_solar_panel_finch.py` | `SolarPanelFinchTransform` — one-off dataset transformer beside the dataset adapter |

**Hard rule.** Existing harnesses keep running until their successor cells produce matching numbers on a held-out (non-sealed) slice. Migration is by parity test, not by deletion.

---

## 13. Phasing

### P0 — Scaffold (1 week)
- `tasting/harness/` Python package skeleton.
- JSON Schemas for §6 shapes.
- `tasting validate` CLI verb (with `--verbose` for stdio JSON-RPC framed dumps).
- MCP shim template under `harness/templates/`.
- CI: schema validation + adapter unit tests.

**Done when:** `tasting validate cells/example.yaml` parses and probes the MCP server; framed stdio dumps render on `--verbose` for stdio-deadlock diagnosis.

### P1 — First end-to-end cell (3 weeks)
- `BirdInteractDataset`, `MCPStdioEngine`, `claude-code-cli` runner.
- Evaluators: `sql-exec`, `recall@k`, `precision@k`, `mrr`, `column-f1`, `kb-coverage`, `calibration`.
- `markdown-leaderboard` reporter with stratification + 2×2 + latency.
- `engine.setup.mcp.tool: ontologist` wired against Octopodus's MCP `ontologist` tool.

**Done when:** `tasting run --cell bird-interact-agentic` matches today's bird-interact numbers within tolerance, and the official run gate works on the 30% holdout.

### P2 — Multi-engine, multi-mode, multi-runner (3 weeks)
- `retrieval-only` mode lands. `ndcg@k`, `kb-coverage` evaluators.
- BM25 / vector / hybrid baselines via MCP shims.
- `anthropic-sdk` runner.
- Brain wired in as a second engine.
- Engine importers relocated to their owners (Octopodus and Brain repos).
- Solar-panel head-to-head reproduced.
- Sweep-level `corpus.kind` segmentation enforced.

**Done when:** all three legacy harnesses' results reproducible via the new harness.

### P3 — Service + external API (4 weeks)
- Dedicated tasting Postgres, S3-backed traces.
- §10 REST API. Bearer auth, per-tenant scoping.
- Read-only leaderboard UI (static HTML to start; `glaze` integration later).
- External team plug-in flow validated end-to-end (§9 walkthrough with **two real partners**).
- Go service generates DTOs from JSON Schema (`quicktype` or equivalent) — single source of truth for §6 shapes; CI drift check between Python CLI and Go service.

**Done when:** an external team `POST /v1/runs` against a registered cell and retrieves verdicts within one to three working days of starting from zero.

**Per-leaderboard cost ceilings.** Each cell config declares `cost_estimate_usd_per_run`. A full ablation (22 DBs × ~50 tasks × N engines × M runs) easily reaches $5k–$20k. Reporters surface actual/estimated ratios; sweep owners set explicit ceilings before kicking off.

---

## 14. Decisions locked

This plan picks defaults on 9 architectural questions so the team has a concrete proposal to push back on, not a multiple-choice quiz.

| # | Question | Decision |
|---|---|---|
| 1 | Engine plug contract | **MCP only.** No HTTP `/search` fallback. **No HTTP `import_trigger` either.** Engine setup is one MCP tool call (or a subprocess `command`). We ship a Python MCP shim template. |
| 2 | Eval modes | **Retrieval-only and agentic, both first-class.** Mode is a Cell field. Agentic Verdicts carry `retrieval_sufficient` for 2×2 attribution (§6.7). |
| 3 | Service language | **Go for the service, Python for the v0 CLI.** Schemas are the source of truth — Go DTOs are generated, not hand-written. |
| 4 | Engine importer location | **Behind the engine's MCP setup tool, OR in the engine's own repo as a CLI.** Engines own their importers. |
| 5 | Brain bulk-import endpoint | **Yes — add `POST /v1/projects/{id}/import`** accepting a directory of conceptnote markdown. (Owner: Brain team.) |
| 6 | Run storage | **v0 filesystem; v1 dedicated `tasting` Postgres + S3 traces.** Not shared with Brain DB. |
| 7 | Tenant model | **`X-Finch-Tenant` header reused; namespaces independent.** Tasting tenant `T` is not Brain tenant `T`. Cross-system correlation requires explicit mapping. |
| 8 | Corpus format | **`corpus.kind` is a required field on the dataset manifest** with enum `[markdown-conceptnote, jsonl-chunks, github-repo, raw-text, tool-env]`. `tool-env` (added in Wave 5) covers agentic tool-use benchmarks (τ-bench-style) where the "corpus" is a stateful environment exposed via MCP tools rather than a document collection. Reporters segment leaderboards by kind; cross-kind comparisons require `--cross-kind`. v0 cells default to `markdown-conceptnote`. The earlier "decide in v2" position was incompatible with shipping a quality bar — locking now avoids the Octopodus-format bias the data-science review flagged. |
| 9 | System name | **`tasting`.** Fits the `sauce` / `glaze` cooking-theme convention; CLI binary: `tasting`. Service env var: `TASTING_SERVICE_URL`. |

**Still open** (intentionally, for team discussion):
- **Dataset versioning governance.** Git tags vs content hashes vs a `dataset.lock` per Run.
- **Trace privacy default.** Public, redacted, or owner-only by default?
- **`--official` authorization model.** v0 is a CLI flag with no auth. v1 service-side: per-actor token, audit trail, rate limits.

---

## 15. Risks

| Risk | Mitigation |
|---|---|
| Generalisation paralysis — abstractions outpace usage | P1 must reproduce one real cell before any new adapter ships. |
| MCP-only thesis blocks adoption (teams refuse to wrap) | Ship the 50-line shim template. Measure adoption friction in P3 with two real external partners. |
| Engine MCP tool drift (rename, signature change) | Capability probes on cell validation; contract tests against live engines in CI. |
| External engines leak gold (lookahead, cache-fishing) | Trace audit; fixed task ordering; sealed 30% holdout (§6.6). |
| Costs balloon when external teams run agentic mode | Per-actor budget caps; runs tagged with cost; API-layer quotas. Default cells use retrieval-only mode for cheap regressions. Per-cell cost ceiling field. |
| Leaderboard reduces multi-dim comparison to a single number | Stratified-by-default reporter contract (§7.5). No `--pooled` aggregate without an explicit flag. |
| Datasets contain sensitive internal data | Visibility flags; private datasets never expose corpus content via API. |
| **BIRD-only ⇒ wrong proxy for production.** Collibra ships glossary/lineage/governance workloads; BIRD is text-to-SQL over clean academic DBs. | Before any external "quality bar" announcement, ship at least one Collibra-shaped dataset (§6.7-style requirement). v1 leaderboard reports stratified by dataset family. Spec target: `collibra-governance@0.1.0`. |
| **Test-set leakage** — public benchmark scores inflate over time | Sealed holdout (§6.6), 30% per dataset, `--official` gate, deterministic predicate. |
| **Tool-name gaming** — engines name tools persuasively to bias agent selection | `canonical_description` per role substituted at registration time (§7.2 / Wave 2H). |
| **Runner model drift** — Claude minor versions move agentic numbers | `runner.model` and `runner.system_prompt_body_sha256` baked into `config_hash` (§6.5 / Wave 1B). Year-over-year comparisons ride on the hash. |
| **LLM-judge bias** — verbosity, position, self-preference (judge model = runner model). | Judge model + prompt-template SHA folded into `config_hash`; orchestrator emits a WARN when runner.model == judge.model. Cells default judge to a model independent of the runner where possible. Calibrate against a human-graded sample before any external "quality bar" claim from judge-only scoring. |
| **LLM-judge non-determinism** — `temperature=0` is approximately not bit-exactly deterministic. | The prompt body SHA is the comparability anchor, not run-to-run identity. Cells targeting tight regression deltas should average over multiple judge calls. |

### 16. Success criteria

The platform succeeds when:

- A new cell can be expressed in a single YAML file under 80 lines.
- `tasting run --cell foo` produces the same artifact layout for every cell, regardless of dataset/engine/runner/mode.
- The phrase "let's run a tasting flight on engine X" enters everyday conversation.
- Adding a new MCP-speaking engine is **a few lines of YAML** in a cell — no harness changes.
- Two external teams plug into the API and land on the leaderboard within one to three working days, given a published dataset.
- No external "quality bar" announcement happens until at least one Collibra-shaped dataset (governance / lineage / glossary) is in the menu.
- Reported headline numbers always come from `--official` runs against the sealed holdout. Dev numbers carry a `[dev]` badge.

---

## Appendix A — Design-review remediation (PR #97, 2026-05-05)

The architect + data-science review flagged ten load-bearing issues. Each is now resolved in code or doc:

| Priority | Issue | Resolution |
|---|---|---|
| 🔴 High | §3 ↔ §7.2 contradiction (HTTP `import_trigger` vs MCP-only) | HTTP form removed from `cell.schema.json`; orchestrator dispatches to `engine.call_tool` (mcp form) or `subprocess.run` (command form). Cell migrations ship `setup.mcp.tool: ontologist`. |
| 🔴 High | Comparability invariant insufficient | `config_hash` over runner.model + prompt_body_sha + corpus_hash + evaluator_set in `RunRecord` (§6.5). |
| 🔴 High | No sealed holdout | 30% deterministic holdout per dataset (§6.6); `--official` gate; `HoldoutAccessError` blocks unauthorized access. |
| 🟡 Medium | `TraceEvent` missing `progress` kind | Schema enum extended; `MCPStdioEngine` drains JSON-RPC notifications/progress; orchestrator emits to `setup_trace.jsonl`. |
| 🟡 Medium | Reference id-space unowned | `Dataset.resolve_reference(ref_id, engine_id)` is the sixth plug-in surface (§7.6). Wired into recall/precision/mrr/ndcg/kb_coverage. |
| 🟡 Medium | Retrieval-vs-generation attribution | Verdict.retrieval_sufficient + reporter 2×2 (§6.7). |
| 🟡 Medium | System prompt body never frozen | Resolved body + SHA256 captured in `RunRecord.cell_config.runner.system_prompt_body_sha256`; folded into `config_hash`. |
| 🟡 Medium | Tool-name gaming | `canonical_description` per tool role; SDK runner substitutes (§7.2). |
| 🟡 Medium | sql-exec DB isolation unspecified | `sql_exec.isolation: per_task_savepoint` default; per-task BEGIN/ROLLBACK in `sql_exec.py`. |
| 🟡 Medium | Project IDs shared between runs | `{project}` placeholder embeds `{run_id}`; optional `engine.teardown` for best-effort cleanup. |
| 🟡 Medium | Corpus-format lock-in | `corpus.kind` required on manifest; sweep reporter segments by kind; cross-kind requires `--cross-kind`. |
| 🟡 Medium | No Collibra-shaped dataset | Risk row + §15 requirement; spec target `collibra-governance@0.1.0`. Build is a separate workstream. |
| 🟡 Medium | Pooled-only reporting | Stratified-by-default reporter contract (§7.5); per-difficulty + per-db_id tables. |
| 🟡 Medium | Naïve task-level CIs | `cluster_bootstrap_ci` resamples DB clusters; `n < 30` ⇒ `n/a`. |
| 🟡 Medium | No precision@k / calibration / latency p95-99 | `precision_at_k`, `calibration` evaluators added; latency rendered by reporter. |
| 🟡 Medium | `kb-coverage` rewards burn-everything agents | Added `gold_seen_within_first_N_calls` (budget-bounded). |
| 🟡 Medium | `cost_per_correct` gameable by refusal | Cell `runner.completion_rate_floor`; reporter flags below-floor cells. |
| 🟢 Low | §7.2 example URLs 404 (`/curate` vs `/api/v1/curate`) | URLs deleted — MCP-only setup makes the question moot. |
| 🟢 Low | "One working day" claim optimistic | Tightened to "one to three working days, assuming MCP fluency"; P3 validates by onboarding two real partners. |
| 🟢 Low | Schema drift between Python CLI and Go service | P3 generates Go DTOs from JSON Schema; CI drift-check between Python and Go deserializers. |
| 🟢 Low | Tenant namespace ambiguity | §10 / §14d7 explicitly separates tasting and Brain tenant spaces. |
