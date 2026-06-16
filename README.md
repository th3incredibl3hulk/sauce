# SAUCE

**S**cratch **A**telier & **U**nified **C**ontext **E**ngine

A scratch workspace for rapid iteration, prototyping, and discovery work for the Context Engine initiative. This repo houses both research artifacts (ADRs, user research, competitive analysis) and proof-of-concept code.

## Repo Structure

```
docs/
├── adr/            Architecture Decision Records
├── research/       Research notes, competitive analysis, findings
└── interviews/     User interview notes, personas, journey maps

poc/                Proof-of-concept code (subdirs per experiment)

scripts/            Repo-level utility scripts
```

## Documentation

- **New to the Finch (`ship/`) work?** Start at [`ship/docs/ONBOARDING.md`](ship/docs/ONBOARDING.md).
- **Looking for a doc?** The whole tree is mapped in [`docs/README.md`](docs/README.md).

## Getting Started

Pick a directory and start writing. No build system or CI is configured yet — this is intentionally lightweight to keep the focus on discovery.

- **Starting research?** Drop markdown files in `docs/research/`.
- **Recording a decision?** Copy `ship/docs/adr/000-template.md` and number it sequentially.
- **Writing code?** Create a subdirectory under `poc/`.

## Archived snapshots

### `archive/octopodus` — MCP graph server (poc/octopodus)

The original `poc/octopodus/` MCP server — a Postgres + pgvector graph store exposing `resolve`, `get`, `curate`, `ontologist`, and `publish` tools — was superseded by `poc/graph/` (distillation pipeline + graph server) in May 2026.

Tag `archive/octopodus` preserves the final state of `poc/octopodus/` before it was removed. To restore:

```bash
git checkout archive/octopodus
```
