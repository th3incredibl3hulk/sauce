# Finch — Implementation Brief

**Findable Index of Notes, Context & Hypermedia**

> **Status: Superseded where it conflicts with architecture v0.5.1+.**
> This brief (2026-04-22) defines Finch's *product shape* — the one-liner, the why, the data model, and the surfaces that ship in Scope 0. For *how the system is built* — Rails/Go split, auth model, storage topology, MCP transport, Postgres schema — the authoritative document is [`finch-architecture.md`](../ship/docs/finch-architecture.md). Where the two disagree, follow the architecture doc. The most visible drifts since the brief was written: CLI and MCP clients hit **Rails**, not the Brain directly (§5 below); the Rails UI placement question in §10 is resolved (Rails/Phlex, not React); there is no `api_keys` table on the Brain (auth moved to Rails via `rodauth-oauth`).
> Owner: Connor.
> Date: 2026-04-22 (brief); last cross-check against architecture: 2026-04-24.
> Sibling docs: [`../ship/docs/finch-architecture.md`](../ship/docs/finch-architecture.md) (authoritative architecture), `docs/research/finchive/` (ontology + design pack).

---

## 1. One-liner

Finch is a Go-based backend that lets teams collaboratively capture, curate, and retrieve the business context their agents need. It stores typed notes in Postgres, exposes them as YAML-frontmatter markdown files over a CLI (and later MCP), and ships to customers as a direct alternative to the context engine POC.

## 2. Why

Two outcomes define success, straight from Scope 0:

1. **Task completion goes up.** The agent acts correctly — on an analytics agent, the first query is the right query.
2. **Token cost stays managed.** The context layer narrows what the model sees instead of inflating every call.

Lifting a 0-shot retrieval baseline over fixed content plateaus quickly. The leverage is in **how context is built and maintained**, not just how it is retrieved. Finch prioritizes the curation surface first, retrieval second.

## 3. Positioning vs. context engine

|              | context engine                                                                       | Finch                                                               |
|--------------|--------------------------------------------------------------------------------------|---------------------------------------------------------------------|
| Location     | `poc/graph/`                                                                         | `shippable/finch/`                                                  |
| Intent       | Experimental, graph/ontology-first                                                   | Customer-shippable, notes-first                                     |
| Data model   | Concept graph with edges, domains                                                    | Typed notes (Note / ConceptNote / Fact) per the minimal CE ontology |
| Storage      | Postgres + pgvector                                                                  | Postgres (files are the interface, not the substrate)               |
| Retrieval    | Embedding + BM25, ontologist relations                                               | BM25 over note bodies, link-following on `ce:references`            |
| Governance   | None modeled                                                                         | None in MVP; `ce:sourceOwner`/author split anticipates it           |
| Relationship | Finch may *call* the context engine as a research eval track (Week 2). Otherwise independent. |

Finch is a fresh namespace and a fresh folder. Nothing lands in `poc/` if it is meant for customers; nothing lands in `shippable/` if it is still experimental.

## 4. Data model

Finch implements the minimal CE application profile defined in [`docs/research/finchive/ce-ontology-minimal-v0.1.ttl`](research/finchive/ce-ontology-minimal-v0.1.ttl).

### Classes in MVP

- `ce:Note` — concrete catch-all. What you write down when you don't yet know if it's a concept or a fact.
- `ce:ConceptNote` — definitional. "What is X."
- `ce:Fact` — declared in the ontology, **not written by Scope 0 code**. Turns on in Scope 1 feedback loop.
- `ce:Source` — the upstream system/doc/person a Note or Fact came from.
- `ce:Action` — executable retrieval affordance. **Declared, not executed, in Scope 0.** Execution lands in Scope 1.
- `ce:HumanAuthor`, `ce:AgentAuthor`, `ce:TeamAuthor` — all three shipped from day one even if only Human is user-facing initially.

### Storage: files-as-interface, Postgres-as-substrate

Users download, upload, and edit markdown files with YAML frontmatter. Finch persists the structured form in Postgres (note row + indexed body + frontmatter as typed columns / JSON). Serialization to markdown is on demand.

Why this split:
- Markdown files are ergonomic for humans, agents, and git-native tooling (Obsidian, Claude Code, etc.).
- Postgres gives us transactional writes, indexes, and a clean path to multi-user without reinventing a git-backed store.
- The `ce:locator` property is scheme-neutral — `pg:<project>/<uuid>@<tx>` in MVP, `git:<path>@<sha>` if we ever mirror to a repo.

### Projects = named graphs

Each project is an isolated graph (named graph in RDF terms). Cross-project queries are **not** supported in MVP; we expect the ask and will model it later. Project CRUD is flat — no links between projects.

## 5. Surfaces

**CLI and MCP both ship in Scope 0.** Cobra-based CLI is the primary iteration surface — faster dev loop, less plumbing, easy to script against — and MCP servers wrap the same handlers so the end-of-April demo exercises the MCP path end-to-end (agent → Explore MCP → notes).

### CLIs (Scope 0)

Two cobra-based binaries mirror the MCP surface split, so admin callers and explore callers get credentials and capabilities scoped appropriately from day one.

**`fincha`** — administrative surface. Project and note lifecycle, ingestion, export.

```
fincha project {create|list|delete} <name>
fincha note {add|edit|delete|get} --project <p> <file-or-id>
fincha note list --project <p> [--tag <t>] [--type <t>] [--author <a>]  # list with filtering
fincha note link <from-id> <to-id>              # creates ce:references edge
fincha import --project <p> [--into <folder>] <path>   # ingest into an existing folder path, or project root
fincha export --project <p>                     # bundle as markdown files
fincha mcp logs --project <p>
```

**`finche`** — explore / consumption surface. Read-only retrieval paths that mirror what the Explore MCP exposes to agents.

```
finche search --project <p> "<bm25 query>"
finche get    --project <p> <note-id>
finche follow --project <p> <note-id>           # list notes this one references
```

### MCP (Scope 0)

Two servers, clean split between administration and consumption. Tool names mirror the CLI verbs above — CLI groups by noun (`fincha note get`), MCP is flat so the noun moves into the name (`get_note`); the verbs (`add`, `get`, `list`, `delete`, `search`, `follow`, `link`) are identical on both surfaces:

- **Admin MCP** — `add_note`, `get_note`, `list_notes`, `delete_note`, `link_notes`, `search_notes`. Activatable/deactivatable per project.
- **Explore MCP** — `search_notes`, `get_note`, `follow_links` (traverses `ce:references`). Activatable/deactivatable per project — flipping it on is how a project signals it's ready for consumption.

`get_note` and `search_notes` appear on both intentionally — admin callers need them for management, explore callers need them to turn a query or follow result into a full-body payload.

Server descriptions are AI-generatable from project description, but editable.

### HTTP API (Scope 0)

The Go backend is the source of truth. CLI and MCP servers are thin clients. Endpoints mirror CLI subcommands. Bootstrapping via the `go-bootstrap` agent: chi router, pgx, goose migrations, cobra-rooted binary, viper config.

## 6. Scope 0 — end-of-April demo (2026-04-30)

**Demo:** a data analyst uploads markdown into a Finch project. An analytics agent (Claude, local) retrieves context via the user MCP and answers questions grounded in the uploaded content.

**In scope:**
- Projects (CRUD, isolated named graphs).
- Note CRUD via CLI, HTTP API, and Admin MCP (all three surfaces ship in Scope 0).
- YAML-frontmatter markdown import/export (round-trip).
- BM25 full-text search on note bodies.
- Wikilink resolution → `ce:references` edges, rename-tolerant by `ce:id`.
- `follow_link` traversal (one hop; depth-limited API if depth>1 is cheap).
- Admin MCP + Explore MCP (activatable, editable descriptions).
- MCP call log surfaced via `fincha mcp logs`.
- Thin browser UI for file browse/edit (can be Rails-adjacent if it lands there naturally; otherwise the CLI is enough for the demo).

**Out of scope for Scope 0 (explicit):**
- Ontology auto-building.
- Skills marketplace.
- Writing `ce:Fact` rows (type exists; no write path).
- Executing `ce:Action` (type exists; no runtime).
- Write-back from proposals into files.
- External connectors (Slack, Notion, dbt, Looker, catalogs).
- Temporal/expiry metadata on facts (facts aren't written yet).
- Discrepancy/duplicate detection.
- Agent trace ingestion.
- Graph-backed retrieval (Datalog, SPARQL).
- Governance, policies, SpiceDB.
- Cross-project queries.

## 7. Weeks 2-4 — directional, will firm up after Scope 0

### Week 2 — multi-user + feedback-loop input

- Login + user model; `ce:HumanAuthor` becomes user-facing.
- Permissions per project; MCP-server-level auth.
- First SaaS deploy.
- Feedback loop *input surface*: Explore MCP captures feedback items (`Todo`/`Done`), editable from CLI and UI. Not wired downstream yet.
- **Research:** run Finch and the context engine against the same eval harness (shared corpus, agent, task set) to measure whether graph-backed retrieval beats BM25-over-notes on task success. No runtime coupling — offline A/B only.

### Week 3 — Collibra integration + versioned context

- Pull Business Glossary + Data Products from Collibra as sources.
- Version a project's exposed MCP content. Force version in MCP URL so editors can stage changes before flipping.
- **Research:** summarization agent that produces a derived knowledge base from source files. Hypermedia retrieval on top of links.

### Week 4 — connectors + ingestion UX

- Confluence + GitHub connectors.
- Improved job status/progress for all ingestion paths.
- Productionize whichever Week 2/3 research track showed the most task-success lift.

## 8. Scope 1 placeholders (not committed, anticipated)

Promoting these to Scope 1 keeps Scope 0 honest.

- **`ce:Fact` write path.** Curator tool extracts structured facts from notes. Facts carry `sourcedFrom`, `about`, timestamps, optional `rationale`. Fact UI shows who/what/when/why.
- **`ce:Action` execution.** `ce:retrievableVia` becomes live: re-fetch from Source on demand. `actionKind` discriminator routes to http/sql/mcp/agent executors.
- **`propose_fact` / `suggest_note` MCP tools.** Agents and humans propose additions; PR-like review (impact score → approve/reject/edit).
- **Temporal facts.** `ce:validFrom` / `ce:validUntil` / `ce:deprecatedAt` / `ce:supersededBy` / `ce:supersedes` are declared in the ontology now (Scope 0) but written and queried starting in Scope 1. Maintenance agent flags facts approaching expiry; supersession chain answers "what replaced this?". Bitemporal: `ingestedAt` tracks system time, `validFrom`/`validUntil` tracks world time.
- **Discrepancy detection.** New fact vs. existing fact → surface conflict, propose resolution.
- **Agent trace ingestion.** Feedback loop closes: traces surface gaps → fact proposals.

## 9. Non-goals (Finch-wide, not just Scope 0)

- Finch is not the business/administrative frontend. A separate Rails app (not in this brief) covers billing, org management, admin UX. Finch exposes an HTTP API it consumes.
- Finch is not an ontology builder. It stores and retrieves; it does not propose schemas.
- Finch is not a replacement for the graph-backed retrieval research. That continues in parallel on the context engine.
- Finch does not call the context engine at runtime. Comparison between the two uses shared eval infrastructure only.

## 10. Open questions

- **UI placement.** Thin browser UI for Scope 0 — does it live in `shippable/finch/ui/` (React + Vite, parallel to glaze) or inside the Rails business-layer repo from day one? Scope 0 demo can run without it; decide before Week 1 starts.
- **Cross-project queries.** We know they'll be asked for. Defer the modeling decision to Scope 1, but keep the named-graph IRI scheme consistent now so we don't repaint later.
- **Markdown round-trip fidelity.** YAML frontmatter is easy; preserving exact markdown AST across edit-in-UI + edit-in-file is not. Pick a canonical renderer early (blackfriday / goldmark / custom) and accept that two-way diff may lose trivia.
- **`ce:AgentAuthor` sentinel in Scope 0.** Do we ship a named `agent:finch-importer` identity from day one (honest about agent authorship), or single-user everything until Week 2? Leaning former.
- **Rails frontend context.** Recent research on the Rails business layer needs to be pulled in before Week 3 to avoid surprises at the Finch ↔ Rails seam.
- **MCP log retention.** Scope 0 surfaces logs in UI; how long do we keep them, and what's the schema?

## 11. How to iterate on this brief

1. Challenge any section directly in PR comments or a follow-up draft.
2. When a section firms up enough to plan against, spawn beads under the `finch-scope0` epic.
3. Run `go-bootstrap` against a revision of this brief once sections 4, 5, 6 are stable. The bootstrapper generates the initial schema, models, and migrations from the brief — so those sections are the ones it will read first.
4. Keep the ontology TTL and this brief in lockstep: if a class or property changes here, update the TTL in the same PR.
