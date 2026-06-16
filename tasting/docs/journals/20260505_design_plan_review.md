## Design Review — Tasting Benchmark Platform (PR #97)

Two independent reviews: **Architect** (strategic/technical) and **Data Science** (evaluation rigor). Full findings below.

---

## Architect Review

**Central finding: §3 contradicts §7.2.** The plan declares "MCP is the only contract — period," then immediately introduces an HTTP orchestration block (`import_trigger` + `followup`) for engine setup. This re-creates the N×M adapter problem in YAML.

**The fix is clean:** Octopodus already exposes `curate` and `ontologist` as MCP tools (`poc/octopodus/cmd/server/mcp.go:336, 349`). Change the setup declaration to:

```yaml
engine:
  setup:
    tool: ontologist
    args: { project: "{project}", source: "{corpus.source}" }
    timeout_s: 600
```

MCP-only throughout. The §7.2 HTTP examples are also factually wrong — Octopodus routes live under `/api/v1/` not root (`poc/octopodus/internal/api/router.go:205`), so they'd 404 as written.

### Other load-bearing issues

**Comparability invariant is insufficient.** §6.5 says "two runs are comparable iff their `dataset_id`, `slice`, `mode`, and `evaluator_set` match." Runner model, system prompt template, budget cap, and corpus hash all affect scores but aren't in the key. A run with `claude-sonnet-4-6` and one with `claude-opus-4-7` pass the invariant but are not comparable. Needs a config hash: SHA over `(dataset_id, dataset_version, slice, mode, evaluator_set, runner.model, runner.system_prompt_template, runner.max_turns, runner.max_budget_usd, corpus_hash)`.

**`TraceEvent` schema is missing a `progress` kind.** Octopodus's `ontologist` handler is a 6-stage progress-emitting MCP operation (`mcp.go:1212–1321`). There's no `progress` kind in §6.3's `kind ∈ {tool_call, tool_result, assistant, user}` — those events get silently dropped.

**Secrets in frozen `cell_config`.** §8.1 says env vars resolve "for secrets." RunRecord (§6.5) freezes `cell_config` into the run artifact. If the snapshot includes resolved `${ENV_VAR}` values, credentials land in `runs/{run_id}/config.json`. Spec explicitly: freeze the reference (`${ENV_VAR}`) not the value.

**`sql-exec` evaluator: whose database?** The evaluator runs SQL to verify answers. Against what DB instance? If shared across parallel cells, cells corrupt each other. Needs isolation spec.

**Reference id-space mapping is unowned.** §6.1 says "the dataset's `resolve_reference()` maps them to whatever id-space the engine returns" — but `resolve_reference` is not in §7's five plug-in surfaces and has no defined interface. How does an engine whose native id-space is UUIDs produce `kb-id`-shaped hits? Either add it as a sixth interface or document explicitly how dataset authors are expected to know each engine's id-space.

**v0 RunRecord missing forward-compat fields.** `tenant`, `corpus_hash`, `config_hash` need to be in the v0 filesystem format now so the v0→v1 DB migration is additive, not reconstructive.

**`X-Finch-Tenant` namespace ambiguity.** Decision #7 mirrors Brain's tenant header. Does a `tasting` tenant `T` correspond to the same Brain tenant `T`? Or are they independent namespaces that share a header name? Needs explicit statement — otherwise benchmark runs and Brain logs can't be cross-referenced.

**Benchmark project IDs and idempotence.** Cell YAML uses `proj-bird-{db_id}-ontologist` as an Octopodus project ID that gets mutated by the benchmark (curate → ontologist → discover-relations). Are these ephemeral per run? Reused? If reused and the prior ingest is still in the graph, the second run starts from a dirty state.

**"One working day" onboarding is optimistic by ~2×.** Realistic failure mode: stdio MCP servers deadlock on unflushed buffers, reference id-space alignment is harder than it looks, and the §8 cell YAML is 35 lines with non-trivial placeholder scoping rules. `1–3 days` is more defensible. Consider shipping `tasting validate --probe-mcp` that prints framed stdio traffic.

**Schema drift between Python CLI and Go service.** Two implementations of `schema_version: 1` validation must stay in lockstep. Generate one from the canonical JSON Schema rather than hand-writing both.

---

## Data Science Review

**Central finding: the benchmark doesn't measure what Collibra ships.** BIRD-Interact + solar-panel is text-to-SQL over clean academic DBs. Collibra's actual workload spans financial services lineage, pharma glossary disambiguation, governance workflows, millions of assets per tenant — none of which are represented. An engine that wins on `tasting` today may fail on a real customer query.

### Dataset representativeness

The proposed corpus does not credibly represent Collibra's customer base:
- **Industries missing:** financial services (regulatory vocabulary, lineage-critical), healthcare/pharma (PHI handling, ontology-heavy), tech, retail, government.
- **Asset types missing:** business terms, policies, data domains, lineage edges, glossary hierarchies, governance workflow artifacts. BIRD's tables-and-columns world is a narrow slice.
- **Document quality:** real customer catalogs include sparse, contradictory, partially-curated content. BIRD is clean and curated.
- **Scale:** BIRD DBs are small; Collibra catalogs run into millions of assets per tenant.

**Recommendation:** Add at minimum one Collibra-shaped dataset before v1 declares itself a quality bar — a real (anonymized) customer catalog slice or governance-workflow Q&A set. Stratify the leaderboard by dataset family; a single aggregate score across BIRD + solar + internal hides which engines work for which shapes.

### Statistical rigor

`n` per cell is never stated. No CI width target. No train/dev/test split specified. Bootstrap CIs at the task level are wrong for BIRD — tasks cluster by DB, so resampling must be at the DB-cluster level or the CI is anti-conservative.

**The single most important rigor fix: sealed holdout.** If BIRD-Interact is public and engine teams iterate against published numbers, every leaderboard run is training data and reported numbers inflate over time. Designate a private holdout (~30% per dataset) before any external announcement. Only ever report holdout numbers as "official." Dev-set numbers are labeled as such.

### Metric completeness

The evaluator set is solid for the two modes but has gaps:

- **No `precision@k`.** `recall@k` and `MRR` say whether gold appeared, not how much noise came with it. For a context engine feeding an LLM, retrieval precision and junk rate at `k` matter as much as recall.
- **Stratified reporting is not mandated.** Pooled F1 is the classic "single favorable number hiding deeper issues" pattern. Make per-class, per-hardness-band, per-dataset reporting a Reporter contract requirement, not optional.
- **`kb-coverage` rewards burn-everything agents.** `hops_to_all_kb` rewards engines that surface gold across many calls — which is what an agent burning tokens does. Add a budget-bounded variant: `gold_seen_within_first_N_calls`.
- **No calibration/abstention metric.** A context engine that confidently returns wrong context is worse than one that says "I don't know." Track refusal rate and false-confidence rate in agentic mode alongside correctness.
- **`cost_per_correct` can be gamed** by refusing hard tasks. Pair with a task-completion-rate floor.
- **Add tail latency (p95/p99).** Mean cost hides catastrophic-tail behavior that production cares about.

### Retrieval vs. answer quality split

The two-mode split is the right instinct, but when agentic mode fails you cannot cleanly attribute failure to retrieval vs. generation. The fix is cheap — the data is already in the trace:

Add a `retrieval_sufficient` flag per agentic task ("did the agent ever see gold in any tool call?") and surface the 2×2:

| | `correct` | `incorrect` |
|---|---|---|
| `retrieval_sufficient` | model used good context well | generation failure — model had what it needed |
| `NOT retrieval_sufficient` | model guessed — flag for review | retrieval failure |

This is the single most useful thing the platform can produce for engine improvement teams.

Also: retrieval-only mode assumes a clean `engine.search(q, k)`. Octopodus exposes `resolve` (slug-keyed) and `search` (query-keyed) as distinct tools. Which counts as "search" for retrieval-only mode? Spec it, or apples-to-apples breaks on the first engine with a non-obvious search tool name.

### Overfitting / Goodhart risk

- **Test-set leakage** (see sealed holdout above).
- **Tool-naming gaming in agentic mode.** Engines can name tools persuasively to bias agent selection. Standardize tool names per role, or measure across paraphrased tool descriptions.
- **Corpus-format lock-in.** v0's `markdown-conceptnote` lock gives a structural advantage to engines tuned for that exact format (Octopodus). External engines tuned for jsonl-chunks or GitHub repos look worse for reasons unrelated to quality. Resolve the corpus-format open question before any external announcement.
- **Runner model drift.** Claude minor version bumps will move agentic numbers. Pin engine version, runner model version, and system prompt in RunRecord. Without these, year-over-year comparisons are noise.

### Cost estimates

`$0.01–$1/task` agentic is conservative. Claude Code multi-turn tasks on BIRD-Interact routinely run higher. At 22 DBs × ~50 tasks × multiple engines × multiple runs, a full ablation could easily hit $5k–$20k. Make per-full-leaderboard run cost an explicit field in the plan so owners aren't surprised.

---

## Joint Verdict

The architectural bones are good — unified harness, MCP contract, frozen Cell manifests, two-mode split. These need resolution before this sets any bar:

| Priority | Issue | Fix |
|---|---|---|
| 🔴 High | §3/§7.2 HTTP contradiction — engine setup uses HTTP, not MCP | Route setup through MCP tools (Octopodus already exposes `curate`, `ontologist` as MCP tools) |
| 🔴 High | No sealed holdout | Designate ~30% private holdout per dataset before external leaderboard |
| 🔴 High | Comparability invariant incomplete | Config hash over model + prompt + budget + corpus hash |
| 🟡 Medium | Corpus format biases toward Octopodus | Resolve v2 direction (corpus kinds) before external announcement |
| 🟡 Medium | No Collibra-shaped dataset | Add one governance/lineage set to v1 corpus |
| 🟡 Medium | `TraceEvent` missing `progress` kind | Add `progress` kind to §6.3 |
| 🟡 Medium | Reference id-space mapping unowned | Define as explicit plug-in interface or document contract |
| 🟢 Low | v0 RunRecord missing forward-compat fields | Add `tenant`, `corpus_hash`, `config_hash` now |
| 🟢 Low | §7.2 example URLs 404 as written | `http://localhost:9090/curate` → `http://localhost:9090/api/v1/curate` |
| 🟢 Low | "One working day" claim | Tighten to "if you already speak MCP" or validate by onboarding two external teams first |
