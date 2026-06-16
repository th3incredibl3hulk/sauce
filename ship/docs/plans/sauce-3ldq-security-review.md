# Security Review — sauce-3ldq: Bird action_policy baseline

**Reviewer:** security-reviewer
**Branch:** `feature/sauce-3ldq-action-policy`
**Worktree:** `/Users/connor.savage/collibra/sauce-3ldq`
**Date:** 2026-05-12

---

## Summary

The authorization layer is architecturally sound. The tenant-isolation contract (cross-tenant → 404, role-denied → 403) is implemented correctly and holds under all tested adversarial inputs. The main risks are a production dead-zone for `verify_authorized` and two specific coverage gaps that leave a mutation in `cross_tenant_failure?` uncaught.

---

## CRITICAL — Must Fix Before PR

None.

---

## HIGH — Should Fix Before PR

### H-1: `verify_authorized` is silently disabled in production

**File:** `ship/bird/app/controllers/application_controller.rb:24`

```ruby
verify_authorized unless: -> { Rails.env.production? || controller_path == "anonymous" }
```

`verify_authorized` is the safety net that catches a controller action that forgot to call `authorize!`. Disabling it globally in production means any future action introduced without an `authorize!` call will silently proceed in production, with only PG RLS as the backstop. The code comment justifies this as "don't 500 users for a developer bug," but the consequence is that the authorization layer provides zero defense against a developer accidentally omitting `authorize!` in a production deploy.

**Exploit path:** A developer adds a new action, runs tests (all pass because `verify_authorized` fires and they see the error), then ships. In production, `verify_authorized` is off and the missing `authorize!` means the action runs with no policy check — just RLS.

**Risk assessment:** This is defense-in-depth loss, not a current bypass (RLS still protects data), but it contradicts the stated goal of "action_policy as defense-in-depth over PG RLS." If action_policy is disabled in production, it provides no production defense.

**Fix:** Replace the production exemption with a log-only mode that doesn't raise but does log:

```ruby
# In ApplicationController or an initializer:
ActionPolicy.on_missing_policy do |controller|
  Rails.logger.error("[authz] MISSING authorize! in #{controller.class}##{controller.action_name} — #{controller.request.method} #{controller.request.path}")
  # Do NOT raise — avoids 500-ing users. But do emit a metric/alert.
end

verify_authorized unless: -> { controller_path == "anonymous" }
```

Alternatively: keep `verify_authorized` on in production and rescue `ActionPolicy::UnauthorizedAction` in `ApplicationController` to render a 500 with an internal alert rather than crashing — this is the Rails exception handler pattern.

**Minimum fix for this PR:** Remove `Rails.env.production?` and accept the behavior change, OR add an explicit log-only rescue for `ActionPolicy::UnauthorizedAction` so forgotten `authorize!` calls emit logs instead of 500-ing users. The current state provides zero production protection.

---

## MEDIUM — Fix Before or Shortly After PR

### M-1: `destroy` actions (notes, projects) skip instance-level tenant verification

**Files:**
- `ship/bird/app/controllers/notes_controller.rb:59-70`
- `ship/bird/app/controllers/projects_controller.rb:173-184`

Both `NotesController#destroy` and `ProjectsController#destroy` use only a class-level `authorize!` call. They rely entirely on Brain's `X-Finch-Tenant` header enforcement for cross-tenant isolation:

```ruby
# notes_controller.rb:63 — no instance-level authorize
authorize! BrainResource::Note, to: :destroy?, with: NotePolicy
brain_client.delete_note(params[:id])

# projects_controller.rb:176 — no instance-level authorize
authorize! BrainResource::Project, to: :destroy?, with: ProjectPolicy
brain_client.delete_project(params[:id])
```

The contrast: `show`, `update`, `index` (for mcp_logs, mcp_servers) all do a Brain fetch first, then instance-authorize the returned object. `destroy` does not — it fires the Brain delete directly.

**Consequence:** If Brain ever fails to enforce the tenant header (mTLS misconfigured, shared secret leaked, or a Brain bug), destroy actions have no Ruby-layer tenant check. The read/write/update actions would be protected by instance-level policy; destroys would not be.

**Current posture:** Brain enforces `X-Finch-Tenant` as its primary gate. The comments explicitly acknowledge this ("delete actions are tenant-isolated by Brain's own tenant header"). This is acceptable as a Phase-0 posture but is asymmetric.

**Fix:** For `notes#destroy`, fetch the note first (as `show` and `update` do), run instance-level `authorize!`, then delete. Adds a Brain round-trip but closes the asymmetry. If the round-trip cost is unacceptable, document the asymmetry in the threat model explicitly.

### M-2: `McpLogsController#index` has no cross-tenant instance validation

**File:** `ship/bird/app/controllers/projects/mcp_logs_controller.rb:7-25`

```ruby
def index
  authorize! BrainResource::McpLog, to: :index?, with: McpLogPolicy
  # ...
  logs = brain_client.list_mcp_logs(params[:project_id]).fetch("logs", [])
  # Individual log items are NOT instance-authorized
end
```

The list endpoint has only a class-level authorize. Returned log items are never individually authorized. This is structurally consistent with how `ProjectsController#index` works (list items aren't individually checked), but `show` for McpLogs does run instance-level auth on the fetched item.

**Current posture:** Brain's tenant-header filtering means only this tenant's logs are returned. The risk is identical to M-1: Brain-bypass equals full log leakage.

**This is the same design tradeoff as M-1.** Track it alongside M-1. Not a separate fix needed if M-1 is accepted as-is.

---

## LOW — Informational / Future

### L-1: `controller_path == "anonymous"` guard lacks `Rails.env.test?` gate

**File:** `ship/bird/app/controllers/application_controller.rb:24`

```ruby
verify_authorized unless: -> { Rails.env.production? || controller_path == "anonymous" }
```

The `anonymous` guard is only meaningful for RSpec controller specs (which name anonymous subclasses "AnonymousController", producing `controller_path == "anonymous"`). It fires in all environments, including production.

**Can an attacker trigger it?** No. `controller_path` is derived from the controller's Ruby class name, not from request input. An attacker cannot cause `controller_path` to return `"anonymous"` by crafting a malicious request. The Rails routing layer instantiates concrete named controller classes for all registered routes.

**Current risk:** None — the guard is safe. But it's a confusing smell and should be gated to `Rails.env.test?` for clarity:

```ruby
verify_authorized unless: -> { Rails.env.production? || (Rails.env.test? && controller_path == "anonymous") }
```

**Note:** H-1 recommends removing `Rails.env.production?` entirely. If H-1 is addressed, the above becomes:

```ruby
verify_authorized unless: -> { Rails.env.test? && controller_path == "anonymous" }
```

### L-2: `ensure_tenant_match` passes when `record.tenant_id` is blank/nil

**File:** `ship/bird/app/policies/application_policy.rb:14-18`

```ruby
def ensure_tenant_match
  return unless record.respond_to?(:tenant_id) && record.tenant_id.present?
  deny! unless record.tenant_id.to_s.downcase == account.tenant_id.to_s.downcase
end
```

When `record.tenant_id` is nil or empty string, the pre_check returns without denying. This is intentional (class-level `authorize!` passes the Struct class, which has no `tenant_id`) but means a Brain payload with a missing `tenant_id` field (Brain bug returning `nil` tenant_id on a note) would silently pass the tenant check.

**Exploit path:** Requires Brain to return a nil `tenant_id`. Currently no evidence this can happen. Cross-tenant isolation in that scenario falls back to PG RLS only.

**Recommendation:** Add a spec asserting that class-level (nil-tenanted) authorize does NOT trigger cross-tenant 404 — so the behavior is explicitly tested rather than incidentally correct.

### L-3: `whitespace` tenant_id passes tenant-match check

Related to L-2. A `tenant_id` of `"   "` (whitespace) would pass `present?` but would not match a real UUID. This would result in `deny!` (correct outcome), not a bypass. But it would produce a 404 response rather than 403 for a malformed tenant_id on a resource policy. This is benign — no bypass, correct security outcome.

---

## Coverage Gaps (informs REFACTOR phase)

### CG-1: No request spec exercises the 403 path for `AccountPolicy` or `TenantPolicy`

The cross_tenant_failure? discriminator routes denials to either 404 (resource policies) or 403 (role-gated policies). The 403 path is covered only by unit-level policy specs. There is no request spec that:

1. Signs in as a member account
2. Hits a controller action protected by `AccountPolicy` or `TenantPolicy`
3. Asserts the response is 403 (not 404)

**Why this matters:** A mutation in `cross_tenant_failure?` that always returns `true` (all denials → 404) would cause no existing test to fail. The unit specs test `AccountPolicy#invite?` returns false, but no spec verifies that the HTTP response is 403 rather than 404. This is the exact mutation described in the threat model.

**No controller exists for AccountPolicy/TenantPolicy this PR.** The gap will remain until the admin console bead (sauce-f8xj) ships. Before that bead merges, a request spec asserting 403 for a role-denied action must be added.

**Minimum mitigation for this PR:** Add a controller spec (not a request spec — no routes needed) that directly invokes `rescue_from ActionPolicy::Unauthorized` with a mocked AccountPolicy denial and asserts the response status is 403. This exercises the `cross_tenant_failure? → false → render_forbidden` path with a role-gated policy.

### CG-2: No spec asserts that class-level authorize on a resource policy does NOT produce 404

When `authorize! BrainResource::Note (class)` fires (no instance), and the actor is otherwise valid, no `ActionPolicy::Unauthorized` is raised (the pre_check passes for classes, all rules return true). No spec verifies this "class-level authorize is always a pass-through" behavior. A mutation that causes the class-level check to raise would break correct behavior and no spec would catch it from the happy-path direction.

**Add:** A spec that directly calls `authorize! BrainResource::Note, to: :show?, with: NotePolicy` with a valid account and asserts it does NOT raise.

### CG-3: No authz request spec for `McpLogs` or `McpServers`

The three existing authz request specs cover `notes`, `projects`, and `source_documents`. `McpLogsController` and `McpServersController` lack cross-tenant authz request specs. Specifically:

- `GET /projects/:project_id/mcp_logs/:id` with a cross-tenant `log["tenant_id"]` should redirect/404 — no spec asserts this.
- `PATCH /projects/:project_id/mcp_servers/:id` with a cross-tenant `server["tenant_id"]` should redirect/404 — no spec asserts this.

---

## Confirmed Safe — Vectors Probed and Ruled Out

### Controller coverage: all actions have `authorize!` or `skip_verify_authorized`

Every controller action was walked:

| Controller | Actions | Authorization |
|---|---|---|
| `ApplicationController` | (base) | `verify_authorized` hook |
| `HealthzController` | `show` | `skip_verify_authorized` — correct, public liveness probe |
| `HomeController` | `index` | `skip_verify_authorized` — currently unrouted, pragmatic |
| `RodauthController` | `noop` | `skip_verify_authorized` — middleware-intercepted, no action policy context |
| `WhoamiController` | `show` | `skip_verify_authorized` — OAuth scope gate is the auth mechanism |
| `McpProxyController` | `admin`, `explore` | `skip_verify_authorized` — OAuth scope gate |
| `ProjectsController` | `index`, `create`, `show`, `destroy` | `authorize!` on every action |
| `NotesController` | `show`, `update`, `destroy` | `authorize!` on every action |
| `SourceDocumentsController` | `create` | `authorize!` on action |
| `Projects::McpLogsController` | `index`, `show` | `authorize!` on every action |
| `Projects::McpServersController` | `show`, `update` | `authorize!` on every action |

`Rails::HealthController` (`GET /up`) inherits directly from `ActionController::Base`, not `ApplicationController`. It does not inherit `verify_authorized`. This is correct — it's a built-in Rails endpoint.

No action is exposed without either `authorize!` or `skip_verify_authorized`. The only gap is the production `verify_authorized` exemption (H-1).

### `cross_tenant_failure?` predicate is correct

The implementation routes on `e.policy` (the policy CLASS, per `ActionPolicy::Unauthorized#initialize` line 10: `@policy = policy.class`). The comment is accurate. Verified against action_policy 0.7.6 source (`lib/action_policy/authorizer.rb`).

**Class-level authorize with nil tenant_id record:** When `authorize! BrainResource::Note (class)` fires, `record` inside the policy is the `BrainResource::Note` class object. `BrainResource::Note` is a `Struct.new(...)` subclass — `BrainResource::Note.respond_to?(:tenant_id)` returns `false` (struct accessors are instance methods, not class methods). Therefore `ensure_tenant_match` returns immediately (`return unless record.respond_to?(:tenant_id)...`). The pre_check passes, the rule (`show?` = `true`) passes, no exception is raised. This is correct.

**Role-gated policies (AccountPolicy, TenantPolicy):** When `AccountPolicy` denies (e.g., member calls `invite?`), `e.policy == AccountPolicy`. `AccountPolicy` is in `role_gated_policies`. `cross_tenant_failure?` returns `false`. `render_forbidden` is called → 403. Correct.

**Resource policies cross-tenant:** When `NotePolicy` denies via `ensure_tenant_match`, `e.policy == NotePolicy`. `NotePolicy` is not in `role_gated_policies`. `cross_tenant_failure?` returns `true`. `render_not_found_for_cross_tenant` is called → redirect + "Not found." flash. Correct.

**Whitespace/empty tenant_id on record:** `"".present?` → `false`, so `ensure_tenant_match` returns early (same as nil). A record with empty `tenant_id` would bypass the tenant check. This is intentional and consistent with the class-level authorize pattern. It's an accepted edge case given Brain always populates this field.

**UUID case-folding:** `.to_s.downcase` is applied on both sides of the comparison in `ensure_tenant_match` (line 18) and `ensure_same_tenant` (TenantPolicy line 19). All Brain payload fields go through `BrainResource` struct constructors which don't normalize case, but the comparison does. This is correct.

### `controller_path == "anonymous"` guard is production-safe

`controller_path` is derived from the controller's Ruby class name by Rails internals. It cannot be influenced by request input. The value `"anonymous"` is produced only by RSpec's `controller()` DSL which names anonymous test subclasses `"AnonymousController"`. No production controller has this name. The guard is test-only in practice despite lacking a `Rails.env.test?` gate.

### `skip_verify_authorized` placements are correct

The five controllers that declare `skip_verify_authorized` all have sound rationale:
- `HealthzController`, `RodauthController`: No authenticated context possible.
- `HomeController`: Unrouted placeholder.
- `WhoamiController`, `McpProxyController`: OAuth scope is the authentication gate; no session, no `current_account`, no action_policy context.

No over-scoping was introduced. No resource-touching controller uses `skip_verify_authorized`.

### Rescue ordering has no shadowing

The `rescue_from` chain in `ApplicationController` handles independent exception hierarchies with no inheritance overlap:
- `ActionController::InvalidAuthenticityToken`
- `BrainClient::MissingSecret`
- `RodauthBrowser::FinchTenantMissing`
- `ActsAsTenant::Errors::NoTenantSet`
- `ActiveRecord::StatementInvalid`
- `ActionPolicy::Unauthorized`
- `Rack::Multipart::*`

`ActionPolicy::Unauthorized` does not inherit from `ActiveRecord::StatementInvalid` or any other handler in the chain. No shadowing.

### Brain response trust is acceptable at this defense posture

`BrainClient` always sends `X-Finch-Tenant: <current_tenant_id>` on every protected request (line 377: `request["X-Finch-Tenant"] = @tenant_id if @tenant_id`). Brain enforces this header server-side and only returns objects belonging to the specified tenant. The architect's claim is verified.

The double-authorize pattern (class-level pre-fetch + instance-level post-fetch) means a Brain payload with a foreign `tenant_id` would be caught by the instance-level `authorize!`. This requires Brain to return a mismatched `tenant_id` (possible only via Brain bug or mTLS failure). For mTLS misconfiguration: the current transport is a shared secret over HTTP (not mTLS) in Phase 0 — mTLS is the Phase-1 target per ADR-002. The shared secret provides authentication of the caller but does not prevent a Brain bug from returning wrong-tenant data. This is an accepted Phase-0 posture.

### No hardcoded secrets, leaked credentials, or dangerous patterns

Scanned all changed/added files. No API keys, passwords, tokens, or credentials embedded in source. No `dangerouslySetInnerHTML`, `html_safe`, `mark_safe`, `raw()`, or equivalent escape hatches in new code. No SQL injection vectors — all DB access goes through AR with parameterized queries or `conn.quote()` after UUID format validation.

---

## Action Items by Phase

| Priority | Item | Owner phase |
|---|---|---|
| HIGH (H-1) | Remove `Rails.env.production?` from `verify_authorized`, add log-only rescue for `UnauthorizedAction` | REFACTOR |
| MEDIUM (M-1) | Document or close the destroy-actions asymmetry (no instance authorize) | REFACTOR or next bead |
| LOW (L-1) | Gate `controller_path == "anonymous"` behind `Rails.env.test?` | REFACTOR |
| Coverage (CG-1) | Add controller spec asserting AccountPolicy denial → 403 HTTP status | REFACTOR |
| Coverage (CG-2) | Add spec asserting class-level authorize on resource policy does not raise | REFACTOR |
| Coverage (CG-3) | Add authz request specs for McpLogs#show and McpServers#update cross-tenant paths | REFACTOR |
