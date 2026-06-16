# MTM task corpus — 2026-05-14

Follow-up to the Collibra connector session (same date). The harness was ready;
this session populated the dataset.

---

## What changed

Replaced the 5 fictional placeholder tasks in `text-to-sql-collibra@0.1.0/tasks.jsonl`
with 27 expert-authored NL→SQL tasks from the Moments That Matter (MTM) domain.

| Metric | Value |
|---|---|
| Tasks | 27 |
| Difficulty | 11 easy / 13 medium / 3 hard |
| Categories | 10 (current-risk-status, customer-deep-dive, funnel-stage-analysis, renewal-risk, milestone-event-analysis, arr-segmentation, cohort-benchmarks, full-adoption-summary, time-series-metrics, weekly-funnel-trend) |
| gold.references | empty (sealing deferred) |

### Files created / modified

| File | Change |
|---|---|
| `tasting/datasets/text-to-sql-collibra@0.1.0/_sources/mtm/README.md` | Provenance note |
| `tasting/datasets/text-to-sql-collibra@0.1.0/_sources/mtm/tests/*.yml` | 27 vendored source YAMLs |
| `tasting/scripts/text-to-sql-collibra/convert_mtm_tests.py` | Idempotent converter |
| `tasting/datasets/text-to-sql-collibra@0.1.0/tasks.jsonl` | Regenerated (27 tasks) |
| `tasting/datasets/text-to-sql-collibra@0.1.0/manifest.json` | Updated notes + sources block |
| `tasting/docs/integrations/collibra_integration.md` | §6 MTM domain appended |
| `tasting/tests/test_text_to_sql_collibra.py` | `test_mtm_conversion_smoke` added |

---

## Design decisions

**Semantic context excluded from vendored sources.** Only `tests/*.yml` was copied.
`semantics/`, `RULES.md`, and `dbt-models/` stay in the source repo and, ultimately,
in Collibra. The eval tests whether the agent can find that knowledge by navigating the
live catalog. Shipping it as files would collapse the experiment to a reading-comprehension
test.

**gold.references empty.** The source YAMLs carry no Collibra UUIDs — they pre-date the
catalog. Sealing (resolving table names → UUIDs via `search_assets`) is a one-off script
away, but deferred until after first numbers. The first run measures hypotheses 1 and 2
(Collibra lift, skill lift) via `task-success`; hypothesis 3 (navigation value) waits.

**converter is the source of truth.** `tasks.jsonl` is generated, not hand-edited. If
a task needs tweaking, change the source YAML in `_sources/mtm/tests/` and re-run
`convert_mtm_tests.py`.

---

## To run

```bash
# Verify connectivity
tasting setup text-to-sql-collibra

# Validate cells
tasting validate tasting/cells/text-to-sql-collibra/bash-agentic.yaml
tasting validate tasting/cells/text-to-sql-collibra/collibra-agentic.yaml

# Smoke (3 tasks, cheapest path)
tasting run-sweep \
  --cells text-to-sql-collibra/bash-agentic,text-to-sql-collibra/collibra-agentic \
  --limit 3

# Easy-only slice (cheapest, 11 tasks)
tasting run-sweep \
  --cells text-to-sql-collibra/bash-agentic,text-to-sql-collibra/collibra-agentic \
  --slice difficulty=easy
```

---

## Next steps

1. **Run smoke** — 3 tasks each cell. If `task-success` is higher for `collibra-agentic`,
   hypothesis 1 has signal. If flat, suspect either the tasks are too easy (agent writes
   correct SQL from general knowledge) or the system prompt needs tuning.
2. **Update the MTM-specific system prompt** — the current `text_to_sql_collibra_agentic.md`
   uses generic Collibra navigation. Add an MTM section with the key business rules from
   `RULES.md` (journeys, join keys, filter defaults). This is the "skill" for
   `collibra-with-skill-agentic`.
3. **Seal references** — run `seal_mtm_references.py` (to be written) to resolve table
   names → Collibra UUIDs, then re-run with `recall@k` to test hypothesis 3.
4. **Wire DuckDB DSN** — set `TASTING_COLLIBRA_DB_DSN` to unlock `sql-exec` evaluator.
   The DuckDB must expose `moments_that_matter.*` (the same schema targeted by gold SQL).
