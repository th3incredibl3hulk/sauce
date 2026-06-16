# text-to-sql-collibra — Evaluation Guide

This benchmark measures whether agentic access to a live Collibra instance improves
text-to-SQL accuracy. Three cells create a controlled A/B comparison:

| Cell | What it tests |
|---|---|
| `bash-agentic` | Floor: Claude with no catalog access |
| `collibra-agentic` | Claude + Collibra navigation (10 tools) |
| `collibra-with-skill-agentic` | Claude + Collibra + company analyst workflow skill |

---

## 1. Prerequisites

```bash
# Python 3.11+ required
make tasting-install   # or: pip install -e "tasting[dev,ingest,agent-sdk,service]"
```

## 2. Configure Collibra credentials

```bash
# Instance URL
export TASTING_COLLIBRA_URL=https://<tenant>.collibra.com

# Auth — OAuth (preferred)
export TASTING_COLLIBRA_AUTH_METHOD=oauth
export TASTING_COLLIBRA_CLIENT_ID=<client-id>
export TASTING_COLLIBRA_CLIENT_SECRET=<client-secret>

# Or Basic auth
export TASTING_COLLIBRA_AUTH_METHOD=basic
export TASTING_COLLIBRA_USERNAME=<username>
export TASTING_COLLIBRA_PASSWORD=<password>

# Optional — enables execute_sql tool and sql-exec evaluator
export TASTING_COLLIBRA_DB_DSN=postgres://user:pass@host:5432/dbname
export TASTING_DB_DSN=${TASTING_COLLIBRA_DB_DSN}

# Anthropic API key
export ANTHROPIC_API_KEY=sk-ant-...
```

## 3. Prepare tasks

The seed `tasks.jsonl` contains 5 synthetic tasks with `REPLACE_WITH_*` placeholder UUIDs.
You must replace them with real Collibra asset UUIDs from your instance.

```bash
# Edit the tasks file and replace placeholder UUIDs
$EDITOR tasting/datasets/text-to-sql-collibra@0.1.0/tasks.jsonl
```

Each task has:
- `query`: the natural language question
- `gold.sql`: the reference SQL
- `gold.references`: list of Collibra asset UUIDs the agent should visit (Tables, Columns, Business Terms)

To find the right UUIDs, navigate your Collibra instance — asset UUIDs are in the URL
when you open an asset detail page.

## 4. Setup (verify connectivity)

```bash
tasting setup text-to-sql-collibra
```

This checks:
- `TASTING_COLLIBRA_URL` is set
- Credentials are present
- `tasks.jsonl` exists on disk
- Fires an OAuth ping to confirm the instance is reachable

## 5. Validate cells

```bash
tasting validate tasting/cells/text-to-sql-collibra/bash-agentic.yaml
tasting validate tasting/cells/text-to-sql-collibra/collibra-agentic.yaml
tasting validate tasting/cells/text-to-sql-collibra/collibra-with-skill-agentic.yaml
```

Each `validate` call:
1. Checks schema v2 compliance
2. Verifies required env vars are set
3. Fires an MCP probe (stdio subprocess) for the Collibra shim

If the shim probe fails, debug with:
```bash
echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"probe","version":"0"}}}' \
  | python3 tasting/baselines/collibra/shim.py 2>/tmp/collibra_shim_err.txt
cat /tmp/collibra_shim_err.txt
```

## 6. Run

```bash
# Smoke — 5 tasks each
tasting run-sweep \
  --cells text-to-sql-collibra/bash-agentic,\
text-to-sql-collibra/collibra-agentic,\
text-to-sql-collibra/collibra-with-skill-agentic \
  --limit 5

# Full run (all tasks)
tasting run-sweep \
  --cells text-to-sql-collibra/bash-agentic,\
text-to-sql-collibra/collibra-agentic,\
text-to-sql-collibra/collibra-with-skill-agentic
```

Cost guidance:
- `bash-agentic`: ~$0.25/run (5 tasks)
- `collibra-agentic`: ~$1.50/run (5 tasks) — Collibra API calls add turns
- `collibra-with-skill-agentic`: ~$1.75/run (5 tasks)

Always use `--limit 5` on first runs.

## 7. Reading results

```
runs/<run_id>/report.md
```

Key metrics:

| Metric | What it means |
|---|---|
| `exec_accuracy` | 1.0 if the SQL produces the same result as gold SQL; -1 if DSN not set |
| `recall@k` | Fraction of gold Collibra assets retrieved (Collibra cells only) |
| `precision@k` | Fraction of retrieved assets that are in the gold set |
| `task_success` | LLM judge: did the agent correctly answer the question? |
| `cost_usd` | Total spend per task |
| `turns` | Number of agent turns (more = more navigation calls) |

The leaderboard shows three comparable rows (same `config_hash` prefix — dataset +
evaluators + holdout). Use the UI for visual comparison:

```bash
make tasting-serve &
make tasting-ui-dev   # http://localhost:5173
```

## 8. Authoring new tasks

Add rows to `tasting/datasets/text-to-sql-collibra@0.1.0/tasks.jsonl`:

```jsonl
{"schema_version": 1, "task_id": "ttsc-006", "dataset_id": "text-to-sql-collibra@0.1.0", "kind": "text-to-sql", "query": "Your NL question here", "context": {"difficulty": "medium"}, "gold": {"sql": ["SELECT ..."], "references": ["<table-uuid>", "<column-uuid>"]}}
```

Task IDs must be unique. Use `ttsc-NNN` format. Difficulty: `easy`, `medium`, `hard`.

## 9. Troubleshooting

### `recall@k = 0.0` on all Collibra tasks
Gold UUIDs don't match what the agent visits. Check:
1. Are the `gold.references` real UUIDs from your Collibra instance? (Replace `REPLACE_WITH_*` placeholders)
2. Does `search_assets` return assets with the same UUIDs? Test manually:
   ```bash
   python3 -c "
   import os, json
   os.environ['TASTING_COLLIBRA_URL'] = os.environ['TASTING_COLLIBRA_URL']
   from tasting.baselines.collibra._client import CollibraClient
   c = CollibraClient()
   print(json.dumps(c.list_assets(name='customers', limit=3), indent=2))
   "
   ```

### `exec_accuracy = -1.0`
`TASTING_DB_DSN` not exported. Set it and re-run.

### MCP probe fails (`server closed stdout unexpectedly`)
See probe command in §5. Common causes:
- Missing `requests` package: `pip install requests`
- `TASTING_COLLIBRA_URL` not set in the subprocess env (env block in YAML)
- Auth failure — check credentials

### `TASTING_COLLIBRA_URL is not set` inside shim
The cell YAML must pass env vars via `engine.mcp.env`. Verify the `${...}` vars are
exported in your shell before running — the harness resolves them at startup.

### SQL-exec evaluator not scoring
`TASTING_DB_DSN` must point to the same database described by Collibra. The DSN is
separate from `TASTING_COLLIBRA_DB_DSN` — set both:
```bash
export TASTING_COLLIBRA_DB_DSN=postgres://...
export TASTING_DB_DSN=${TASTING_COLLIBRA_DB_DSN}
```
