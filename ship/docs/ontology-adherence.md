# Ontology Adherence Tracker

| Field | Value |
|---|---|
| Ontology | `docs/research/finchive/ce-ontology-minimal-v0.1.ttl` (v0.1.0-minimal, dated 2026-04-22) |
| Schema range | Brain migrations 00001 → 00008 |
| Audience | Engineers working on Brain, Bird, or the ontology |
| Last reviewed | 2026-05-17 (connor-savage, sauce-lsly — Brain wire shapes for Note + Project + McpServer + McpLog now expose `tenant_id`; Bird's `ensure_tenant_match` policy pre-check now non-tautological on instance-level authorize sites. No ontology class change; this is a tenant-scoping invariant clarification.) |
| Previously reviewed | 2026-05-07 (erkan-turut, Brain Explore MCP tools (`search_notes`, `get_note`, `follow_links`) now consumed by the external tasting harness via HTTP MCP transport — first end-to-end exercise of the Explore MCP surface beyond unit tests) |
| Phase | Scope 0 (demo: 2026-04-30) |

This file tracks how closely our implementation adheres to the
Context Engine ontology, where each ontology concept is mastered
(Brain / Bird / split / not yet implemented), and which open beads
move us toward green. Every `owl:Class`, `owl:DatatypeProperty`, and
`owl:ObjectProperty` in the .ttl gets a row.

**Update triggers**: edit this file in any PR that touches the
ontology .ttl, Brain migrations, the Brain notes/edges/sources API,
or the Bird-side surfaces that mint ontology objects (e.g.
`brain_client.rb`, source_documents/source_extractions models). See
`/CLAUDE.md` for the project-level reminder.

## Adherence rubric

| Mark | Meaning |
|---|---|
| 🟢 | Matches: ontology contract honored end-to-end (schema + API + handler + tests). |
| 🟡 | Intentional divergence: documented choice to deviate (e.g. encode `ce:sourcedFrom` in `notes.frontmatter` rather than as a graph edge). Not a bug — has a rationale and a known cost. |
| 🔴 | Silent drop / data-loss / undocumented divergence. Bug to fix. |
| ⚪ | Not implemented yet. Planned for a later phase or unscoped. |

## "Mastered in" semantics

- **Brain** — schema row + API + handler enforcement live in
  `ship/brain/`. Authoritative system-of-record.
- **Bird** — primary representation lives in Bird's Postgres
  (`ship/bird/`). Brain may carry a projection or a foreign id.
- **Split** — no single owner; the concept's data is spread across
  both services or encoded indirectly (e.g. as JSONB frontmatter).
  Always a 🟡 unless there's a documented reason it's 🟢.
- **—** — no implementation exists yet.

## Status summary

### Classes

| Concept | Mastered in | Adherence | Open beads | Notes |
|---|---|---|---|---|
| [`ce:Note`](#cenote) | Brain | 🟢 | — | Schema, API, MCP, author provenance all wired (sauce-pvqv landed via PR #75). |
| [`ce:ConceptNote`](#ceconceptnote) | Brain (discriminator only) | 🟡 | — | Stored as `notes.type='ce:ConceptNote'`; no class-specific validation or invariants |
| [`ce:Fact`](#cefact) | Brain (discriminator only) | 🟡 | — | Stored as `notes.type='ce:Fact'`; SHACL invariants (about, sourcedFrom) not enforced |
| [`ce:Source`](#cesource) | Bird (de facto) + Brain stub | 🟡 | sauce-0nem, sauce-cm65, sauce-81yl | Brain `sources` table unused; Bird `source_documents` is the working surface, minted via folder-upload UI (sauce-ngk9) |
| [`ce:Action`](#ceaction) | — | ⚪ | — | No representation; deferred until connectors land (Phase 1+) |
| [`ce:Author`](#ceauthor) | Brain | 🟢 | — | `notes.author_type` + `notes.author_id` forwarded end-to-end (HTTP create, MCP `add_note`, Bird `BrainClient`). Validation parity across transports. |
| [`ce:HumanAuthor`](#cehumanauthor) | Brain | 🟢 | — | Column default applied only when caller omits `author_type`; explicit values now honored. |
| [`ce:AgentAuthor`](#ceagentauthor) | Brain | 🟢 | — | Bird extraction job (`source_document_extraction_job.rb`) mints notes with `author_type=ce:AgentAuthor` + `author_id=finch-extractor:<model>:<ver>`. |
| [`ce:TeamAuthor`](#ceteamauthor) | — | ⚪ | — | No team-level authorship use case yet |

### Properties

| Property | Domain → Range | Mastered in | Adherence | Open beads | Notes |
|---|---|---|---|---|---|
| [`ce:prefLabel`](#ceprefLabel) | Note → string | Brain | 🟢 | — | `notes.title` |
| [`ce:altLabel`](#cealtLabel) | Note → string | Brain | 🟢 | — | `notes.aliases` (TEXT[] with GIN index) |
| [`ce:id`](#ceid) | Note → string | Brain | 🟢 | — | `notes.id` (UUID PK) |
| [`ce:locator`](#celocator) | Note → string | Split (frontmatter convention) | 🟡 | — | Stored as `frontmatter.path` per `sauce-uhvo` extraction spec; not a typed column |
| [`ce:about`](#ceabout) | Note → ConceptNote | — | ⚪ | — | No edge representation; not enforced on Fact |
| [`ce:references`](#cereferences) | Note → Note | Brain | 🟡 | sauce-i6bj, sauce-oue | `edges` table; rel_type hardcoded to `ce:references` (sauce-i6bj); no automated wikilink resolution yet (sauce-oue) |
| [`ce:sourcedFrom`](#cesourcedFrom) | Fact → Source | Split (frontmatter shim) | 🟡 | sauce-0nem | Stored as `frontmatter.sourcedFrom = <Bird SourceDocument.id>`; not a Brain edge |
| [`ce:ingestedBy`](#ceingestedBy) | Note → Author | Brain | 🟢 | — | API + MCP forward `author_type`/`author_id`; `db.Create` INSERTs them; `db.Update` deliberately omits (authorship immutable). |
| [`ce:sourceOwner`](#cesourceOwner) | Source → Author | — | ⚪ | — | No column on `sources`; deferred with sauce-0nem out-of-scope |
| [`ce:rationale`](#cerationale) | Note → string | — | ⚪ | — | No column; could be carried in frontmatter but not standardized |
| [`ce:ingestedAt`](#ceingestedAt) | Note → dateTime | Brain | 🟢 | — | `notes.created_at` |
| [`ce:updatedAt`](#ceupdatedAt) | Note → dateTime | Brain | 🟢 | — | `notes.updated_at` |
| [`ce:lastRetrievedAt`](#celastRetrievedAt) | Fact → dateTime | — | ⚪ | — | No re-fetch path; deferred with `ce:Action` |
| [`ce:validFrom`](#cevalidFrom) | Fact → dateTime | — | ⚪ | — | World-time tracking deferred |
| [`ce:validUntil`](#cevalidUntil) | Fact → dateTime | — | ⚪ | — | World-time tracking deferred |
| [`ce:deprecatedAt`](#cedeprecatedAt) | Note → dateTime | — | ⚪ | — | No soft-delete; supersession + audit chains not yet supported |
| [`ce:supersededBy`](#cesupersededBy) | Fact → Fact | — | ⚪ | — | No supersession edges |
| [`ce:supersedes`](#cesupersedes) | Fact → Fact | — | ⚪ | — | Inverse of `ce:supersededBy` — same status |
| [`ce:retrievableVia`](#ceretrievableVia) | Fact\|Source → Action | — | ⚪ | — | No Action representation |
| [`ce:actionKind`](#ceactionKind) | Action → string | — | ⚪ | — | No Action representation |
| [`ce:actionTarget`](#ceactionTarget) | Action → string | — | ⚪ | — | No Action representation |
| [`ce:actionInputSchema`](#ceactionInputSchema) | Action → string | — | ⚪ | — | No Action representation |
| [`ce:actionOutputSchema`](#ceactionOutputSchema) | Action → string | — | ⚪ | — | No Action representation |

### SHACL shapes

| Shape | Status | Notes |
|---|---|---|
| `ce:NoteShape` | ⚪ | No write-side validator. NOT NULL columns + defaults guarantee `ce:id`/`ce:prefLabel`/`ce:ingestedAt` are populated and that every note records *some* `author_type` for `ce:ingestedBy`. Caveat: `ce:ingestedBy` is ontologically `Note → Author` (entity), not `Note → string`; with `author_id` nullable, the column pair encodes an Author *reference* but not a materialized Author *instance*. Whether that satisfies SHACL `sh:class ce:Author` depends on future Author-entity design (sauce-0nem-adjacent). Other SHACL constraints unenforced. |
| `ce:FactShape` | ⚪ | `ce:about`/`ce:sourcedFrom` minCount invariants not enforced. Notes typed `ce:Fact` are accepted with no edges. |
| `ce:SourceShape` | ⚪ | `ce:sourceOwner` not enforced; column doesn't exist. |
| `ce:ActionShape` | ⚪ | No Action representation. |

---

## Per-entity detail

### `ce:Note`
- **Ontology**: `docs/research/finchive/ce-ontology-minimal-v0.1.ttl:53-56`
- **Schema**: `ship/brain/migrations/00003_notes.sql:5-19`
- **API**: `ship/brain/internal/api/notes.go` (`Note`/`NoteInput` structs incl. `AuthorType`/`AuthorID`), CRUD under `/v1/projects/{pid}/notes`; MCP `add_note` parity at `ship/brain/internal/api/mcp_admin.go:72-145`.
- **Adherence**: 🟢 — schema, HTTP create/update, MCP `add_note`, and Bird `BrainClient.create_note` all carry author provenance. `db.Update` deliberately omits author fields (authorship is immutable post-create).
- **Open beads**: none directly. Edges-surface cleanup (`sauce-i6bj`) is tracked under `ce:references`.

### `ce:ConceptNote`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:58-61` (subClassOf `ce:Note`, `skos:Concept`)
- **Schema**: implicit — `notes.type='ce:ConceptNote'` per `sauce-uhvo` extractor convention
- **API**: same as `ce:Note`
- **Adherence**: 🟡 — discriminator works for tagging, but no class-specific invariants are enforced (no required fields, no edge constraints). A ConceptNote with empty body is accepted.
- **Intentional divergence**: yes for Scope 0 — discriminator-only is enough for the demo's classification rubric.

### `ce:Fact`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:63-66` (subClassOf `ce:Note`, `prov:Entity`)
- **Schema**: implicit — `notes.type='ce:Fact'`
- **API**: same as `ce:Note`. Note: `sauce-uhvo` extraction prompt explicitly forbids Claude from emitting `ce:Fact` (Scope 1 write path not shipped).
- **Adherence**: 🟡 — type accepted; SHACL invariants (`ce:about` minCount 1 → ConceptNote; `ce:sourcedFrom` exactly 1 → Source) entirely unenforced. Fact temporal properties (`validFrom`/`validUntil`/`lastRetrievedAt`) absent.
- **Plan**: no dedicated bead yet; revisit at Phase 1 fact-validation work.

### `ce:Source`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:79-82`
- **Schema**: `ship/brain/migrations/00005_sources.sql` — minimal stub (id, project_id, name, uri, source_type, created_at). No API, no callers.
- **De facto implementation**: Bird `source_documents` (sauce-5lac, schema landed) holds the bytes + metadata; provenance carried in `notes.frontmatter.sourcedFrom = <Bird SourceDocument.id>` per `sauce-uhvo`. As of `sauce-ngk9`, rows are minted via the folder-upload UI on the project show page (`POST /projects/:id/notes/upload` → `SourceDocumentsController#create`); no longer seed-only.
- **Adherence**: 🟡 — intentional Scope 0 divergence per `sauce-cm65` ADR (retain bytes in Bird ActiveStorage). Brain `sources` row is dead code today.
- **Open beads**: `sauce-0nem` (Brain ce:Source first-class + inline publish), `sauce-cm65` (retention ADR), `sauce-81yl` (capture `webkitRelativePath` to populate `relative_path` from the browser folder pick)

### `ce:Action`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:84-87`
- **Implementation**: none
- **Adherence**: ⚪ — no class, no schema, no API
- **Plan**: deferred until connectors land (Phase 1+); explicitly out-of-scope on `sauce-0nem`.

### `ce:Author`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:93-96` (abstract base)
- **Schema**: `notes.author_type` (NOT NULL DEFAULT `ce:HumanAuthor`) and `notes.author_id` (nullable) on `ship/brain/migrations/00003_notes.sql:11-13`.
- **API**: `Note` and `NoteInput` expose `AuthorType` (string) + `AuthorID` (`*string`); see `ship/brain/internal/api/notes.go:59-66,141-152`. Both HTTP create and MCP `add_note` validate via shared `validateAuthorFields` (UTF-8, NUL-byte, rune-cap, no whitespace-only `author_type`). `db.Create` INSERTs both columns using a COALESCE/NULLIF pattern so empty string preserves DB defaults; `db.Update` deliberately omits author columns from SET (authorship is immutable post-create).
- **Adherence**: 🟢 — landed via `sauce-pvqv` (PR #75): Brain HTTP create + MCP add_note + Bird `BrainClient.create_note` + extraction job all carry the fields with transport parity.
- **Open beads**: none.

### `ce:HumanAuthor`
- See `ce:Author`. Default value applied only when caller omits `author_type` (column default + COALESCE/NULLIF behavior). Explicit values are honored.
- **Adherence**: 🟢 — for current callers. Brain has only two note-create entry points today (HTTP `createNote`, MCP `add_note`); Bird's `NotesController` has no `create` action, so no human-UI path is silently dropping author identity.
- **Forward-looking**: if/when a Bird human-create UI surface lands (paired with `sauce-5ba` auth), it MUST plumb the authenticated session id into `author_id` on the `BrainClient.create_note` call. Without it, every human-authored note will carry `author_type=ce:HumanAuthor` + `author_id=NULL` — true authorship class, lost identity. File a bead at that point if it isn't already covered by the auth-UI work.

### `ce:AgentAuthor`
- See `ce:Author`. Bird's `source_document_extraction_job.rb:38-39,288-289` pins `author_type="ce:AgentAuthor"` and `author_id="finch-extractor:<model>:<version>"` on every Claude-minted note; forwarded by `BrainClient.create_note` (`ship/bird/app/services/brain_client.rb:147-157`).
- **Adherence**: 🟢

### `ce:TeamAuthor`
- **Adherence**: ⚪ — no team-level use case yet. Plumbing is now generic (any `author_type` string flows through), so adoption is a vocabulary choice, not a code change.

---

### `ce:prefLabel`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:117-121`
- **Implementation**: `notes.title` (NOT NULL TEXT). Required on the wire (`NoteInput.Title`).
- **Adherence**: 🟢

### `ce:altLabel`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:123-128`
- **Implementation**: `notes.aliases` (TEXT[] with GIN index per `00008_notes_indexes.sql`).
- **Adherence**: 🟢

### `ce:id`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:134-138`
- **Implementation**: `notes.id` UUID PK.
- **Adherence**: 🟢

### `ce:locator`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:140-144`
- **Implementation**: convention only — `notes.frontmatter.path` set by `sauce-uhvo` extraction. Not a typed column.
- **Adherence**: 🟡 — works for the demo; no schema-level guarantee, no validation, no normalization across substrates (file-backed vs DB-backed). Consider promoting to a typed column when a second substrate appears.

### `ce:about`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:150-154`
- **Implementation**: none. The `edges` table is hardcoded to `rel_type='ce:references'` and cannot represent `ce:about` without a code change.
- **Adherence**: ⚪
- **Plan**: file a bead when Fact validation is scoped (likely Phase 1).

### `ce:references`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:156-161`
- **Schema**: `ship/brain/migrations/00004_edges.sql`
- **API**: `Edge` struct (`ship/brain/internal/api/notes.go:85-92`); `POST /v1/notes/{id}/links`, `GET /v1/notes/{id}/references`
- **Adherence**: 🟡 — single-relation table; rel_type column is "open at schema, closed at code" (every read filters `WHERE rel_type='ce:references'`); no automated wikilink resolution; no backlinks or delete; outbound capped at 500 with no truncation signal.
- **Open beads**: `sauce-i6bj` (surface cleanup), `sauce-oue` (wikilink resolver — referenced in `sauce-uhvo`)

### `ce:sourcedFrom`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:167-172`
- **Implementation**: convention — `frontmatter.sourcedFrom = <Bird SourceDocument.id>` set by `sauce-uhvo`. No Brain edge, no `note_sources` join.
- **Adherence**: 🟡 — intentional Scope 0 shortcut. Cost: cannot query "what notes came from Source X?" via the graph; have to scan JSONB. Cannot follow the relation cross-tenant or cross-project the way edges enforce it.
- **Open beads**: `sauce-0nem` (close the gap with `note_sources` table + inline publish)

### `ce:ingestedBy`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:174-179`
- **Implementation**: `notes.author_type` + `notes.author_id` (`00003_notes.sql:11-13`); fully wired in `ship/brain/internal/api/notes.go` (HTTP create + validation), `ship/brain/internal/api/mcp_admin.go:72-145` (MCP `add_note` parity), `ship/brain/internal/db/notes.go:154-179` (INSERT with COALESCE/NULLIF defaults), and Bird `BrainClient.create_note`.
- **Adherence**: 🟢 — provenance preserved at the entry point on both transports. Validation parity covered by Brain tests `mcp_admin_validation_test.go` and `notes_author_test.go`.
- **Open beads**: none.

### `ce:sourceOwner`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:181-185`
- **Implementation**: none. `sources` table has no owner column.
- **Adherence**: ⚪ — explicitly out-of-scope on `sauce-0nem`; revisit at Phase 1.

### `ce:rationale`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:187-191`
- **Implementation**: none. Could be carried in `frontmatter` but no convention has been established.
- **Adherence**: ⚪

### `ce:ingestedAt`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:197-202`
- **Implementation**: `notes.created_at` (TIMESTAMPTZ NOT NULL DEFAULT now()).
- **Adherence**: 🟢

### `ce:updatedAt`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:204-209`
- **Implementation**: `notes.updated_at`.
- **Adherence**: 🟢

### `ce:lastRetrievedAt`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:211-215`
- **Implementation**: none. Couples to `ce:Action` re-fetch path.
- **Adherence**: ⚪

### `ce:validFrom`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:217-221`
- **Implementation**: none. World-time tracking deferred.
- **Adherence**: ⚪

### `ce:validUntil`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:223-227`
- **Implementation**: none.
- **Adherence**: ⚪

### `ce:deprecatedAt`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:229-233`
- **Implementation**: none. No soft-delete; hard delete would break supersession/audit chains by design — but supersession isn't implemented either.
- **Adherence**: ⚪

### `ce:supersededBy`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:239-243`
- **Implementation**: none. `edges` table can't represent it (hardcoded rel_type).
- **Adherence**: ⚪

### `ce:supersedes`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:245-250` (inverse of `ce:supersededBy`)
- **Implementation**: none.
- **Adherence**: ⚪

### `ce:retrievableVia`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:256-260` (Fact|Source → Action)
- **Implementation**: none.
- **Adherence**: ⚪

### `ce:actionKind`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:262-266`
- **Implementation**: none.
- **Adherence**: ⚪

### `ce:actionTarget`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:268-272`
- **Implementation**: none.
- **Adherence**: ⚪

### `ce:actionInputSchema`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:274-278`
- **Implementation**: none.
- **Adherence**: ⚪

### `ce:actionOutputSchema`
- **Ontology**: `ce-ontology-minimal-v0.1.ttl:280-284`
- **Implementation**: none.
- **Adherence**: ⚪

---

## Audit cadence

Three forcing functions keep this tracker honest:

1. **On-PR updates** — bump the relevant rows in any PR that touches the
   ontology .ttl, Brain migrations, the Brain notes/edges/sources API, or
   the Bird-side surfaces that mint ontology objects. Reminder lives in
   `/CLAUDE.md`.
2. **Phase-boundary audits** — file a fresh audit bead at each scope or
   phase close (Scope 0 → 1, Phase 1 close, etc.). Audit re-walks every
   row, re-verifies citations, downgrades stale 🟡, promotes landed 🔴
   fixes, and records a row in **Audit history** below. Not a recurring
   bead — scope shifts as the ontology grows.
3. **PR template checkbox** — out of scope for this doc; tracked
   separately if pursued.

## Audit history

| Date | Reviewer | Phase | Highlights |
|---|---|---|---|
| 2026-04-27 | connor-savage | Scope 0 | First pass. Identified `ce:ingestedBy` as 🔴 (sauce-pvqv); `ce:Source` and `ce:sourcedFrom` as 🟡 with intentional divergence (sauce-0nem); 17 ⚪ entries deferred to Phase 1+ (Action, Fact temporal/supersession). |
| 2026-04-28 | connor-savage | Scope 0 | sauce-ngk9 wired the folder-upload UI: `ce:Source` rows now minted by `SourceDocumentsController#create` instead of seeds. Adherence unchanged (still 🟡). |
| 2026-04-29 | connor-savage | Scope 0 close (sauce-7xng) | **4 rows 🔴 → 🟢** (`ce:Author`, `ce:HumanAuthor`, `ce:AgentAuthor`, `ce:ingestedBy`) following sauce-pvqv landing PR #75 — author fields now flow end-to-end through HTTP create, MCP `add_note`, and Bird extraction. **`ce:Note` 🟡 → 🟢**: only outstanding gap was author provenance, now closed. SHACL `ce:NoteShape` row updated to reflect that `ce:ingestedBy` minCount is satisfied by NOT NULL + default. No 🟡 rows downgraded. ⚪ rows for `ce:Action`, Fact temporal/supersession, and `ce:rationale` remain Phase 1+ deferrals. No new beads filed. |
