# sauce-lsly Design Memo

**Status**: locked 2026-05-17.
**Owner**: connor-savage.
**Branch**: `fix/project-create-flow` (worktree `worktrees/project-create-fix`).
**PR target**: `feature/tenant-management` (NOT `main`).
**Closes on merge**: sauce-lsly.

This memo records the locked design picks before implementation. It is the contract between the dispatch plan and the implementing agents. See also `a-is-good-with-hazy-thimble.md` (the dispatch plan) and the upcoming `sauce-lsly-investigation.md` (Phase 1 inventory).

## Problem

Manual QA of `feature/tenant-management` found three symptoms in Bird's `/projects` create flow:

- **(a)** Modal stays open on successful create.
- **(b)** Duplicate names allowed at the same tenant scope.
- **(c)** Click-through to a freshly-created project returns 404.

Root cause (c): Brain's `Project` JSON response omits `tenant_id` because the field is unexported in `ship/brain/internal/api/projects.go:31-42` (a deliberate "opaque handle" choice with multi-line comment, accessor, and constructor). Bird's `application_policy.rb:19-20` `ensure_tenant_match` denies on `nil`, and `cross_tenant_failure?` in `ApplicationController` renders 404 to prevent enumeration.

The same unexported-`tenantID` pattern repeats across at least 4 Brain resources (Project, Note, McpServer, McpLog) and breaks at least 5 Bird `authorize!` sites in production. Bird's test stubs inject `tenant_id` into all four resource fixtures, masking the production-only failure in CI.

## Decisions

### D1 — Resolution A: export `tenant_id` on Brain wire shape; keep `ensure_tenant_match`

Reverses the "opaque handle" pattern. Architecture review weighed three options:

- **A** — Brain exposes `tenant_id` in the JSON; Bird's instance-level `ensure_tenant_match` continues to compare against `account.tenant_id`.
- **B** — Bird drops the instance-level pre-check on `show` and trusts Brain's tenant-scoped 404 (matches the destroy posture in `projects_controller.rb:191-205` per ADR-005).
- **C** — Bird stamps `current_account.tenant_id` into `BrainResource::Project`. Tautological; rejected immediately.

Picked **A only** (not A+B). The pre-check catches three failure modes Brain's 404 does not:

1. **Bird-side stale `current_tenant_id`** — a future bug in account/session resolution that yields the wrong tenant on the request. Brain happily returns the right-tenant data for the wrong user; the pre-check compares against `account.tenant_id` (a different source of truth) and denies.
2. **Missed-JOIN in a future Brain handler** — ADR-005 trust contract assumes every store method joins through `tenant_id`. A regression in one Brain method would leak cross-tenant data; Bird's pre-check would still deny because the record's `tenant_id` would not match the account's.
3. **UUID case-folding drift** — Bird already normalizes (`application_policy.rb:17-21`). If anything mints a mixed-case UUID, Brain may silently miss; Bird's normalized comparison still denies.

Cost of keeping `ensure_tenant_match`: one field comparison per action. The architect's "tautological" framing assumes Brain and Bird share no defects; defense-in-depth exists for exactly that case.

**Implication**: every Brain resource whose Bird controllers call `authorize!` on an instance with `tenant_id:` from a Brain response must expose `tenant_id` on its wire shape. From Phase 1 inventory: 4 resources (Project, Note, McpServer, McpLog). Source-document is a Bird AR model only (not a Brain resource) per investigator confirmation.

**Revised 2026-05-17 (post-Phase 1 inventory)**: only Project and Note have an unexported `tenantID` field today. McpServer (`MCPServerEntry`/`MCPServerDetail`) and McpLog (`MCPCallLogEntry`/`MCPCallLogDetail`) **never had a `tenant_id` field** — Brain has always omitted it from the wire for those resources. Bird's stubs inject `tenant_id` for all four resources from thin air, masking the prod bug on `mcp_servers_controller.rb:34,85` and `mcp_logs_controller.rb:39`.

**Fix shape per resource**:
- **Project**: rename `tenantID` → `TenantID` with `json:"tenant_id"`; delete the multi-line opaque-handle comment + `TenantID()` accessor + `NewProjectRow` constructor.
- **Note**: same rename + delete pattern. (Bird does not currently `authorize!` with `note["tenant_id"]` — exporting is for consistency and forward-defense; the 3a.5 gate should expect zero Note-specific Bird failures from stub-rip.)
- **McpServer**: add new `TenantID uuid.UUID json:"tenant_id"` field to both `MCPServerEntry` and `MCPServerDetail`. Extend SELECT lists in `ship/brain/internal/db/mcp_servers.go` to pull `p.tenant_id` from the existing JOIN through `projects`. JOIN-based (not handler-stamp) preserves defense-in-depth per D1 rationale.
- **McpLog**: same shape as McpServer. Extend SELECTs in `ship/brain/internal/db/mcp_logs.go` (queries already JOIN `projects`).

Per-resource TDD chains in Phase 3b adjust accordingly: Project/Note are ~1-line struct changes; McpServer/McpLog are ~5-10 lines spanning struct + store + tests.

**Phase 1.5 eng-reviewer addenda (per chain spec)**:

- **McpServer chain** must include: synthesised-default entries in `ListMCPServers` (`ship/brain/internal/db/mcp_servers.go:86-92`, the no-DB-row LEFT JOIN branch) must stamp the input `tenantID` so the field is non-zero on unconfigured servers. RED-phase test must assert `TenantID` non-zero on the synthesised-default branch — without this, Bird's `ensure_tenant_match` would deny show/update on a never-configured server, which is the only way to reach the configure UI.
- **McpServer chain** must populate `MCPServerDetail.TenantID` from the input `tenantID` parameter of `UpdateMCPServer` after Scan — do NOT extend the SQL `RETURNING` clause (would add a join-to-self for a value already in scope).
- **McpLog chain** must add `TenantID uuid.UUID `json:"tenant_id"`` to `MCPCallLogEntry` only; `MCPCallLogDetail` inherits via embedding (`mcp_logs.go:75`). Duplicating the field on Detail risks Go's ambiguous-selector trap.

### D2 — 409 Conflict for duplicate names, code `"conflict"`, reuse `BrainClient::Conflict`

Precedent: `ship/brain/internal/api/notes.go:817` already emits `http.StatusConflict` with `code: "conflict"` for edge-already-exists. Bird already maps it to `BrainClient::Conflict` at `ship/bird/app/services/brain_client.rb:41`. **Do NOT introduce a new exception class.** The Bird controller adds a `rescue BrainClient::Conflict` branch in `projects_controller.rb#create` above the existing `ValidationError` rescue and calls the existing `render_index_with_dialog_error` helper (lines 265-276) with a name-specific message.

Rejected: 422 — Brain emits 400 for validation, not 422; forcing 422 into a 400-only handler convention would be inconsistent.

### D3 — Migration: pre-flight + CONCURRENTLY unique index

Two new goose migrations:

1. **Pre-flight** (`ship/brain/migrations/0000N_projects_unique_name_preflight.sql`): runs a `SELECT lower(name), tenant_id, count(*) FROM projects GROUP BY 1,2 HAVING count(*) > 1` and `RAISE EXCEPTION` listing the offending `(tenant_id, lower(name))` pairs. Halts the migration chain. Operator runs the documented remediation SQL (`UPDATE projects SET name = name || ' (' || id || ')' WHERE id IN (...)`) and retries.
2. **Constraint** (`ship/brain/migrations/0000N+1_projects_unique_name.sql`): `-- +goose NO TRANSACTION` followed by `CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS projects_tenant_id_lower_name_uidx ON projects (tenant_id, lower(name))`. Down drops the index.

Why this shape:
- `CREATE UNIQUE INDEX` (sans `CONCURRENTLY`) takes ACCESS EXCLUSIVE and blocks reads; unacceptable on customer-VPC Brain.
- `CONCURRENTLY` cannot run inside a goose transaction; `-- +goose NO TRANSACTION` is required.
- `CONCURRENTLY` against pre-existing dupes fails with an `INVALID` index marker; the recovery is messier than a clean `RAISE EXCEPTION` from a pre-flight migration.
- Documented remediation snippet goes in `ship/brain/migrations/README.md` (create if absent) and is referenced by the pre-flight migration's exception message.

Two-phase warn-only-then-unique rollout: explicitly rejected as over-engineering for a phase-0 product with few tenants.

### D4 — Modal dismiss: `redirect_to ..., status: :see_other`

Primary fix: change `ship/bird/app/controllers/projects_controller.rb:47` to `redirect_to project_path(created["id"]), notice: "Project created successfully.", status: :see_other`. Matches the existing `:see_other` posture on destroy (line 197), which is the established pattern for POST→redirect-to-GET under Turbo Drive 8+.

Fallback (only if Phase 1 mechanism analysis or Connor's manual repro shows 303 alone insufficient): add a Stimulus `turbo:submit-end` close-on-success listener in `ship/bird/app/javascript/controllers/dialog_controller.js`.

System spec asserts the dialog is gone from the DOM after a successful create and a flash notice is visible on the show page.

### D5 — A+A' merge strategy: 4 parallel per-resource TDD chains

One Sonnet 4.6 TDD chain per Brain struct: Project, Note, McpServer, McpLog. Each chain ships its own commit (~10 LOC + tests).

Why per-resource (vs one mega-chain):
- Each chain is small and independently reviewable.
- One bad design wedge doesn't propagate to all four.
- Parallel dispatch makes wallclock comparable.

### D6 — Test fixtures first

Phase 3a rips `tenant_id` injection from all four enrich helpers in `ship/bird/spec/support/brain_stub.rb` BEFORE any handler change. The suite goes red intentionally — this exposes which controllers depend on fixture lies. Confirms blast radius before fixing.

Phase 3a.5 (eng-reviewer gate) confirms the red-suite shape matches the assumed surface area from Phase 1 inventory.

## Out of scope (follow-up beads)

The following are filed as separate beads to keep this PR focused:

- **ADR** capturing the opaque-handle reversal — document the rationale, cite the existing `project_id` asymmetry (exported on `notes.go:53` but `tenant_id` was not), and explicitly retire the four unexported `tenantID` fields. Without this, the next refactor pass will revive the pattern.
- **`bird.projects.create.conflict` metric counter** — bump on `BrainClient::Conflict` rescue so we can see customer dup-name pressure. Wires through `BrainClient::Telemetry` (which already exists).

## Ontology adherence

This PR touches the Brain notes API surface (Note struct exports `tenant_id`). Per `ship/docs/ontology-adherence.md` instructions, the adherence doc's "Last reviewed" date will be bumped and the relevant rows updated as part of Phase 3b.

## Verification gates

- Phase 1.5 — eng-reviewer confirms inventory matches assumed scope.
- Phase 3a.5 — eng-reviewer confirms red-suite shape matches inventory.
- Phase 3.5 — eng-reviewer confirms all components integrate before designer review.
- Phase 4.5 — Connor manual QA at `localhost:3031` before PR opens.
- Phase 5.5 — eng-reviewer final GO/NO-GO with critic findings addressed.

## Critical files

| File | Role in this PR |
|------|-----------------|
| `ship/brain/internal/api/projects.go` | Project struct + handlers; D1 primary change + D2 conflict path |
| `ship/brain/internal/api/notes.go` | Note struct (D1); existing 409 precedent at line 817 |
| `ship/brain/internal/api/mcp_servers.go` | McpServer struct (D1) |
| `ship/brain/internal/api/mcp_admin.go` | McpLog struct (D1) |
| `ship/brain/internal/db/notes.go:35` | `pgUniqueViolation` `23505` precedent (D2) |
| `ship/brain/migrations/0000N_*.sql` | New pre-flight + constraint migrations (D3) |
| `ship/bird/app/controllers/projects_controller.rb` | Lines 47 (D4), 67 (broken authorize), 265-276 (Conflict rescue target) |
| `ship/bird/app/policies/application_policy.rb` | The pre-check we are keeping (D1 rationale) |
| `ship/bird/app/services/brain_client.rb:41` | Existing `BrainClient::Conflict` to reuse (D2) |
| `ship/bird/spec/support/brain_stub.rb` | Stub injection sites to rip (D6) |
| `ship/bird/app/javascript/controllers/dialog_controller.js` | Fallback target for D4 if 303 insufficient |
| `ship/bird/Makefile:69-71` | Already refactored (first commit of branch) |

## Reviewers / context

- Architect review: leaned A+B; dissented from below.
- Eng-reviewer: recommended A only; carried this design.
- Connor: final approval — A only.
