# Finch Scope 0 — Demo Driver (sauce-h6s.10)

Operator playbook for the **2026-04-30** end-to-end demo. The demo proves the
full Finch loop:

> Analyst uploads docs through the browser → Bird's Claude Haiku extractor
> mines notes → Brain stores them → analyst views and searches them in the
> browser → Claude Desktop hits Bird's MCP reverse proxy and retrieves the
> same notes back, with every tool call audited in `mcp_call_log`.

## What this directory contains

| File | Purpose |
|------|---------|
| `manifest.txt` | 24 cherry-picked `docs/` files the bootstrap pre-loads |
| `live-upload/` | 3 files held out for the live-upload moment in the demo |
| `claude_desktop_config.json.template` | Template the bootstrap fills in (uses `mcp-remote` stdio bridge) |
| `.claude_desktop_config.rendered.json` | (gitignored) rendered config the operator copies into Claude Desktop |
| `.last-bootstrap.json` | (gitignored) state file: project_id, OAuth secrets, token, URLs |

## Prerequisites

1. `direnv allow` in `ship/` (sets `BIRD_BRAIN_SHARED_SECRET`,
   `ANTHROPIC_API_KEY`, `BRAIN_DATABASE_URL`).
2. Either `make finch-up` (appliance shape — preferred for the demo) or
   `make dev` (host processes — faster iteration during dry-runs).
3. macOS Claude Desktop installed.
4. `node` / `npx` on PATH (mise-managed is fine; the bootstrap auto-detects
   the absolute path via `which npx` and bakes it into the rendered config).
5. `mcp-remote` will auto-install on first launch via `npx -y`. On first run,
   npx will fetch and cache mcp-remote (~5–10s); subsequent runs use the cache.

The bootstrap detects neither dev/appliance — it just expects Bird at
`localhost:3000` and Brain reachable via `BRAIN_DATABASE_URL`.

## Bootstrap

```bash
cd ship
make demo
```

Takes ≤ 6 min cold for 24 docs (sequential `perform_now` × ~10s/doc Haiku).
Costs ~$0.05 in Anthropic API. On exit you'll see a summary block with the
`project_id` and where the rendered config lives.

A clean run is **idempotent at the OauthApplication layer** (the
`finch-demo-claude-desktop` row is reused, secret rotated) and **creates a
fresh project** every time (so `project_id`, MCP URLs, and the rendered
Claude Desktop config change on each run — re-copy the config).

After the bootstrap, the wikilink resolver pass scans every extracted note's
body for `[[Title]]` references and materializes them into `ce:references`
edges via `POST /v1/notes/:id/links`. It's a one-shot demo-grade substitute
for **sauce-oue** (the rename-tolerant resolver). On the demo corpus this
produces ~130 edges across ~250 notes — enough density for `follow_links` to
return useful results on the architecture/proof notes.

## Dry-run checklist

1. `cd ship && direnv allow`
2. `make finch-up && make finch-healthcheck` (or `make dev` for fast iteration)
3. `make demo` — wait for `Demo ready.`
4. `cat ship/demo/.last-bootstrap.json` — confirm `access_token` present
5. `cp ship/demo/.claude_desktop_config.rendered.json \
        "$HOME/Library/Application Support/Claude/claude_desktop_config.json"`
6. **Quit Claude Desktop fully (cmd-Q)**, not just close the window. Relaunch.
7. Open **Settings > Developer**. Confirm `finch-explore` and `finch-admin`
   appear (give it ~5s for the `mcp-remote` stdio bridge to connect).
8. Run all talk-track questions in order (below). For the live-upload
   moment, drop `ship/demo/live-upload/*` into the Bird upload dialog at
   `http://localhost:3000/projects/<pid>` first; wait for the progress UI
   to complete; then ask the question.
9. Run `bin/show-call-log` (from `ship/bird/`); confirm rows for
   `search_notes`, `get_note`, `follow_links`, `add_note`, `link_notes`.
10. `make finch-down && make finch-up && make demo` — verify a fresh boot
    produces a working demo.

### Decision gate for sauce-h99

If Claude Desktop renders the current plain-text MCP error envelope
(e.g. `error: not_found`) badly during the dry run, file follow-up to flip
errors to `IsError:true`. If it renders fine, leave as-is.

## Talk-track (validated 2026-04-28 dry-run)

> **Phrasing matters.** Brain's full-text search uses keyword tsvector matching
> with English stemming. Lead Claude with **canonical multi-word terms from
> the corpus** rather than full-sentence prose paraphrases. "tiered fact
> extraction" hits the architecture note at score 0.235; "multiple tiers"
> returns 0 hits.

### Warm-up — single search → get
> Search this Finch project for "tiered fact extraction" and read the top result.

Exercises `search_notes` → `get_note`. Lands on the Tiered Fact Extraction
Architecture note. Sets up Q3.

### Q3 — `follow_links` (the explore triad)
> Now use follow_links on that note to see which tiers it references. Walk the chain.

Should call `follow_links` on the architecture note's id, then summarize the
linked Grep Tier / LLM FactProposer / Pipeline Phase Order notes the
resolver found. Rich answer; cited evidence; the demo's clearest "agent
walked the graph" beat.

### Q4 — admin write (closes the loop)
> Add a new note titled "Embedding Similarity Tier" describing a fourth tier
> that uses vector similarity to cluster facts before LLM proposal. Then link
> it to "Tiered Fact Extraction Architecture" so it shows up under follow_links.

Exercises both admin tools: `add_note` to create the new tier, then
`link_notes` to wire it into the graph.

### Q5 — loop close
> Now run follow_links on Tiered Fact Extraction Architecture again. What's there now?

Re-reads the graph; the new "Embedding Similarity Tier" appears in the
output. Agent wrote a note, linked it, then read it back. **The 10-second
"oh, it actually works" beat.**

### Audit reveal (operator action, not a question)

```bash
cd ship/bird && bin/show-call-log
```

Should show ~5–7 rows for the questions above with `principal=anonymous`
(or `finch-demo-claude-desktop` if `BIRD_MCP_AUTH_REQUIRED=true`), real
`tool_name`s, and reasonable `duration_ms`.

### Cuts under pressure

If sauce-i2y / sauce-ngk9 / sauce-pxnu aren't dry-run-clean by 2026-04-29
EOD: drop the live-upload moment, keep everything else. The retrieval +
write + audit story stands on its own.

## Troubleshooting

### demo:cleanup blast radius warning

**Do not run `make demo-cleanup` against a Brain shared with non-demo projects or with another operator's demo state.** The task matches projects by name pattern only; it cannot tell yours apart from someone else's. The bootstrap's strict regex match (`Finch Demo YYYY-MM-DDTHH:MM:SSZ`) protects against accidental deletion of unrelated projects, but a co-operator's demo will share that pattern. The `demo:cleanup` task only protects the `project_id` stored in the local `.last-bootstrap.json` — if two operators share the same Brain (dev/staging), this deletion scope is global and uncontrolled.

### Token expired (1h TTL)

```bash
cd ship && make demo-token
cp ship/demo/.claude_desktop_config.rendered.json \
   "$HOME/Library/Application Support/Claude/claude_desktop_config.json"
# Quit (cmd-Q) and relaunch Claude Desktop.
```

### Claude Desktop's "Custom Connectors" UI is greyed out

Corporate Claude Desktop deployments often disable Custom Connectors. The
`mcp-remote` stdio bridge in the rendered config works on free-tier and
corporate-locked Desktop alike — the config file's `mcpServers` mechanism
isn't gated.

### Settings > Developer says "no servers added"

Means `claude_desktop_config.json` wasn't loaded at all. Check:
- File path: `~/Library/Application Support/Claude/claude_desktop_config.json` (macOS)
- Did you fully quit Claude Desktop with cmd-Q? Closing the window isn't enough.
- Tail: `log stream --predicate 'process == "Claude"' --level debug | grep -i mcp`

### Servers appear but tool calls fail

- `missing tenant`: the rendered config is missing `X-Finch-Tenant`
  (regenerate with `make demo-token`).
- `connection refused`: Bird is down. Check `make finch-healthcheck` or
  `curl http://localhost:3000/up`.
- `invalid_token` / 401: token expired (1h TTL). `make demo-token` re-mints.

### Search returns nothing for plausible queries

Brain's tsvector matches keywords, not full-sentence paraphrases. If Claude
runs into this, prompt it with **canonical phrases from the loaded notes**
rather than your own paraphrase. The talk-track above is engineered around
this.

### follow_links returns empty array on a note that has wikilinks in body

The post-ingest resolver only matches `[[Title]]` against existing note
titles + aliases (with a few normalization strategies — slug, token-set,
substring). Wikilinks pointing to concepts outside the corpus (e.g.
`[[Devise]]`, `[[Lean 4]]`) won't resolve. Direct Claude at notes you
**know** have outbound edges:

- "Tiered Fact Extraction Architecture" (4 outbound)
- "Trust Model for Proof Objects" (3 outbound)
- "Lean 4 Proof Export" (4 outbound)
- "Technology Choices and Alternatives" (4 outbound)
- "Embedding Service Architecture Decision" (3 outbound)

Or query directly:

```sql
SELECT n.title, count(*) FROM edges e JOIN notes n ON n.id = e.from_note
WHERE e.project_id = '<pid>' GROUP BY n.title ORDER BY count(*) DESC LIMIT 10;
```

### Anonymous fallback (rodauth misbehaves under demo pressure)

```bash
# In ship/.envrc:
export BIRD_MCP_AUTH_REQUIRED=false
make finch-down && make finch-up   # or restart overmind for make dev
```

The rendered config still carries the bearer; Bird ignores it in anonymous
mode. The audit reveal will show `principal=anonymous` instead of
`finch-demo-claude-desktop`.

### MCP servers return 404 not_found for the project

Brain's `mcp_servers` table is gated. The bootstrap inserts
`(project_id, 'explore'/'admin', true)` via the `pg` gem. If activation
failed silently, query Brain's DB:

```bash
docker compose exec postgres psql -U finch -d brain -c \
  "SELECT * FROM mcp_servers WHERE project_id='<paste from .last-bootstrap.json>';"
```

Re-running `make demo` is the cleanest fix (creates a fresh project and
re-activates).

### Claude tries to use UUIDs from frontmatter as note IDs

Claude sometimes parses `sourcedFrom` / `extractorRun` UUIDs in note
frontmatter and tries to fetch them as Brain notes. Those are Bird-side
source_document / source_extraction IDs and return 404. Sauce-be5s tracks
filtering them out of MCP responses. Workaround for the demo: prompt
Claude with explicit titles instead of letting it invent navigation paths.

## Tech-debt notes

- The bootstrap opens a one-shot `pg` connection to `BRAIN_DATABASE_URL` to
  flip `mcp_servers.active` because Brain has no public HTTP endpoint for
  this. Tracked as **sauce-rc5h** (depends on **sauce-fcj**). The direct-DB
  write is encapsulated in `Demo::BrainPsql` so the swap to a `BrainClient`
  call is mechanical when the endpoint lands.
- The wikilink resolver is **not** sauce-oue. No rename-tracking, no
  incremental re-resolution on save, no edge teardown. It runs once at
  bootstrap time and produces enough graph density to make `follow_links`
  useful for the demo.
- The demo OAuth flow is `client_credentials` only with a static Bearer.
  Production-grade interactive OAuth (auth-code grant, DCR, discovery
  endpoints) is Scope 1+.
- `make finch-up` build is currently broken (sauce-9n2v) — boot-time auth
  guard fails during `assets:precompile`. Use `make dev` for the dry run
  until that's fixed.

## Out of scope

- sauce-h99 IsError:true cut-over (decided at dry run, separate PR)
- sauce-11r MCP tab UI (post-demo; obsoletes the bootstrap's OAuth seeding)
- sauce-fcj activation toggle endpoint (post-demo; obsoletes BrainPsql)
- sauce-oue full wikilink resolver (post-demo; obsoletes WikilinkResolver)
- sauce-50ud ce:Source mirroring to Brain (post-demo)
- sauce-be5s frontmatter filtering on MCP responses (post-demo polish)
- sauce-5wq7 tenant-scoped MCP / list_projects (post-demo; for multi-project agent flows)
