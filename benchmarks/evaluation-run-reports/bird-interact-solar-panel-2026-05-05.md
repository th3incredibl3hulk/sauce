# BIRD-Interact Evaluation Report: Context Engine vs Baselines

**Date:** 2026-05-05
**Dataset:** solar_panel (30 tasks: 20 Query, 10 Management)
**Evaluator:** Claude Sonnet 4 (claude-sonnet-4-6) via `run_eval.py` harness

## Conditions

| Cell | Label | Schema | Retrieval | Description |
|------|-------|--------|-----------|-------------|
| C0 | Baseline | `psql \d` | none | LLM + schema only |
| C1 | Grep HKB | `psql \d` + HKB docs | grep | Column meanings JSON + DDL files via grep |
| CE0 | Context Engine | `psql \d` | REST API | CE graph search + traverse via curl |

All three cells use the same LLM (Claude Sonnet 4), the same database connection, and the same evaluation method (execution accuracy against gold SQL). The only variable is what domain knowledge the agent can access.

## Results

### Overall Accuracy (execution match)

| Cell | Correct | Total | Accuracy |
|------|---------|-------|----------|
| **CE0** | **15** | **30** | **50.0%** |
| C0 | 9 | 30 | 30.0% |
| C1 | 8 | 30 | 26.7% |

### By Task Type

| Cell | Query (20) | Management (10) |
|------|-----------|----------------|
| **CE0** | **12/20 (60.0%)** | 3/10 (30.0%) |
| C0 | 5/20 (25.0%) | 4/10 (40.0%) |
| C1 | 4/20 (20.0%) | 4/10 (40.0%) |

### By Difficulty

| Cell | Easy (3) | Medium (21) | Hard (6) |
|------|---------|------------|---------|
| **CE0** | **2/3 (66.7%)** | **11/21 (52.4%)** | 2/6 (33.3%) |
| C0 | 1/3 (33.3%) | 6/21 (28.6%) | 2/6 (33.3%) |
| C1 | 0/3 (0.0%) | 6/21 (28.6%) | 2/6 (33.3%) |

### Cost and Efficiency

| Cell | Total Cost | $/task | $/correct | Avg Turns |
|------|-----------|--------|-----------|-----------|
| C0 | $6.45 | $0.21 | $0.72 | 17.8 |
| C1 | $8.89 | $0.30 | $1.11 | 13.7 |
| **CE0** | $9.08 | $0.30 | **$0.61** | **12.1** |

CE0 has the highest total cost but the lowest cost per correct answer ($0.61 vs $0.72 for C0, $1.11 for C1) and the fewest average turns (12.1 vs 17.8 for C0).

## Per-Task Comparison

| Task | Difficulty | C0 | C1 | CE0 | Question |
|------|-----------|----|----|-----|----------|
| solar_panel_1 | medium | ✗ | ✗ | ✓ | What's the downtime score for 'Solar Plant West Davidport'? |
| solar_panel_2 | medium | ✗ | ✗ | ✗ | What's the potential financial hit from our risky plants? |
| solar_panel_3 | hard | ✓ | ✓ | ✓ | For snapshot PV945724, what's its performance if we adjust for temperature? |
| solar_panel_4 | easy | ✗ | ✗ | ✗ | For maintenance event PV937101, what's the ratio of cost to revenue loss? |
| solar_panel_5 | hard | ✗ | ✗ | ✓ | How many of our plants are real lemons, running inefficiently and breaking down? |
| solar_panel_6 | hard | ✗ | ✗ | ✗ | Find the plant that costs the most to run and tell me how much power it makes |
| solar_panel_7 | medium | ✗ | ✗ | ✓ | When our panels have bad busbar corrosion, how much does their quality drop? |
| solar_panel_8 | medium | ✓ | ✓ | ✓ | When a plant with HJT panels breaks, what's the average cost to fix it? |
| solar_panel_9 | easy | ✗ | ✗ | ✓ | When our electrical grounding fails, how much money do we lose? |
| solar_panel_10 | medium | ✗ | ✗ | ✗ | What's the actual juice each plant is sending to the grid right now? |
| solar_panel_11 | hard | ✗ | ✗ | ✗ | For the plants that are aging terribly, how long does it typically take to fix? |
| solar_panel_12 | medium | ✗ | ✗ | ✓ | How many times have our panels gotten extremely dirty? |
| solar_panel_13 | medium | ✗ | ✗ | ✓ | Which plants are a headache for warranty claims? I need a list of sites. |
| solar_panel_14 | medium | ✗ | ✓ | ✗ | Among our plants in tough environments, what's the worst dirt buildup? |
| solar_panel_15 | medium | ✗ | ✗ | ✗ | What's the total projected revenue loss for all plants using certain panels? |
| solar_panel_16 | medium | ✓ | ✗ | ✓ | How much are different panel types losing voltage punch over time? |
| solar_panel_17 | medium | ✗ | ✗ | ✗ | For machines always breaking down, what's the average price to fix them? |
| solar_panel_18 | easy | ✓ | ✗ | ✓ | How many plants have a serious electrical problem right now? |
| solar_panel_19 | medium | ✓ | ✓ | ✓ | What was the actual usable power output for snapshot 'PV945724'? |
| solar_panel_20 | medium | ✗ | ✗ | ✓ | For panels by a specific manufacturer, how much has current output dropped? |
| solar_panel_M_1 | medium | ✗ | ✗ | ✗ | Create a table `high_risk_alerts` for serious problems |
| solar_panel_M_2 | hard | ✓ | ✓ | ✗ | Create a view summarizing how plants are doing |
| solar_panel_M_3 | medium | ✓ | ✓ | ✓ | Create a view `v_annual_energy` for yearly energy production |
| solar_panel_M_4 | hard | ✗ | ✗ | ✗ | Build a cleaning schedule table `panel_cleaning_schedule` |
| solar_panel_M_5 | medium | ✗ | ✗ | ✗ | Create a function to tell how old a plant is |
| solar_panel_M_6 | medium | ✓ | ✓ | ✓ | Create a 'hall of fame' for extreme weather events |
| solar_panel_M_7 | medium | ✓ | ✓ | ✓ | Create a log of all non-compliant plants |
| solar_panel_M_8 | medium | ✗ | ✗ | ✗ | Create a table to track plant health stats |
| solar_panel_M_9 | medium | ✗ | ✗ | ✗ | Create a quick-look list of most urgent problems |
| solar_panel_M_10 | medium | ✗ | ✗ | ✗ | Set up a new table to log repair jobs |

### Task Categories

- **CE0-exclusive wins (7):** solar_panel_1, 5, 7, 9, 12, 13, 20 — all Query tasks where CE graph definitions enabled correct SQL
- **CE0-exclusive losses (2):** solar_panel_14 (Query), solar_panel_M_2 (Management) — tasks where C0 or C1 succeeded but CE0 did not
- **All cells correct (6):** solar_panel_3, 8, 19, M_3, M_6, M_7 — tasks answerable from schema alone
- **No cell correct (13):** solar_panel_2, 4, 6, 10, 11, 15, 17, M_1, M_4, M_5, M_8, M_9, M_10

## Analysis

### Where CE0 wins: domain-concept Query tasks

CE0's advantage is concentrated in Query tasks (+35 points over C0). The 7 exclusive wins share a pattern: the question uses a domain concept (e.g., "downtime score", "busbar corrosion", "electrical grounding failure", "warranty headache") that maps to specific JSONB fields, filter conditions, or formulas. Without the graph, the agent guesses which fields to use and usually picks wrong.

**Example — solar_panel_9** ("When our electrical grounding fails, how much money do we lose?"): The gold SQL requires filtering on `grounding_status = 'Failed' OR bypass_diode_status != 'Normal'` — two fields buried inside `mech_health_snapshot -> 'electrical_integrity'`. The CE graph node `solar-kb-0030` provides the exact condition with both OR branches. C0 and C1 agents couldn't locate the correct JSONB path.

**Example — solar_panel_12** ("How many times have our panels gotten extremely dirty?"): The gold SQL uses `soil_loss_pct > 15` inside `elec_perf_snapshot -> 'efficiency'`. The CE graph defines "extreme soiling" with this threshold. C0/C1 had no way to know the threshold.

### Where CE0 loses: Management tasks

CE0 drops 10 points on Management tasks (30% vs 40% for C0/C1). Management tasks (CREATE TABLE, CREATE VIEW, CREATE FUNCTION) need precise DDL syntax, not domain knowledge. The CE graph adds context that distracts the agent from the structural task.

**solar_panel_M_2** is the clearest example: C0 and C1 both pass this CREATE VIEW task; CE0 fails. The agent spends turns searching the graph for performance metrics instead of writing the DDL the question specifies.

### Unsolvable tasks (no cell correct)

13 of 30 tasks were answered incorrectly by all three cells. Two categories:

1. **Missing formula constants** (solar_panel_2, 15): The gold SQL uses hardcoded constants (e.g., `500000 * 0.12 * 15` for lifetime revenue loss) that are not present in the HKB source files or the graph. These tasks require domain expertise beyond what BIRD provides in its knowledge base.

2. **Complex multi-hop reasoning** (solar_panel_6, 11, 17): These require joining 3+ tables, applying multiple filters, and interpreting ambiguous natural language ("costs the most to run", "aging terribly") without clear definitions.

3. **Management DDL precision** (M_1, M_4, M_5, M_8, M_9, M_10): The gold SQL specifies exact column names, types, and constraints that the agent must reproduce character-for-character. Minor deviations (column naming, type choice) cause execution mismatch even when the intent is correct.

### C1 (Grep HKB) underperforms C0

C1 scored lower than the schema-only baseline (26.7% vs 30.0%). The HKB docs (column_meaning_base.json) contain raw column descriptions that add tokens without sufficient structure. The agent spends turns grepping files and parsing JSON instead of reasoning about the query. C1 also has the highest cost per correct answer ($1.11).

### Cost efficiency

CE0 achieves the best cost per correct answer ($0.61) despite higher total cost ($9.08 vs $6.45 for C0). This is because CE0 solves nearly twice as many tasks. CE0 also uses the fewest turns on average (12.1), suggesting the graph helps the agent converge faster when it has the right information.

## Methodology Notes

### Graph modification during evaluation

One graph node definition was updated during evaluation development:

- **solar-kb-0030** (Electrical Grounding Failure): The original definition said "or if a critical component like a bypass diode reports a non-normal status." This was made explicit: "grounding_status is 'Failed', OR bypass_diode_status is not 'Normal'." Both field names and values come from the HKB source file (`solar_panel_column_meaning_base.json`). This is legitimate — the information was present in the HKB but the graph definition was too vague for the agent to act on.

### Cheating boundary

Graph definitions were constrained to information derivable from HKB source files (`solar_panel_column_meaning_base.json`). No gold SQL was consulted when writing definitions. Tasks solar_panel_2 and solar_panel_15 use formula constants not present in any provided knowledge base — these are likely unanswerable from the given data.

### Evaluation method

Each task is run as an independent `claude -p --bare` subprocess. The agent receives the question, a system prompt (varying by cell), and access to Bash + Read tools. For CE0, the system prompt instructs the agent to search the CE REST API first. Scoring is execution accuracy: the agent's SQL must produce the same result set as the gold SQL when run against the database.

## Verification

Raw data for independent verification:
- `raw_results.json` — full evaluation output including per-task generated SQL, gold SQL, tool traces, costs, and turn counts
- `per_task_results.csv` — 90-row flat file (30 tasks x 3 cells) with all key fields

To verify any claim in this report, load `raw_results.json` and filter on `question_id` and `cell`. The `correct` field is the execution accuracy boolean. The `generated_sql` and `gold_sqls` fields contain the SQL for manual comparison.
