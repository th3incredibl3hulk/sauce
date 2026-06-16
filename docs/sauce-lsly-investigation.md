# sauce-lsly Investigation Memo — Phase 1 Inventory

**Branch**: `fix/project-create-flow`
**Investigator**: Phase 1 (Sonnet 4.6 / Investigator agent)
**Date**: 2026-05-17
**Status**: READ-ONLY inventory; no code changes made

---

## 1. Bird `authorize!` Sites That Read `tenant_id` from a Brain Response

Five Bird controller sites call `authorize!` with an instance-level `tenant_id:` drawn
from a Brain response. All five are confirmed; none additional were found.

| File:line | Controller action | Brain resource |
|---|---|---|
| `ship/bird/app/controllers/projects_controller.rb:68` | `ProjectsController#show` | `GET /v1/projects/:id` |
| `ship/bird/app/controllers/projects/mcp_servers_controller.rb:34` | `McpServersController#show` | `GET /v1/projects/:pid/mcp-servers` (list, then find) |
| `ship/bird/app/controllers/projects/mcp_servers_controller.rb:85` | `McpServersController#update` | `GET /v1/projects/:pid/mcp-servers` (pre-fetch) |
| `ship/bird/app/controllers/projects/mcp_logs_controller.rb:39` | `McpLogsController#show` | `GET /v1/projects/:pid/mcp-logs/:log_id` |
| `ship/bird/app/controllers/source_documents_controller.rb:48` | `SourceDocumentsController#create` | `GET /v1/projects/:project_id` |

**Note on plan line numbers**: The plan cited `projects_controller.rb:67`; the actual line
is 68 (the `authorize!` with `@project["tenant_id"]`). Line 67 is `@project = brain_client.get_project(params[:id])`.
The stub-rip in Phase 3a should still catch it cleanly.

The `ApplicationPolicy#ensure_tenant_match` pre-check at
`ship/bird/app/policies/application_policy.rb:14-20` denies any
`BrainResource` instance whose `tenant_id` is blank or mismatched against
`account.tenant_id`. That is the precise denial gate that produces the 404 on click-through.

---

## 2. Brain Unexported-`tenantID` Patterns

### Confirmed: 2 resources with unexported `tenantID uuid.UUID`

**Project** — `ship/brain/internal/api/projects.go:33-40`

```go
type Project struct {
    ID          uuid.UUID `json:"id"`
    tenantID    uuid.UUID //nolint:unused // used via TenantID() accessor and NewProjectRow constructor
    Name        string    `json:"name"`
    Description string    `json:"description"`
    CreatedAt   time.Time `json:"created_at"`
    UpdatedAt   time.Time `json:"updated_at"`
}
```

Accessor: `func (p Project) TenantID() uuid.UUID` at line 44.
Constructor: `NewProjectRow(id, tenantID uuid.UUID, ...)` at line 49.

**Note** — `ship/brain/internal/api/notes.go:52-55`

```go
type Note struct {
    ID          uuid.UUID      `json:"id"`
    tenantID    uuid.UUID      //nolint:unused // accessed via TenantID()
    ProjectID   uuid.UUID      `json:"project_id"`
    ...
}
```

Accessor: `func (n Note) TenantID() uuid.UUID` at line 76.
Constructor: `NewNoteRow(...)` at line ~80 (not directly relevant to Bird wire contract since
Bird reads notes but does not call `authorize!` with `note["tenant_id"]` — see Section 6 divergence note).

### NOT present: McpServer, McpLog

**McpServer** — `MCPServerEntry` (line 25-30) and `MCPServerDetail` (line 44-49) in
`ship/brain/internal/api/mcp_servers.go` have NO `tenantID` field (exported or unexported).
Their fields are `server_id`, `active`, `description`, `updated_at`. There is no `tenant_id`
in either struct.

**McpLog** — `MCPCallLogEntry` (lines 58-69) and `MCPCallLogDetail` (lines 74-78) in
`ship/brain/internal/api/mcp_logs.go` have NO `tenantID` field. Fields are `id`, `project_id`,
`server_id`, `tool_name`, `principal`, `duration_ms`, `input`, `output_size`, `has_error`,
`created_at`. The struct response returned by `getMCPLog` and `listMCPLogs` never includes
`tenant_id` on the wire — and never did; there was never an unexported field to export.

**This is a material divergence from the plan.** The plan states: "same pattern repeats across
4 Brain resources (Project, Note, McpServer, McpLog)" and schedules 4 TDD chains in Phase 3b.
Only **Project** and **Note** have the unexported-`tenantID` struct pattern. McpServer and
McpLog have NEVER emitted `tenant_id` on the wire and have no such field in their response
structs.

---

## 3. Bird Test-Stub Injection Sites

`ship/bird/spec/support/brain_stub.rb` contains **four** `enrich_*_fixture` helpers that inject
`tenant_id` as a default. Actual line ranges (verified against current file):

| Helper | Lines | Resource |
|---|---|---|
| `enrich_project_fixture` | 51-58 | Project |
| `enrich_note_fixture` | 244-254 | Note |
| `enrich_mcp_log_fixture` | 397-403 | McpLog |
| `enrich_mcp_server_fixture` | 461-467 | McpServer |

The plan cited lines 51-58, 210-221, 362-370, 425-434. The project fixture lines match (51-58).
The other three helpers have shifted significantly from those predicted line numbers. The current
line numbers above are correct.

**Other helpers in `spec/support/` and `spec/factories/` constructing Brain payloads**:

- `spec/support/auth_helpers.rb:29,58` — `Account.find_or_create_by!(tenant_id:)` — these are
  Bird AR model records, not Brain payload fixtures. No rip needed.
- `spec/support/account_helpers.rb:22` — same as above.
- `spec/support/rls_tenant_guc.rb` — GUC management for PG RLS. Not Brain payload injection.
- `spec/factories/source_documents.rb` — Bird AR factory with `tenant_id` column. Not Brain payload.
- `spec/factories/invites.rb` — Bird AR factory. Not Brain payload.

**Verdict**: Only the four `enrich_*_fixture` helpers in `brain_stub.rb` inject `tenant_id` into
fabricated Brain payloads. No other file in `spec/support/` or `spec/factories/` constructs Brain
HTTP response payloads with `tenant_id`.

---

## 4. Spec Name-Collision Audit

### Bird request specs (`spec/requests/projects_spec.rb`)

Literal project names used:

- `"Demo"` — via `let(:project_name) { "Demo" }` at line 129; used in POST create success tests.
- `"My Test Project"` — line 219; hardcoded POST body in a single test asserting the name is
  preserved in the re-rendered form on validation error.
- `"X"` — lines 249, 254, 269, 274, 279; minimal name in validation-error tests where Brain is
  stubbed to return an error (no conflict risk since Brain is WebMock-stubbed throughout).

### Bird system specs (`spec/system/projects_spec.rb`)

Literal names:

- `"Demo project"` — lines 43, 63, 70, 139, 149, 155; used across two separate `it` blocks,
  both under the same `let(:finch_project_uuid)`. Each `it` block runs independently with its
  own WebMock stubs — no shared DB write, so no unique-index collision between them.
- `"Fixed Name"` — lines 189, 191, 199, 204; one `it` block only.
- `"Initial Bad Name"` — line 172; one `it` block; Brain stubbed to return validation error, no
  Brain create succeeds with this name.

### Brain Go tests (`ship/brain/internal/api/projects_test.go`)

Literal names used in handler tests: `"alpha"`, `"new-proj"`, `"got-me"`, `"hello"`,
`"New Name"`, `"unchanged-name"`, `"After Name"`, `"hostile update"`, `"trigger error"`,
`"x"`, `"should not apply"`. All tests use `fakeProjectStore` (in-memory, per-test),
not a shared DB — no unique-index collision possible.

### Collision Risk Assessment

The Bird request and system specs use WebMock to stub Brain responses — they never write to
a real Brain DB, so the unique index on `(tenant_id, lower(name))` being added in Phase 3c
cannot cause collisions in those specs.

The Brain Go tests use `fakeProjectStore` (in-memory). No DB involved. No collision risk.

**There are no specs that write literal project names against a shared real database**, so
Phase 3c's unique index does not require fixture randomization in any existing spec.

The Phase 3c TDD chain will need new Brain Go handler tests for the duplicate-name 409 path.
Those tests will use the fake store and need an `ErrProjectNameTaken` sentinel — they are net-new,
not modifications to existing specs.

---

## 5. Modal Mechanism — Static Analysis Prediction

### Current code

`NewProjectDialogComponent` at `ship/bird/app/views/new_project_dialog_component.rb:52` wraps
the form in:

```ruby
form(action: projects_path, method: "post", data: { action: "submit->dialog#submit" })
```

No `turbo-frame` wrapper, no `data-turbo-frame` attribute. The component comment at line 14-16
explicitly states: "The form posts via default Turbo Drive (no turbo-frame wrapper, no
`data-turbo-frame=_top`) so a 422 response simply re-renders the full ProjectsIndexView and a
302 redirect navigates as usual."

`dialog_controller.js` (the Stimulus controller) responds to `submit` by disabling the submit
button and setting `aria-busy`. It has no `turbo:submit-end` listener and no handler for a
successful redirect.

`ProjectsController#create` at `ship/bird/app/controllers/projects_controller.rb:48` currently
issues:

```ruby
redirect_to project_path(created["id"]), notice: "Project created successfully."
```

No `status:` keyword — Rails defaults to `302 Found` on `redirect_to` for POST responses.

`ProjectsController#destroy` at line 198 uses `status: :see_other` (303), which is the correct
status for POST → redirect under Turbo Drive. The 302 on `#create` is the direct cause of
symptom (a): Turbo Drive does not dismiss the dialog (it stays open) because a 302 response to
a POST triggers Turbo's form submission handling differently than a 303 — specifically, Turbo
Drive resubmits the POST on the 302 redirect in some browser/Turbo version combinations, or
fails to perform a clean GET navigation that would close the dialog.

### Primary hypothesis: `status: :see_other` is sufficient

Adding `status: :see_other` to the `redirect_to` at `projects_controller.rb:48` (matching the
destroy pattern already in place at line 198) aligns with Turbo Drive's expected POST → GET
redirect contract. The `dialog_controller.js` `open()` method only fires on the `+ New Project`
button click; the Stimulus `submit` handler only disables the button — neither has logic to keep
the dialog open after a redirect. Therefore, when Turbo Drive follows the 303 cleanly, the
full-page navigation replaces the document and the dialog element ceases to exist in the DOM,
which is the correct dismiss behavior.

### Fallback hypothesis: Stimulus `turbo:submit-end` listener

If a 303 alone does not dismiss the dialog — possible if the dialog is inside a `<turbo-frame>`
that is NOT updating on the redirect (the component has no frame, so this is unlikely) — a
`turbo:submit-end` listener in `dialog_controller.js` calling `this.close()` when
`event.detail.success === true` would force dismissal. This fallback is appropriate only if
runtime testing shows the 303 is insufficient.

**Prediction**: The 303 alone will be sufficient. The component is explicit that it uses plain
Turbo Drive with no frame, and the destroy action (same controller) already uses 303 without
a Stimulus listener and correctly navigates away. The create action should behave identically.

**Alarm**: none — both hypotheses have clear implementation paths and neither conflicts with the
codebase structure.

---

## 6. Source-Document Brain Handler — Yes or No?

**No.** Brain ships no source-document handler.

- `ship/brain/internal/api/` contains no file matching `source` (ls output confirmed).
- `ship/bird/app/models/source_document.rb` is a pure Bird ActiveRecord model with `tenant_id`
  as a direct column (line 65: `validates :tenant_id, presence: true`). No Brain calls. No
  `BrainClient` dependency anywhere in the model.
- `SourceDocumentsController#create` (line 48) does call `authorize!` with `project["tenant_id"]`
  where `project` is a Brain response — but it is the **Project** Brain resource (not a
  SourceDocument Brain resource) being fetched to verify project ownership before accepting the
  file upload.

Therefore: `source_documents_controller.rb:48` is a site that needs the Project Brain struct to
export `tenant_id` (same fix as `projects_controller.rb:68`), but there is no separate
"SourceDocument Brain handler" to add to Phase 3b. Component A+A' is **4 chains** if counting by
Brain struct (Project, Note, McpServer, McpLog) — but see the critical divergence below.

---

## 7. Other Surprises

### CRITICAL: McpServer and McpLog structs have no `tenantID` field — ever

The plan's diagnosis ("same unexported-`tenantID` pattern across 4 resources") is partially
incorrect. `MCPServerEntry`, `MCPServerDetail`, `MCPCallLogEntry`, and `MCPCallLogDetail` have
never had a `tenant_id` field, exported or unexported. Their response shapes never emit it.

The Bird stubs `enrich_mcp_server_fixture` and `enrich_mcp_log_fixture` inject `tenant_id` into
the stub response, but this `tenant_id` comes **only from the stub** — it does not exist in any
actual Brain struct. When Bird reads `server["tenant_id"]` (line 34, 85 of
`mcp_servers_controller.rb`) or `log["tenant_id"]` (line 39 of `mcp_logs_controller.rb`), it
is reading a field that Brain never emits in production.

Consequence: Phase 3b is NOT "export the unexported field" for McpServer and McpLog — it is
"**add a new `TenantID` field**" to these structs, including schema implications:
- The `mcp_servers` DB table must have or be migrated to have a `tenant_id` column (or the
  value must be derived via JOIN through the projects table).
- The `mcp_call_log` DB table similarly.

This is potentially more work than the plan anticipated for those two resources. The plan treats
all 4 resources symmetrically, but the McpServer/McpLog fix is additive rather than a simple
rename. Phase 1.5 should flag this to Connor before dispatching Phase 3b.

### Confirmed: Brain Go tests assert ABSENCE of `tenant_id` — will break in Phase 3b

`ship/brain/internal/api/projects_test.go` has 4 assertions that `tenant_id` must NOT appear
in the response:

- Line 261-263: `TestProjects_List` — `t.Error("response leaked tenant_id field")`
- Line 307-308: `TestProjects_Create_Success` — same
- Line 401-402: `TestProjects_Get_*` — same
- Line 905-906: `TestProjects_Update_*` — same

There is also a test at line 631-635 asserting that `tenant_id` in a **request body** is
rejected (correct input validation behavior — keep). All 4 response-leak assertions will become
false failures after Phase 3b exports `TenantID`. They must be inverted to assert PRESENCE
before Phase 3b goes GREEN.

No equivalent `tenant_id` response-assertion tests exist in `mcp_servers_test.go` or
`mcp_logs_test.go` (confirmed — 0 matches for `tenant_id` in both test files).

### Confirmed: `pgUniqueViolation = "23505"` is in `ship/brain/internal/db/notes.go:35-36`

Exactly where the plan said. The pattern is available to replicate in a new
`ship/brain/internal/db/projects.go` or inline in the store.

### Confirmed: 409 Conflict precedent is in `ship/brain/internal/api/notes.go:889`

Line 889 (not 817 as the plan states — the plan's line reference was slightly off):
```go
RespondError(w, http.StatusConflict, "edge already exists", "conflict")
```
This is the edge-already-exists path in `linkNotes`. The 409 + `"conflict"` code shape is
established. Phase 3c should match it exactly.

### Note struct has unexported `tenantID` but Bird does not currently `authorize!` with it

The Note struct at `ship/brain/internal/api/notes.go:54` has the same unexported `tenantID`
pattern as Project. However, the Bird note controllers (e.g., the notes-within-project show/edit
flow) do NOT call `authorize!` with `note["tenant_id"]`. They rely on the project-level
authorize that guards the parent project's `show` action. Exporting `tenantID` on Note would
make the field available on the wire but Bird currently has no `authorize!` site that consumes
it. Phase 3b should still export it (defense-in-depth for future use and to match the plan's
resolution), but note that there will be no corresponding Bird `authorize!` failure to expose
in the 3a stub-rip — the Note enrich stub site is injecting a field that Bird never reads
for authorization. This means the 3a.5 red-suite check may show zero failures from the Note
resource, which is expected and not a coverage gap.

### `BrainClient::Conflict` is already defined at `ship/bird/app/services/brain_client.rb:41`

The plan correctly identifies this. No new exception class needed for Phase 3d.

---

## GO / NO-GO for Phase 3 Dispatch

**NO-GO — two material divergences require plan revision before dispatch.**

### Divergence 1 (BLOCKING): McpServer and McpLog struct pattern is additive, not a rename

The plan treats all 4 Brain resources symmetrically: "rename `tenantID` → `TenantID`". This is
correct only for Project and Note. McpServer (`MCPServerEntry`/`MCPServerDetail`) and McpLog
(`MCPCallLogEntry`/`MCPCallLogDetail`) have **no `tenantID` field at all**. Exporting
`tenant_id` for these two resources requires adding a new struct field AND confirming that the
backing DB tables and store queries return the tenant (either as a direct column or via JOIN).

Before dispatching Phase 3b chains for McpServer and McpLog, Connor should answer:
- Do `mcp_servers` and `mcp_call_log` tables have a `tenant_id` column, or is tenant derived
  through a JOIN to `projects`?
- Should the fix for McpServer/McpLog be deferred to a follow-up bead rather than included in
  this PR (since the exposure pattern is different and may require a migration)?

### Divergence 2 (NON-BLOCKING, verify before 3a.5): Note resource produces no Bird `authorize!` failures on stub-rip

The Note enrich stub injects `tenant_id` but Bird does not read `note["tenant_id"]` in any
`authorize!` call. Removing the `enrich_note_fixture` injection will not expose a failing
Bird spec. The 3a.5 eng-reviewer gate should expect zero Note-specific failures and not treat
this as missing coverage.

### What is GO

- Project resource diagnosis: confirmed. `projects.go:35` unexported field → rename is the fix.
- 5 Bird `authorize!` sites: confirmed and verified.
- Stub-rip targets: confirmed (4 helpers, correct line ranges documented).
- 409 precedent: confirmed (`notes.go:889`, code `"conflict"`).
- `pgUniqueViolation` precedent: confirmed (`db/notes.go:35-36`).
- Brain Go test breakage: confirmed (4 assertions to invert in `projects_test.go`).
- Modal mechanism: 303 is the correct and sufficient fix; no Stimulus listener needed.
- Source documents: Bird AR model only; no Brain handler; stays at 4+1 (4 stub rips, 5 authorize sites).
- No spec name-collision risk from the unique index.
