# 2026-05-16 — Brain alias contract fix + system prompt overhaul

**Run that surfaced the bug:** `run_2026-05-16_174729_17821bfb`
**Cell:** `bird-interact/brain-agentic`, 30 tasks, claude-sonnet-4-6
**Before:** 10.0% exec accuracy, R@1/5/10 = 0.000, gold_seen = 0.0, false_confidence = 90%

## Root cause analysis

Three compounding defects, ranked by impact.

### A. Alias-contract violation in `_brain_seed.py` (explains R@k=0 globally)

The Wave 13 contract (documented in `cells/bird-interact/brain-agentic.yaml:6-10` and
`harness/datasets/bird_interact.py:98-106`) requires:
- Gold IDs: `kb-{N}` (unpadded integer, no slug suffix) — built at `bird_interact.py:135`.
- Engine hit IDs: also `kb-{N}` via `aliases[0]`, surfaced through `id_field: aliases.0`.

The seeder at `harness/setup/_brain_seed.py:93-101` posted `{title: md_path.stem, body: content}`
to `/v1/projects/{pid}/notes` — **no `aliases` field**. Brain auto-minted slug-style aliases
(`kb-04-system-unavailability`, zero-padded + slug from the title) that never matched gold
(`kb-4`). The recall evaluator does a plain set intersection; with no match, R@k = 0 on
every task. 25/30 tasks had non-empty gold refs; all scored 0.

The contract-compliant orphan `scripts/brain_import_markdown.py` existed but was not called
by `tasting setup`; it also had a secondary bug (`kb_id:` key lookup vs the corpus's `id:` key).

**Fix:** rewrote `_brain_seed.py` to:
1. Parse YAML frontmatter from each `.md` file.
2. Extract the `id:` field and build `aliases=["kb-{int(id)}"]`.
3. Switch to the bulk `/v1/projects/{pid}/import` endpoint (more efficient; accepts aliases).
4. Delete `scripts/brain_import_markdown.py` — single seeder rail.

### B. User-simulator under-utilization (explains 0/13 high_level tasks)

The old system prompt mentioned `ask_user` as a fallback ("only when KB returns nothing").
BIRD-Interact's protocol (paper §3.2) mandates that *every* priority sub-task carries injected
ambiguity in vague terms (`knowledge_ambiguity`, `user_query_ambiguity` fields). High-level
tasks are unsolvable without `ask_user` — yet only 2 of 30 traces called it, and 0 of 13
high_level tasks. Result: `high_level 0/13 = 0.0%`.

Additional bug: the prompt referenced tool names `get` and `traverse` while runtime tools
are `get_note` and `follow_links`. Agent had to self-map.

**Fix:** rewrote `harness/system_prompts/bird_interact_agentic.md`:
- Listed all tools with exact names matching the cell YAML.
- Added a mandatory pre-SQL step: identify ambiguous terms and call `ask_user` with a sharp
  clarifying question before writing SQL. Explicitly said "treat `ask_user` as cheap and benign."
- Documented the turn/cost budget so the agent doesn't over-economize.
- Added `[ABSTAIN: <reason>]` as a structured exit for genuinely unknowable tasks.

### C. Protocol incompleteness (gap vs paper, caps achievable scores)

- No `[ABSTAIN]` detection → `abstain_rate=0%`, `false_confidence_rate=90%` even for uncertain answers.
- No follow-up sub-task (scores aren't paper-comparable to SR-priority / SR-follow-up in Table 2).
- Flat 25-turn budget vs paper's `B = 6 + 2·m_amb + 2·λ_pat` per-task formula.

**Fix (partial):** added `[ABSTAIN:` pattern to `harness/evaluators/calibration.py` so the
structured token the new prompt emits is correctly detected as abstention (excluded from
false_confidence denominator, counted in abstain_rate). Follow-up sub-tasks and variable
budget are tracked as future work (Unit 5 from the plan).

### D. Grep baseline same-bug bonus fix

`baselines/grep/shim.py:63` used `^kb_id:\s*(\d+)` regex — bird-interact corpus uses `id: "N"`
(quoted integer), so the regex never matched, falling back to `path.stem` (`"4-system-unavailability"`).
Gold is `"kb-4"`. No match.

**Fix:** updated regex to `^(?:kb_)?id:\s*"?(\d+)"?` (accepts both `kb_id:` and `id:` forms);
changed `doc_id` to emit `f"kb-{N}"` instead of just the integer string. Updated affected tests.

Also added `knowledge:` frontmatter key as a title-extraction fallback (bird-interact uses
`knowledge:` not `title:` for most concept notes).

## Files changed

| File | Change |
|---|---|
| `harness/setup/_brain_seed.py` | Full rewrite — frontmatter parsing, `aliases=["kb-{id}"]`, bulk import endpoint |
| `scripts/brain_import_markdown.py` | **Deleted** — orphaned duplicate seeder |
| `harness/system_prompts/bird_interact_agentic.md` | Full rewrite — correct tool names, mandatory `ask_user`, abstain channel |
| `harness/evaluators/calibration.py` | Added `[ABSTAIN:` to `_ABSTAIN_PATTERNS` |
| `baselines/grep/shim.py` | ID regex accepts `id:` form; doc_id emits `kb-{N}` |
| `tests/test_grep_shim.py` | Updated assertions to `"kb-4"` / `"kb-11"`; added bird-interact `id:` test case |

## Expected impact after reseed

| Metric | Before | Expected after |
|---|---|---|
| R@5 | 0.000 | >0.30 |
| gold_seen | 0.0 | >0.3 |
| hops_to_all_kb | -1.0 | positive integer |
| high_level accuracy | 0.0% | ≥15% |
| false_confidence_rate | 90% | <70% |
| exec accuracy | 10.0% | ≥20% |

## To activate

```bash
source ship/.envrc
tasting setup bird-interact --engine brain  # will reseed with correct aliases
tasting run --cell bird-interact/brain-agentic --limit 5  # smoke check
```

Expect R@5 > 0 on smoke. Full 30-task run should break 20%+ exec accuracy.

## Remaining work (Unit 5 — not in this PR)

- Follow-up sub-task scoring (SR-priority + SR-follow-up to compare vs paper Table 2).
- Per-task variable budget (`B = 6 + 2·m_amb + 2·λ_pat`).
- Post-seed contract verifier in `tasting setup` to prevent future seeder regressions.
