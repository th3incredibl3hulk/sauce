# Ontology Builder

Monorepo with a Hono/Drizzle server and a Vite/React client.

## Prerequisites

- Node.js 20+
- pnpm
- Docker (for the Postgres database)

## Setup

```bash
pnpm install
```

### Environment variables

Copy the example files and fill in the values:

```bash
cp server/.env.example server/.env
cp client/.env.example client/.env
```

**`server/.env` is mandatory.** At minimum, set:

- `ANTHROPIC_API_KEY` — required. The server calls Claude from the ontology agent and document classifier. Without it, any AI-powered endpoint will fail at runtime.

Optional server variables: `DATABASE_URL` (defaults to the docker-compose Postgres), `PORT` (default 3000), `COLLIBRA_*` (for the Collibra import integration), and the `SKILLS_FF` / `PIPELINE_FF` / `WARNINGS_FF` feature flags.

`client/.env` only carries the feature flags — it's optional but keep it in sync with the server's flags.

## Development

Start Postgres and apply the schema, then run both apps:

```bash
docker compose up -d --wait postgres
pnpm --filter server db:push
pnpm dev
```

`pnpm dev` boots the server on `:3000` and the client on `:5173` in parallel.

To run a single package:

```bash
pnpm --filter server dev
pnpm --filter client dev
```

## Useful scripts

- `pnpm --filter server db:studio` — open Drizzle Studio
- `pnpm --filter server db:push` — re-apply schema (idempotent)
- `pnpm --filter client build` — build the client
