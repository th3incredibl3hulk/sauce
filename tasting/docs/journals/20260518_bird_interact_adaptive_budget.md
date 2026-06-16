# 2026-05-18 — BIRD-Interact adaptive action-cost budget

**Status:** shipped  
**Linked journals:** `20260516_brain_alias_contract_fix.md`, `20260517_bird_interact_brain_agentic_0_5_fix.md`

> **Note (2026-05-18):** This journal describes the v2 `interaction:` block. In
> the schema v3 migration (`20260518_schema_v3_migration.md`), `interaction:` was
> flattened to `budget_policy:` + `budget_overrides:` at cell root, and
> `harness/datasets/bird_interact.py`'s `_BirdInteractAInteractPolicy` was moved
> to `harness/budget_policies/bird_interact_a_interact.py`. The budget mechanics
> are unchanged; only the YAML location and Python home changed.

---

## Root cause

The harness ran every BIRD-Interact a-Interact task under a flat 25-turn
ceiling. The BIRD-Interact paper (ICLR 2026, Appendix J §4.2) defines an
action-cost budget that scales with task complexity:

```
B = b_base + 2·m_amb + 2·λ_pat
```

where `m_amb` is the total number of ambiguities (critical + non-critical +
knowledge) for that task, `b_base=6`, and `λ_pat=3` by default. Tasks with
many ambiguities legitimately need more budget — `solar_panel_5` (m_amb=8) has
a paper budget of 26 but was being cut off at turn 25 and scoring 0.

The flat ceiling was wired in four places simultaneously:
- `cells/bird-interact/brain-agentic.yaml:108` (`max_turns: 25`)
- `harness/runners/claude_agent_sdk.py:173` (SDK default)
- `harness/evaluators/kb_coverage.py:21` (`DEFAULT_CALL_BUDGET = 25`)
- system prompts (`bird_interact_agentic.md`, `bird_interact_bash.md`)

---

## Decisions

1. **Action-cost-weighted** (paper §4.2 / Appendix J), not flat turn-count.
   Fixed costs: `ask_user=2`, `execute_sql=1`, `submit=3`. Knowledge-retrieval
   tools (search, get, follow_links) are token-aware: 0.5 if both input and
   output are below the token thresholds, else 1.0. Character proxies used:
   input < 1 000 chars, output < 4 000 chars (≈ 250 and 1 000 tokens).

2. **Per sub-task fresh budget.** q₁ and q₂ each get their own B computed
   from the respective ambiguity count. This matches the current orchestrator's
   q₁/q₂ two-pass structure and keeps the per-task budget tight.

3. **Named policy registered by the dataset module.** Zero benchmark-specific
   code in the orchestrator or runner — `harness/datasets/bird_interact.py`
   registers `bird_interact_a_interact` at import time via `budget.register()`.
   Future benchmarks (τ²-bench, Collibra) can plug their own policy the same
   way.

4. **a-Interact only.** The user-sim shim does not enforce τ_clar or any
   clarification-budget cap — budget enforcement is the runner-side
   BudgetTracker watching trace events.

---

## What changed

### `harness/core/budget.py` (new)

Generic policy registry: `BudgetSpec`, `BudgetPolicy` protocol,
`register/resolve`, `token_aware_cost`, `derive_hard_cap`, `BudgetTracker`.

`BudgetTracker` hooks into the runner's event loop:
- `register_tool_call(id, name, input)` — charges fixed-cost tools immediately
- `register_tool_result(id, output)` — resolves token-aware costs
- `charge_submit()` — virtual 3-unit submit charge at termination
- Emits `kind="budget"` `TraceEvent`s for downstream analytics

`derive_hard_cap(spec)` converts `B` into an SDK `max_turns` safety cap:
`ceil(B / min_cost) + 2`. This prevents runaway loops while letting the budget
policy govern the actual cutoff.

### `harness/datasets/bird_interact.py`

- `_count_ambiguities(raw)` — totals all three ambiguity buckets
- `_to_task` surfaces `num_ambiguities` and `num_ambiguities_q2` into
  `task.context` (computed on-the-fly if absent from the jsonl row, so
  existing ingested datasets continue to work)
- `_BirdInteractAInteractPolicy` registered as `bird_interact_a_interact`

### `harness/schemas/cell.schema.v2.json`

New optional `interaction` block inside `cell`:

```yaml
interaction:
  budget_policy: bird_interact_a_interact
  lambda_pat: 3
  b_base: 6
  subtask_scoped: true
  max_turns_hard_cap: 60   # safety net only
```

When `interaction.budget_policy` is set, `runner.max_turns` is ignored at
runtime — the SDK cap is derived from `derive_hard_cap(spec)` instead.

### `harness/orchestrator.py`

Resolves the policy once per cell, calls `policy.compute(task, subtask="q1")`
per task, sets `task.context["budget_total"]`, and passes `budget_spec` to
`runner.run()`. For the q₂ pass, recomputes with `subtask="q2"`.

### `harness/runners/claude_agent_sdk.py`

`run()` accepts `budget_spec=None`. When set: pre-pends the paper-style
`[SYSTEM NOTE]` to the task prompt, derives the SDK hard cap, and wires
`BudgetTracker` into the `ToolUseBlock` / `ToolResultBlock` event loop.

### `harness/evaluators/kb_coverage.py`

Removed `DEFAULT_CALL_BUDGET = 25`. Renamed metric to `gold_seen_within_budget`.
Budget call count is now `int(task.context["budget_total"])` when set, otherwise
uncapped (uses all retrieval hops).

### `cells/bird-interact/{brain,bash}-agentic.yaml`

Removed `max_turns: 25`. Added `interaction` block. Changed `max_budget_usd`
to `2.00` (was `1.00`).

### `harness/cli.py`

Added `--lambda-pat INT` and `--b-base FLOAT` flags to `tasting run`, useful
for the ITS sweep the paper performs (λ_pat ∈ {0, 3, 5, 7}).

---

## What diverges from the paper

The paper describes a single total budget per full task (q₁ + q₂ combined).
We assign a fresh budget per sub-task. This is a deliberate deviation:

- The orchestrator already runs q₁ and q₂ as separate agent calls with fresh
  SDK sessions. Sharing a single budget across two sessions would require
  coupling the runner in a way that breaks the zero-engine-adapter principle.
- A fresh B per sub-task gives q₂ a fair budget relative to its own
  complexity (`m_amb_q2` can differ from `m_amb_q1`).
- This makes the platform's q₁/q₂ results not directly comparable to paper
  Table 2 on raw action-count distribution — but it does not affect the
  SR/EA headline metrics since those only require that the agent gets enough
  budget to complete, not that it uses the minimum.

---

## Test coverage

- `tests/test_budget_policy.py` — 24 tests covering all BudgetSpec, tracker,
  registry, policy.compute paths, token-aware boundaries
- `tests/test_kb_coverage_no_default.py` — 7 tests asserting the silent-25
  default is gone and `gold_seen_within_budget` respects `budget_total`
- All 479 tests pass (`python -m pytest tests/ -q` → 479 passed)
