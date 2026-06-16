# CE Value Experiment 

**The question:** does Context Engine (semantic KB retrieval) actually improve text-to-SQL accuracy compared to a flat KB lookup? And does it hold even without a user disambiguation channel?  
   
---

## Why the last run didn't answer this

We got 29% success rate with Context Engine on a previous run but couldn't use it to claim anything, for three reasons:

- No baseline: 29% has no comparison point  
- Agent skipped retrieval 79% of the time: Context Engine never had a fair chance  
- System prompt told the agent to call `ask_user` first: retrieval was structurally deprioritized

Any "no CE value" result from that run would have been a measurement artifact, not a real finding.

---

## What we actually changed (and what we didn't)

The **only change** to fix the skip rate is the system prompt. The tool name (`search_context`), its description (served by Brain's MCP server), and the engine yaml are identical to the prior run. No tools were added, removed, renamed, or re-described.

- **Old prompt:** *"Before searching the KB or writing any SQL, call `ask_user` for every domain term."* → agent learned `ask_user → get_schema → execute_sql` resolves most tasks; `search_context` was never exercised.
- **New prompt (`system_prompt_neutral.txt`):** *"At the start of each sub-task, explore the database schema and the knowledge base. Do not skip KB exploration even if the question seems straightforward."* → KB exploration is an unconditional first step, not a fallback.

Whether this actually works is verified empirically via `retrieval_pct_invoked` after the first run. If it's still near zero, the prompt change didn't work and no conclusion is possible.

---

## What "flat KB lookup" means

It's the **bird-interact benchmark's own kb_oracle tools** — not grep/ls on .md files. There are three tools, all serving the full unmasked knowledge base:

| Tool | What it does |
|---|---|
| `get_all_external_knowledge_names` | Returns the names of all KB entries |
| `get_knowledge_definition` | Returns the definition for a given knowledge name |
| `get_all_knowledge_definitions` | Returns all definitions at once (everything loaded in one call) |

This is a name-keyed lookup — the agent can pull the entire KB in a single call if it wants. That's the baseline we're comparing against. The question is whether semantic retrieval (Brain) beats having everything available at once.

---

## The experiment

We run **5 arms** over the same tasks, same databases, same system prompt. The only thing that varies is what KB surface the agent has access to:

| Arm | KB surface | Schema tools | User clarification | What it answers |
| :---- | :---- | :---- | :---- | :---- |
| A0 | none | `get_schema` + column meanings | on | Floor — schema + user only |
| A1 | kb_oracle (3 tools above) | `get_schema` + column meanings | on | Baseline — specialised tools |
| **A2** | **Brain** (`search_context` etc.) | **removed** | **on** | **Does CE beat flat lookup? (primary)** |
| A3 | Brain | removed | off | Does CE hold without user channel? |
| A4 | kb_oracle | `get_schema` + column meanings | off | Control for A3 |

**Why `get_schema` is removed from A2/A3:** Brain ingests all three benchmark corpus files: `<db>_kb.jsonl` (concept notes), `<db>_schema.txt` (DDL), and `<db>_column_meaning_base.json` (column meanings). It contains the same information as the structured tools. Keeping `get_schema` on top of Brain would create retrieval redundancy and conflate the mechanism with the content. Removing it makes the comparison clean: **unified semantic retrieval over [KB + DDL + column meanings] vs three separate structured tools for the same information**.

**Primary verdict:** A2 − A1 = pure CE value, everything else equal.  
**Secondary verdict:** A3 − A4 = CE value without user clarification.  
**Floor:** A1 − A0 = value of having any KB at all.

---

## Are we measuring recall properly?

Yes — but it requires a Brain-side prerequisite. Brain's search response includes a `source_document` field with the original benchmark KB integer ID (`results[*].source_document.body.id`). We use this to compute `retrieval_recall@k` against the gold `external_knowledge` field per task.

This only works if the `source_document` branch is live in Brain's code. If the wrong side of a merge conflict won, `source_document` is absent and recall silently reads as 0. Verify before any Brain arm run:

```bash
curl -s "${BRAIN_PROJECT_MCP_URL%/mcp*}/v1/projects/<pid>/search?q=system+unavailability&limit=1" \
  | jq '.results[0].source_document.body.id'
# Must return an integer (e.g. 4). null = merge conflict not resolved.
```

Note: `retrieval_recall@k` is undefined for A1 — kb_oracle is a name-keyed lookup, not a ranked retrieval, so there's nothing to score recall against.

---

## The trust gate

If the agent doesn't actually call Context Engine in A2, any accuracy delta is noise. We track `retrieval_pct_invoked` — the fraction of tasks where Context Engine was queried at least once — in every run report.

We only interpret accuracy numbers if this is meaningfully above zero for A2. A result with `retrieval_pct_invoked` near zero is uninterpretable regardless of what the numbers say.

---

## Handling variance

The agent is non-deterministic (no temperature knob on the real Claude Code runner). We control for this by:

1. One full run per arm across the task set — the primary result  
2. Three repeat runs of the A1/A2 pair on a small subset with different seeds, to measure run-to-run noise directly

A delta is **actionable** if it exceeds that noise floor. If it's smaller, it's directional signal only.

---

## One design decision to align on

Both Brain (A2/A3) and kb_oracle (A1/A4) are seeded with the **full, unmasked** knowledge base. The question we're answering is "does CE help when knowledge is available?" — not "does CE help when knowledge is deliberately hidden?" This matches our real deployment condition.
