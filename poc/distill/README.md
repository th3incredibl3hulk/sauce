# Distill

Extraction pipeline for the Context Engine. Ingests raw documents, extracts structured
entities using an LLM, and writes them to the CE knowledge graph.

## Prerequisites

- Go 1.26+
- Docker (Postgres + embedding sidecar via `poc/graph`)
- At least one LLM API key

### API keys

Create `poc/distill/.env` with your keys:

```bash
export ANTHROPIC_API_KEY="sk-ant-..."
export OPENAI_API_KEY="sk-..."     # optional, for round-robin across providers
```

Source it before running: `source .env`. Both keys are optional individually but at
least one is required. When both are set, extraction round-robins across providers.

## Quick start

```bash
# 1. Start the graph server (Postgres, embedding sidecar, API on :8080)
cd poc/graph && make up

# 2. Ingest documents
cd poc/distill && go run ./cmd/ingest dir /path/to/docs \
  --project "my-project" \
  --use-case "Describe your use case in 1-5 sentences"

# 3. Ingest with a fixed ontology (e.g. analytics)
cd poc/distill && go run ./cmd/ingest dir /path/to/docs \
  --project "solar-analytics" \
  --ontology analytics \
  --use-case "SQL analytics agent for a solar panel monitoring database"

# 4. Dry run (extract only, no graph writes)
cd poc/distill && go run ./cmd/ingest dir /path/to/docs --dry-run

# 5. Search / traverse the graph
../../scripts/ce-search.sh "capacity factor" 3
../../scripts/ce-traverse.sh "power-capacity-factor" 2
```

## CLI flags

| Flag | Env var | Default | Description |
|------|---------|---------|-------------|
| `--project` | `DISTILL_PROJECT_ID` | | Project ID (required) |
| `--ontology` | | `default` | Ontology name: `default`, `analytics` |
| `--use-case` | `DISTILL_USE_CASE` | | Free-text use-case description for brief generation |
| `--api-key` | `ANTHROPIC_API_KEY` | | Anthropic API key |
| `--openai-key` | `OPENAI_API_KEY` | | OpenAI API key |
| `--model` | `DISTILL_MODEL` | `claude-haiku-4-5-20251001` | Anthropic model |
| `--openai-model` | `DISTILL_OPENAI_MODEL` | `gpt-4.1-mini` | OpenAI model |
| `--workers` | `DISTILL_WORKERS` | `8` | Parallel extraction workers |
| `--embed-url` | `CE_EMBEDDING_URL` | `http://127.0.0.1:8081` | Embedding sidecar for dedup |
| `--sim-threshold` | | `0.98` | Cosine similarity for embedding dedup |
| `--database-url` | `CE_DATABASE_URL` | `postgres://ce:ce@localhost:5432/ce?sslmode=disable` | Postgres URL |
| `--dry-run` | | `false` | Extract without writing to graph |

## Pipeline stages

```
parse -> extract -> entity resolve -> ontologist -> write
```

1. **Parse** — read files from the data directory (.md, .txt, .yaml, .json, .sql, .py, .csv)
2. **Extract** — LLM extracts entities and metadata against the ontology schema
3. **Entity resolve** — 3-tier dedup (exact, alias, embedding similarity) at write time
4. **Ontologist** — embed entities, discover candidate pairs, classify edges and entity types
5. **Write** — persist entities, edges, evidence, and entity types to Postgres

## Ontology system

An **ontology** determines what the extraction LLM is asked to produce and how properties
are stored. Everything use-case-specific lives in the ontology definition.

### Built-in ontologies

| Name | Flag | Entity types | Use case |
|------|------|-------------|----------|
| `default` | (none) | None (LLM discovers) | General-purpose: any domain, no SQL |
| `analytics` | `--ontology analytics` | Metric, Column, Table, Condition, Formula, JoinPath, Term, EnumValue, DataSource | SQL analytics agents |

Each ontology has an output format reference in `internal/schema/`:
- [`analytics.md`](internal/schema/analytics.md) — entity types, edge types, properties, and real search/traverse JSON

### Anatomy of an ontology

Defined in `internal/schema/ontology.go` as an `Ontology` struct:

```go
type Ontology struct {
    Name            string           // used as --ontology flag value
    EntityTypes     []EntityTypeDef  // what categories to extract
    EdgeTypes       []EdgeTypeDef    // what relationships to extract
    MetadataFields  []MetadataField  // what properties per entity
    ExtractionRules string           // domain-specific prompt rules
}
```

**Entity types** — categories the LLM classifies entities into. Each has a `Name` and a
`Definition` that acts as extraction guidance (3-5 sentences, very specific).

**Edge types** — typed relationships. Each has `FromTypes`/`ToTypes` constraints (empty = any).

**Metadata fields** — properties extracted per entity. The 5 universal core fields
(name, definition, aliases, domain, tags) are always present. Domain-specific fields go
into `Concept.Properties` as dynamic key-value pairs.

**Extraction rules** — free-text appended to the LLM extraction prompt for domain-specific
conventions.

### Adding a new ontology

1. Define a new `var XxxOntology = &Ontology{...}` in `internal/schema/ontology.go`
2. Add a case to the switch in `cmd/ingest/main.go`:
   ```go
   case "xxx":
       ont = schema.XxxOntology
   ```
3. Build: `go build ./...`
4. Run: `go run ./cmd/ingest dir /path/to/docs --ontology xxx --project my-project`

Or use the Claude Code skill: `/distill-usecase "describe your use case here"`

### MetadataField reference

```go
type MetadataField struct {
    Name        string // JSON key (e.g. "columns")
    Description string // what this field captures
    Type        string // "string", "string[]", or "object"
    Required    bool   // LLM must always emit this
    PromptHint  string // instruction shown to the LLM
    HintField   bool   // include in assembled context bundles
}
```

- `PromptHint` is the most important field — it's a direct instruction to the LLM.
  Write it as "copy the SQL expression verbatim", not "the SQL expression".
- `HintField` controls what appears in the compact context bundles served by the MCP
  server. Only for fields that downstream agents need at query time.

## MCP server

The MCP server (`cmd/mcp`) exposes `search_context` and `search_context_json` tools
for Claude Code and other MCP clients.

```bash
# Required env vars
export DISTILL_PROJECT_ID="my-project"
export DISTILL_BRAIN_URL="http://localhost:8787"  # or 8080 for local graph

# Run
go run ./cmd/mcp
```

Configure in `.mcp.json` for Claude Code integration.

## Architecture

```
cmd/ingest/          CLI entry point
cmd/mcp/             MCP server entry point
internal/
  schema/
    ontology.go      Ontology definitions (entity types, edge types, metadata)
    metadata.go      MetadataField helpers (prompt formatting, JSON schema)
  extract/
    extract.go       LLM extraction (Anthropic + OpenAI providers)
    brief.go         Use-case brief generation
  graph/
    writer.go        Entity/evidence writer with dedup
    ontologist.go    Embedding + edge/type classification pipeline
  assemble/
    assemble.go      Context bundle assembly for MCP
```
