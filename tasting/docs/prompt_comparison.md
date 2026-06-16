# System Prompt Comparison: paper vs neutral

Comparison of `system_prompt_paper.txt` (vendor upstream, matches paper Appendix R Figures 20–22) and `system_prompt_neutral.txt` (our cross-arm prompt) for the BIRD-Interact a-Interact setting.

---

## Purpose of each prompt

| | `system_prompt_paper.txt` | `system_prompt_neutral.txt` |
|---|---|---|
| **Used for** | Paper-replication runs (`--paper-mode`). Single arm only. | CE value experiment: all five arms (A0–A4) share this prompt. |
| **Goal** | Faithful reproduction of the vendor's published evaluation | Equal treatment of all tool surfaces so any accuracy delta is attributable to the KB mechanism, not the instructions |

---

## Side-by-side: what changed and why

### 1. Action format — not ported, intentionally

The paper prompt uses a strict ReAct format:

```
<thought>…</thought>
<interaction_object>Environment</interaction_object>
<action>get_schema()</action>
```

And ends with: `EACH TIME GIVE ONE ROUND RESPONSE, END YOUR RESPONSE AT '</action>'`

**Why the neutral prompt drops this:** The claude-sdk runner is a Claude Code instance that calls MCP tools natively. Imposing XML response tags would confuse it — it would emit `<action>` tags as text instead of making actual tool calls. The paper format was designed for the vendors' own inference loop, not Claude Code's tool-use protocol.

---

### 2. Submission mechanism — FIXED (was broken in initial draft)

| | Paper prompt | Neutral prompt |
|---|---|---|
| Submission action | `submit(sql)` — sends SQL to user for test feedback | `submit_sql` MCP tool (maps directly to paper's `submit`) |
| Fallback | n/a | Last `execute_sql` if `submit_sql` was never called |

**Why this matters:** `db_exec/shim.py` exposes two distinct tools:
- `execute_sql` — runs SQL and returns results (for trial-and-error)
- `submit_sql` — registers the definitive final answer

`formatter.py:30` gives `submit_sql` absolute priority:
```python
pred_sqls = [submit_sqls[-1]] if submit_sqls else ([exec_sqls[-1]] if exec_sqls else [])
```

The initial neutral prompt draft said _"the last execute_sql call is your submission"_ — this was factually wrong and would cause agents to never call `submit_sql`, submitting their last trial execution instead of a deliberate final answer. This is now corrected.

The corrected neutral prompt says: _"When you are confident, call **submit_sql** with your final SQL. This is your definitive answer — the evaluator uses the last submit_sql call. If you do not call submit_sql, the last execute_sql is used as a fallback."_

Both arms see the same `submit_sql` tool description from `db_exec`, so this change is fair across all arms.

---

### 3. Two-subtask structure — added to neutral (was missing)

The paper's a-Interact toy example (Figure 22) shows `submit()` returning:

> "Your SQL is correct! Now, here's a follow-up question from user: Can you also count how many distinct calibrated signals were detected during full moon phases?"

Each BIRD-Interact task has **two sub-tasks**: a priority question (ambiguous, requires KB/user) and a follow-up (state-dependent, depends on sub-task 1's result). The agent must know:
1. That `submit_sql` returns feedback (correct/incorrect) — not just acknowledges submission
2. That after a correct submission, a follow-up question will appear

The initial neutral prompt draft omitted this entirely. The agent would submit once and, seeing no further instruction, terminate — leaving sub-task 2 unattempted and failing the task. This is now corrected:

> "When you call `submit_sql`, the system runs the test cases and returns feedback: correct (and reveals the follow-up question) or incorrect (with an error)."
> "If `submit_sql` returns that your SQL is correct, read the follow-up question carefully and begin sub-task 2."

This is a **behavioral correctness fix**, not a bias fix — without it all arms would systematically fail sub-task 2. It applies equally across all arms.

---

### 4. Strategy ordering — aligned to paper intent, not paper text

| | Paper prompt | Neutral prompt (initial draft) | Neutral prompt (final) |
|---|---|---|---|
| Recommended first step | "First explore DB schema, column meaning **and** external knowledge" | Conditional heuristics only | "At the start of each sub-task, explore DB schema **and** KB" |
| Emphasis | STRONG push to ask user ("YOU WILL BE FIRED" × 2) | Equal weight | Equal weight |

**Why the original neutral prompt's conditional heuristics were insufficient:** The paper's strategy tip says to explore the KB *upfront as part of initial exploration*, on the same level as schema. The prior neutral prompt's conditional form ("KB first when metric names appear") would cause the agent to skip KB lookup when the question seemed schema-resolvable — exactly the 79% skip rate we observed. The fix is to make initial KB consultation unconditional (aligned with paper intent) while keeping tool naming generic (aligned with fairness across arms).

**Why we don't port the "YOU WILL BE FIRED" emphasis:** The paper's extreme user-first push created a systematic bias that caused agents to rely on user clarification over KB lookup, directly conflicting with the CE value we're measuring. Our goal is to observe the agent's natural tool preferences when both KB and user channels are available. Moderate equal-weight instructions achieve this. The paper's emphasis was designed to stress-test clarification skills, not to measure KB value.

**Why the old `system_prompt.txt`'s "ask_user first" was the root problem:** It mandated `ask_user` as the first step unconditionally. The agent learned that user clarification resolves everything and never developed a KB usage habit. 79% of traced tasks in the 2026-06-03 run skipped `search_context` entirely.

---

### 5. Action costs — not ported, by design

The paper prompt shows explicit costs: `execute=1, get_schema=1, ask=2, submit=3`. These are budget-consumption weights from the paper's Universal Cost Scheme (§4.2).

We are **not** running in `--paper-mode`, so no patience budget is being enforced. Adding cost hints to the neutral prompt without budget enforcement would mislead the agent (it would try to conserve "patience" that doesn't exist, asking fewer questions than it otherwise would). Omitting cost hints is correct.

---

### 6. SQL output contract — equivalent

Both prompts specify the same no-extra-columns rule:

| Paper | Neutral |
|---|---|
| (implied via evaluation description) | "Your final SQL must return EXACTLY the columns the question asks for — no more, no less" |

The neutral prompt makes this explicit because our prior run showed agents adding columns for "context" that failed evaluation. Both arms are subject to the same contract.

---

### 7. ABSTAIN clause — added in neutral, not in paper

The neutral prompt adds `[ABSTAIN: <reason>]` as a fallback when the agent genuinely cannot determine the answer. This is not in the paper prompt.

**Does it bias comparisons?** No. ABSTAIN applies equally across all five arms — the agent will abstain when it cannot find an answer regardless of which KB surface is attached. A Brain arm that abstains still tells us that Brain failed to help, which is honest.

**Why it's worth keeping:** Without it, agents hallucinate queries rather than admitting defeat. The prior run showed the agent inventing metric formulas (RTI, TEI, SDLR) after failing to find them — producing wrong SQL that looked plausibly correct. ABSTAIN makes failures visible rather than silent wrong answers.

---

## Fairness verdict

| Dimension | Paper prompt | Neutral prompt | Fair across arms? |
|---|---|---|---|
| Submission tool | `submit(sql)` = `submit_sql`, returns inline feedback | `submit_sql` (explicit), returns inline feedback, `execute_sql` fallback | ✓ Same tool and feedback loop in all arms |
| Two-subtask structure | Shown in toy example; agent continues after sub-task 1 | Explicitly described; agent told to continue after correct submission | ✓ Same instruction in all arms |
| KB strategy ordering | KB explored alongside schema (initial step) | KB + schema explored as initial step | ✓ Aligned with paper intent; tool-agnostic |
| User channel emphasis | Strong (FIRED × 2) | Moderate, equal weight | ✓ Same instruction in all arms; avoids 79%-skip artifact |
| Action format | XML ReAct (`<thought>/<interaction_object>/<action>`) | None (Claude Code native tool calls) | ✓ Appropriate for the runner |
| Budget awareness | Patience shown after each action | Not shown | ✓ Budget not enforced in experiment |
| Output contract | Implicit | Explicit | ✓ Same constraint, all arms |
| ABSTAIN | No | Yes | ✓ Applied equally, all arms |

The neutral prompt is fair: it names no specific tool by implementation name (`search_context` vs `get_knowledge_definition`), prescribes no mandatory tool ordering, and gives the agent the same instructions regardless of which KB surface is attached.

---

## What the prompts do NOT change

The following are held constant and outside both prompts:

- **Vendored evaluator** (`eval_commit 451fe2c`) — grades SQL correctness
- **user_sim routing** (AMB/LOC/UNA) — responds to questions based on task annotations, not the system prompt
- **`submit_sql` grading** — formatter.py always prefers `submit_sql` over `execute_sql`
- **`infra_state_hash`** — database state identical within a run
