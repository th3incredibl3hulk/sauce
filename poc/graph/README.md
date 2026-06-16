# Context Engine — Semantic Context Engine PoC

A proof-of-concept semantic context engine that serves enterprise knowledge to AI agents and humans via a knowledge graph with vector search.

## Prerequisites

- Go 1.26.1+ (managed via `mise`)
- Docker & Docker Compose (e.g. Rancher Desktop)

## Quick Start

```bash
cd poc/graph
make up
```

This builds the Go binary and starts the full stack:
- **PostgreSQL** (pgvector) on port `5432`
- **Embedding sidecar** on port `8081` (takes ~60s on first start)
- **Cluster sidecar** on port `8082`
- **Context Engine API** on port `8080`
- **Glaze UI** on port `5173`

Check health:
```bash
make status              # from poc/graph/
../../scripts/ce-status.sh   # from anywhere in the repo
```

Stop everything:
```bash
make down       # keep data
make down-clean # wipe database too
```

### Environment variables

| Variable | Default | Description |
|----------|---------|-------------|
| `CE_DATABASE_URL` | `postgres://ce:ce@localhost:5432/ce` | Postgres connection string |
| `CE_LISTEN_ADDR` | `:8080` | HTTP listen address |
| `CE_EMBEDDING_ENABLED` | `true` | Enable vector embeddings |
| `CE_EMBEDDING_URL` | `http://127.0.0.1:8081` | Embedding sidecar URL |
| `CE_LLM_API_KEY` | `$ANTHROPIC_API_KEY` | API key for concept extraction and edge classification |
| `CE_LLM_MODEL` | `claude-haiku-4-5-20251001` | Model for LLM-powered features |
| `CE_LOG_FORMAT` | `json` | `json` or `text` |
| `CE_LOG_LEVEL` | `info` | `debug`, `info`, `warn`, `error` |

## Claude Code Integration

The Context Engine exposes an MCP server so Claude Code can search, query, and mutate the knowledge graph directly. When you open Claude Code in this repo with the stack running, it just works — no extra setup.

### How it works

1. **Session hook** — On conversation start, a health check runs automatically and tells Claude whether the MCP tools are available or the stack needs starting.

2. **MCP tools** — When healthy, Claude has access to:

   | Tool | What it does |
   |------|-------------|
   | `search` | Find concepts by keyword — returns name, domain, definition, related slugs |
   | `get` | Full concept detail by slug — definition, domain, relations, source documents |
   | `curate` | Extract concepts from unstructured text and add to the graph |
   | `ontologist` | Build full ontology: embed, discover relations, classify edges, organize domains |
   | `publish` | Mutate the graph (add/remove nodes, edges, actions) |

3. **Automatic routing** — Claude uses the tools when you ask about domain knowledge, business concepts, or "what do we know about X." It skips them for pure code tasks. No special prompt needed.

### First-time setup

```bash
# 1. Start the stack
cd poc/graph && make up

# 2. Open Claude Code in the repo root
cd ../.. && claude

# 3. Claude will report:
#    [Context Engine] Stack healthy — MCP tools available (search, get, curate, ontologist, publish).
```

### Project scoping

The Glaze UI (`:5173`) has a project switcher with a sparkle icon to "expose" a specific project to Claude Code. Only the exposed project's graph is visible to Claude — this lets you control what context Claude sees without switching the UI view.

### Configuration

The MCP server config lives in `.claude/settings.json` at the repo root. It uses a wrapper script (`scripts/ce-mcp.sh`) that resolves the binary relative to the repo, so it works for anyone who clones — no path editing needed.

The session health hook is at `.claude/hooks/ce-health.sh`.

## Troubleshooting

### Port already in use

If you see `bind: address already in use` for any port:

```bash
# Find and kill the process on that port (e.g. 8080)
kill $(lsof -i :8080 -t)
```

Common ports: `5432` (Postgres), `8080` (server), `8081` (embedding sidecar).

### Docker daemon not running

If you see `Cannot connect to the Docker daemon`:

Open **Rancher Desktop** (or your Docker provider) and wait for it to fully start before retrying.

### Postgres connection refused

Make sure Postgres is running and healthy:

```bash
docker compose up -d postgres
docker compose ps   # check health status
```

### Server exits with "0 concepts loaded"

Ensure `CE_COLUMN_DEFS` points to a valid definitions file with 1000+ entries. The default path (`../../eval/enterprise_definitions.json`) is relative to `poc/graph/`.

## Build

```bash
make build          # Build both binaries to bin/
make server         # Build server only
make cli            # Build CLI only
make test           # Run all tests with -race
make lint           # go vet
make clean          # Remove build artifacts
```

## Architecture

- **Server** (`cmd/server`) — REST API backed by an in-memory knowledge graph, synced to PostgreSQL with pgvector for persistence and vector search
- **CLI** (`cmd/cli`) — `ce` command-line client for humans and LLMs
- **Embedding sidecar** (`sidecar/`) — Dockerized service that generates embeddings on port 8081
