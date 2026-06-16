# sauce-3ldq — Consolidated Implementation Plan

**Bead:** sauce-3ldq · Bird: action_policy baseline (tenant + role gates)
**Branch:** `feature/sauce-3ldq-action-policy` on top of `feature/tenant-management`
**Worktree:** `/Users/connor.savage/collibra/sauce-3ldq`
**Inputs:** `ship/docs/plans/sauce-3ldq-architect.md` + `ship/docs/plans/sauce-3ldq-eng-review.md`

This plan is the TDD chain's ground truth. It integrates the architect's design with the eng-reviewer's must-fixes (verified against action_policy 0.7.6 source). Do **not** re-litigate design decisions during the chain; raise blockers if reality diverges from this plan.

## Acceptance criteria (bead)

1. Non-admin account hitting an admin-only action → **403**
2. Cross-tenant resource access → **404** (not 403 — no tenant enumeration leak)
3. Policy specs cover positive + negative paths for each gate

## 1. `ApplicationPolicy` — tenant-match `pre_check`

`ship/bird/app/policies/application_policy.rb`:

```ruby
class ApplicationPolicy < ActionPolicy::Base
  authorize :account, allow_nil: false

  pre_check :ensure_tenant_match

  private

  def ensure_tenant_match
    return unless record.respond_to?(:tenant_id) && record.tenant_id.present?
    # UUIDs are case-insensitive per RFC 4122; normalize to defend
    # against Brain-vs-PG case-folding drift.
    deny! unless record.tenant_id.to_s.downcase == account.tenant_id.to_s.downcase
  end
end
```

## 2. Resource policies

`ship/bird/app/policies/`:

- `account_policy.rb` — `invite?`, `remove_member?`, `change_role?`, `transfer_ownership?` (admin gates). `remove_member?` / `change_role?` also assert `record.id != account.id` (self-lockout guard).
- `tenant_policy.rb` — `update?` (admin only), `show?` (any member). Tenant has no `tenant_id` column → override `pre_check :ensure_same_tenant` that compares `record.id` to `account.tenant_id`.
- `project_policy.rb` — `index?`, `show?`, `create?`, `destroy?` (any member, today; placeholder for future role gate).
- `note_policy.rb` — `show?`, `update?`, `destroy?` (any member).
- `source_document_policy.rb` — `upload_documents?` (any member).
- `mcp_server_policy.rb` — `show?`, `update?` (any member).
- `mcp_log_policy.rb` — `index?`, `show?` (any member). (Promoted from "missing in architect's table" per eng-review followup #11.)

`AccountPolicy` and `TenantPolicy` ship as **code + specs only** — no controller wiring this PR (no `Account` / `Tenant` controllers exist; admin console is a separate bead per ADR-005:885).

## 3. BrainResource shim

`ship/bird/app/policies/brain_resource.rb` — give Brain JSON payloads a class with `tenant_id` for the `pre_check`. **Each struct declares `policy_class` returning the top-level policy** so action_policy doesn't look for `BrainResource::NotePolicy`.

```ruby
module BrainResource
  class Note < Struct.new(:id, :tenant_id, :project_id, keyword_init: true)
    def self.policy_class = ::NotePolicy
  end

  class Project < Struct.new(:id, :tenant_id, keyword_init: true)
    def self.policy_class = ::ProjectPolicy
  end

  class McpServer < Struct.new(:id, :tenant_id, :project_id, keyword_init: true)
    def self.policy_class = ::McpServerPolicy
  end

  class McpLog < Struct.new(:id, :tenant_id, :project_id, keyword_init: true)
    def self.policy_class = ::McpLogPolicy
  end
end
```

(`SourceDocument` is an AR model → no struct needed; pass the AR instance directly.)

## 4. `ApplicationController` changes

`ship/bird/app/controllers/application_controller.rb`:

```ruby
include ActionPolicy::Controller
authorize :account, through: :current_account

# verify_authorized catches forgotten authorize! calls in dev/test.
# In production: log-only (a missing authorize is a code defect, but
# RLS still gates data — don't 500 users for a developer bug).
verify_authorized unless: -> { Rails.env.production? }

# Cross-tenant pre_check denial → 404 (no tenant enumeration leak).
# Role denial → 403.  Discriminate via record/account tenant_id compare,
# NOT via e.result.reasons (action_policy 0.7.6 doesn't record pre_check
# names in reasons — verified against gem source lib/action_policy/policy/
# pre_check.rb, core.rb, reasons.rb).
rescue_from ActionPolicy::Unauthorized do |e|
  if cross_tenant_failure?(e)
    render_not_found_for_cross_tenant
  else
    render_forbidden
  end
end

private

def cross_tenant_failure?(e)
  record = e.policy&.record
  return false if record.nil?
  if record.is_a?(Tenant)
    return record.id.to_s.downcase != current_account&.tenant_id.to_s.downcase
  end
  return false unless record.respond_to?(:tenant_id) && record.tenant_id.present?
  record.tenant_id.to_s.downcase != current_account&.tenant_id.to_s.downcase
end

def render_not_found_for_cross_tenant
  respond_to do |format|
    format.html { redirect_to projects_path, alert: "Not found." }
    format.json { render json: { error: "not_found" }, status: :not_found }
    format.any  { head :not_found }
  end
end

def render_forbidden
  Rails.logger.warn("[authz] account=#{current_account&.id} denied: #{request.method} #{request.path}")
  respond_to do |format|
    format.html { redirect_to projects_path, alert: "You don't have permission to do that." }
    format.json { render json: { error: "forbidden" }, status: :forbidden }
    format.any  { head :forbidden }
  end
end
```

**Rescue ordering:** declare `rescue_from ActionPolicy::Unauthorized` AFTER the existing rescues in `ApplicationController` (Rails matches in reverse declaration order; this just makes intent clear). The new rescue does not overlap with `ActsAsTenant::Errors::NoTenantSet` (line 45) or `ActiveRecord::StatementInvalid` (line 57) — both stay as-is.

## 5. Per-controller `authorize!` calls

Use **per-action explicit `authorize!`** with the looked-up record as subject (NOT `before_action`).

| Controller | Action | Subject | Rule |
|---|---|---|---|
| `ProjectsController` | `index` | `Project` (class) | `:index?` |
| `ProjectsController` | `create` | `Project` (class) | `:create?` |
| `ProjectsController` | `show` | `BrainResource::Project` (instance) | `:show?` |
| `ProjectsController` | `destroy` | `BrainResource::Project` (instance) | `:destroy?` |
| `NotesController` | `show` | `BrainResource::Note` (instance) | `:show?` |
| `NotesController` | `update` | `BrainResource::Note` (instance) | `:update?` |
| `NotesController` | `destroy` | `BrainResource::Note` (instance) | `:destroy?` |
| `SourceDocumentsController` | `create` | `BrainResource::Project` (the parent project) | `:upload_documents?` |
| `Projects::McpServersController` | `show` | `BrainResource::McpServer` | `:show?` |
| `Projects::McpServersController` | `update` | `BrainResource::McpServer` | `:update?` |
| `Projects::McpLogsController` | `index` | `BrainResource::McpLog` (class) | `:index?` |
| `Projects::McpLogsController` | `show` | `BrainResource::McpLog` (instance) | `:show?` |

**`SourceDocumentsController#create`:** ONE `authorize!` call on the parent project (`:upload_documents?`). No "upload-class authorize" second call (eng-review must-fix #4). The Brain `get_project` 404 pre-check already handles cross-tenant; the `authorize!` is the role hook (no-op today, future-proofing for `verify_authorized`).

## 6. `skip_verify_authorized` per controller

NO allow-list in `ApplicationController`. Each non-authorizing controller declares `skip_verify_authorized` directly (action_policy idiom; eng-review must-fix #2):

- `HealthzController` — no resources
- `McpProxyController` — OAuth scope is the gate
- `RodauthController` — middleware-intercepted noop
- `WhoamiController` — OAuth scope is the gate (same pattern as `McpProxyController`)
- `HomeController` — currently unrouted (root redirects to `/projects` per `config/routes.rb:70`); skip pragmatically

`Rails::HealthController` (the `/up` route) does NOT inherit from `ApplicationController`, so `verify_authorized` does not apply. No action needed today; revisit if Rails 8 changes the inheritance.

## 7. Test strategy

### 7a. Policy specs — `spec/policies/`

Use `action_policy/rspec`. Pure Ruby, no controllers, no GUC. One spec per policy covering each rule with +/- paths and a cross-tenant denial case.

### 7b. Shared example — `spec/support/policy_shared_examples.rb`

```ruby
RSpec.shared_examples "denies cross-tenant access" do |action, record_factory|
  it "denies #{action} when record belongs to a different tenant" do
    foreign = create(record_factory, tenant: create(:tenant))
    expect(described_class.new(foreign, account: actor)).not_to be_allowed_to(action)
  end
end
```

Plus a **cross-tenant regression spec** (`spec/policies/cross_tenant_shared_spec.rb`) iterating over every `ApplicationPolicy` subclass and asserting the inherited `pre_check :ensure_tenant_match` denies on a fabricated foreign-tenant record per the policy's rules.

### 7c. Request specs — `spec/requests/authz/`

The **load-bearing acceptance tests** for the 404/403 contract. One file per controller. Use Brain stubs (WebMock) to control `tenant_id` on Brain-backed records — RLS would mask the 404 path with AR records.

Critical specs:

- `notes_authz_spec.rb` — GET `/notes/:id` with Brain returning a note whose `tenant_id != current_tenant.id`: response status is "Not found"-shaped (redirect with `alert: "Not found."`); flash text matches the BrainClient::NotFound path so signals are indistinguishable.
- `projects_authz_spec.rb` — same pattern for `GET /projects/:id`.
- `source_documents_authz_spec.rb` — POST upload with cross-tenant project_id.
- One **role-denial 403 spec** for at least one action that has a role gate (today: none in controllers; spec the `AccountPolicy` directly via a policy spec to demonstrate the in-tenant role denial path. When the operator console bead lands, request specs follow.).

Factory fixes: use `status: :verified` not `verified: true` on `:account` (per `spec/factories/accounts.rb:14`).

GUC handling: `spec/rails_helper.rb:100-106` already syncs GUC before each example via `ActsAsTenant.current_tenant`. Request specs that sign in via `sign_in_browser_as(account)` get the GUC automatically through `set_current_tenant`. Don't touch the GUC manually.

### 7d. Mock contracts

- Brain stubs: `webmock` stub_request to inject `tenant_id` into JSON payloads as needed.
- No mocking of `current_account` or `current_tenant` — drive through full sign-in via existing `AuthHelpers`.

## 8. Out of scope (this PR)

- `Account` / `Tenant` controllers and routes — admin console is its own bead (sauce-f8xj, sauce-v0ys depend on this).
- Role gates on existing actions (member-only restrictions). All policies today allow any member of the tenant; admin gates exist only in `AccountPolicy` / `TenantPolicy` (no controllers).
- `policy_scope` / `verify_policy_scoped` — deliberately NOT enabled. RLS + Brain header filter rows at the data layer; redundant Ruby scope is theater. Document the choice in a comment block near the `include ActionPolicy::Controller` line.

## 9. PR

- Title: `bird: action_policy baseline — tenant + role gates`
- Base: `feature/tenant-management`
- Template: Collibra org (Description / JIRA / Impact Analysis / Checklist)
- JIRA ref: sauce-3ldq
- **DO NOT MERGE** — open PR is the deliverable.

## 10. Pre-push gate

From `ship/bird/`:

```
make fmt
make test
```

System specs only if touched. Don't push until both pass clean.

## Must-fix tracking

All eng-review must-fixes are integrated:

- ✅ **#1** rescue-split uses `e.policy.record` predicate (§4)
- ✅ **#2** `skip_verify_authorized` per controller, no allow-list (§6)
- ✅ **#3** `BrainResource::*` structs declare `policy_class` (§3)
- ✅ **#4** single `authorize!` on `SourceDocumentsController` (§5)
- ✅ **#5** UUID compare uses `.to_s.downcase` (§1, §4)
- ✅ **#6** factory uses `status: :verified` (§7c)
- ✅ **#9** cross-tenant shared regression spec (§7b)
- ✅ **#11** `Projects::McpLogsController` + `McpLogPolicy` (§2, §5)
- ✅ **#13** `verify_authorized` is log-only in production (§4)
