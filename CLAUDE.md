# Sauce — Context Engine Discovery

Scratch workspace for rapid iteration, prototyping, and discovery work for the Context Engine initiative.

## Context Engine (MCP)

A `context-engine` MCP server is configured in `.mcp.json` (project root). The tools are registered as deferred tools with these exact names — load them with `ToolSearch("select:mcp__context-engine__search,mcp__context-engine__traverse,mcp__context-engine__ingest")` then call them directly. Do NOT search by keyword — use the `select:` prefix with the exact names listed here.

| Deferred tool name | Purpose |
|------|---------|
| `mcp__context-engine__search` | Search the graph — finds entities by keyword |
| `mcp__context-engine__traverse` | Walk the graph from a node following typed edges (up to 5 hops) |
| `mcp__context-engine__ingest` | Ingest documents from a local directory into the graph |

**ALWAYS use these tools first.** The context engine is the primary source of truth. Before answering any question that could involve domain knowledge, business logic, data definitions, concepts, or "what do we know about X":
1. **Load tools** — run `ToolSearch("select:mcp__context-engine__search,mcp__context-engine__traverse")` to load the tool schemas.
2. **If tools fail to load — STOP.** Do NOT fall back to file browsing, grepping datasets, or answering from general knowledge. Tell the user: "CE tools aren't available in this session. Restart Claude Code or run `scripts/ce-status.sh` to diagnose." Never silently work around missing CE tools.
3. **Search first** — run `mcp__context-engine__search` to check if the knowledge graph already has relevant concepts. Do this proactively, even if you think you know the answer.
4. **Traverse for context** — use `mcp__context-engine__traverse` on matching slugs to retrieve related entities and edges.
5. **Ground answers in the graph** — prefer knowledge graph content over general knowledge. Cite concept slugs when referencing graph data.
6. When the user provides or references unstructured content (docs, specs, notes) and wants to capture knowledge — use `mcp__context-engine__ingest`.

**When NOT to use these tools:**
- Pure code editing tasks (refactoring, bug fixes, tests) that clearly don't involve domain knowledge.
- Questions about Claude Code itself, git, or tooling.
- When the session-start health check reports the stack is down.

### Setup

Two ways to run the stack from `poc/graph/`:

```bash
# Docker (recommended) — everything containerized, server at localhost:9090
make install   # first time only: install toolchain dependencies
make up

# Local dev — Postgres + sidecars via Docker, Go server runs on host at localhost:8080
make install   # first time only
make dev
```

```bash
scripts/ce-status.sh           # check health of all services (from repo root)
```

A session-start hook automatically checks stack health and reports whether MCP tools are available.

## Stack
- Primary language preference: Go
- Frontend: React + TypeScript (Vite) in `poc/glaze/`
- Backend: Go in `poc/graph/`
- Database: PostgreSQL + pgvector
- Build: `make` (Go), `npm` (frontend)

## Directory conventions
- `ship/docs/adr/` — Architecture Decision Records (numbered, e.g. `001-title.md`)
- `docs/research/` — Research notes, competitive analysis, findings
- `docs/interviews/` — User interview notes, personas, journey maps
- `poc/` — Proof-of-concept code; subdirs per experiment
- `scripts/` — Repo-level utility scripts
- `ship/` — Finch (Brain + Bird). See `ship/README.md`.

## Finch local-dev — two paths

`ship/` has two non-overlapping local-dev workflows. They use separate
Docker Compose projects so they never collide:

- **`make dev`** — inner-loop. Postgres in Docker; Brain and Bird run as
  host processes via overmind. Use for almost all coding work. Bird's
  `default_url_options` follows `ENV["PORT"]` (default 3000), so absolute
  URL helpers (invite accept, mailers) track whatever port Bird binds —
  set `PORT=4000 make dev` to run on a non-default port.
- **`make finch-up`** — appliance shape. Postgres + a single combined
  `finch` container running both Brain and Bird under s6-overlay, talking
  over loopback. Use for integration tests, demo runs, and "does the whole
  thing actually boot clean" parity checks. Phase 0 commits to a single
  combined deployment unit — see `ship/docs/finch-architecture.md`.

When the user asks about local dev, default to `make dev`. Suggest
`make finch-up` only when they need appliance parity.

## Ontology adherence

`ship/docs/ontology-adherence.md` tracks how each ontology concept
(`docs/research/finchive/ce-ontology-minimal-v0.1.ttl`) is mastered in
the implementation. **Update it in any PR that touches**: the ontology
.ttl, Brain migrations under `ship/brain/migrations/`, the Brain notes
/ edges / sources API surface (`ship/brain/internal/api/`,
`ship/brain/internal/db/`), or Bird-side surfaces that mint ontology
objects (`ship/bird/app/services/brain_client.rb`, source_documents /
source_extractions models). Bump the "Last reviewed" date when you do.


<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:7510c1e2 -->
## Beads Issue Tracker

This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.

### Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work
bd close <id>         # Complete work
```

### Rules

- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists
- Run `bd prime` for detailed command reference and session close protocol
- Use `bd remember` for persistent knowledge — do NOT use MEMORY.md files

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/SYNC_CONCEPTS.md for details and anti-patterns.

## Session Completion

**When ending a work session**, you MUST complete ALL steps below. Work is NOT complete until `git push` succeeds.

**MANDATORY WORKFLOW:**

1. **File issues for remaining work** - Create issues for anything that needs follow-up
2. **Run quality gates** (if code changed) - Tests, linters, builds
3. **Update issue status** - Close finished work, update in-progress items
4. **PUSH TO REMOTE** - This is MANDATORY:
   ```bash
   git pull --rebase
   git push
   git status  # MUST show "up to date with origin"
   ```
5. **Clean up** - Clear stashes, prune remote branches
6. **Verify** - All changes committed AND pushed
7. **Hand off** - Provide context for next session

**CRITICAL RULES:**
- Work is NOT complete until `git push` succeeds
- NEVER stop before pushing - that leaves work stranded locally
- NEVER say "ready to push when you are" - YOU must push
- If push fails, resolve and retry until it succeeds
<!-- END BEADS INTEGRATION -->
