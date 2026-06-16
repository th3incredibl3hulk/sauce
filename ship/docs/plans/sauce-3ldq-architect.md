# sauce-3ldq — `action_policy` Wiring Design

**Branch:** `feature/sauce-3ldq-action-policy` (worktree `/Users/connor.savage/collibra/sauce-3ldq`)
**Base:** `feature/tenant-management` (PR #119: RLS + GUC middleware)
**Author:** architect agent
**Status:** for eng-reviewer → TDD chain

## Summary

`action_policy` 0.7.6 is already in `ship/bird/Gemfile:27` but unused — no `app/policies/`, no `include ActionPolicy::Controller`, no `authorize!` calls anywhere in `app/` or `config/`. This bead is a clean greenfield introduction layered over an existing, working tenant cascade:

1. `current_account` (rodauth) → `current_tenant` → `set_current_tenant` writes `app.tenant_id` GUC (`ship/bird/app/controllers/application_controller.rb:89-107`)
2. PG RLS filters rows at the DB layer for `source_documents` / `source_extractions` (PR #119)
3. **This bead** adds a Ruby authorization layer that gates *role-based* actions and tenant membership as defense-in-depth.

The load-bearing decisions are (4) `policy_scope` posture and (3) the 404-vs-403 contract. I recommend **disabling `verify_policy_scoped`** while leaving `verify_authorized` on, and a **two-channel rescue strategy** that converts `Pundit`-equivalent failures into 404 only for resource-lookup actions and 403 for role-gated actions.

## Key facts verified

- `action_policy 0.7.6` listed in `ship/bird/Gemfile.lock:4`; no usage anywhere in `app/` (verified by grep). Greenfield.
- `Account` has `enum :role, { admin: 0, member: 1 }` at `ship/bird/app/models/account.rb:40` and `belongs_to :tenant` via `acts_as_tenant` at line 20. `role` predicates `admin?` / `member?` are free from the enum.
- `ApplicationController` already exposes `current_account`, `current_tenant`, `current_tenant_id` as helper methods (`application_controller.rb:10, 114-128`) — these are the natural inputs to `ActionPolicy`'s authorization context.
- `ApplicationController` already rescues `ActsAsTenant::Errors::NoTenantSet` (line 45) and `ActiveRecord::StatementInvalid` (line 57) into RLS-aware error responses. The new policy rescues must coexist with these, not collide.
- Controllers in scope: `ProjectsController`, `NotesController`, `SourceDocumentsController`, `McpProxyController`, `Projects::McpServersController`, `Projects::McpLogsController`. There is **no `Tenant` controller and no `Account` controller** in the tree yet — `account_policy.rb` and `tenant_policy.rb` from the bead spec exist as policy objects but their controllers are future work (`005-tenant-management.md:885-887` flags admin-console UI as a separate, "net new bead" item).
- Spec GUC plumbing: `spec/rails_helper.rb:100-106` syncs GUC from `ActsAsTenant.current_tenant`; `spec/support/rls_tenant_guc.rb` clears the GUC before each example. Policy specs piggyback on these.

## 1. Policy inheritance shape

```
ActionPolicy::Base
  └── ApplicationPolicy           # tenant-membership default + auth context
        ├── AccountPolicy         # admin gates: invite?, remove_member?, change_role?, transfer_ownership?
        ├── TenantPolicy          # update?, show? (settings)
        ├── ProjectPolicy         # show?, create?, destroy? (no role gate yet — any member)
        ├── NotePolicy            # show?, update?, destroy?
        ├── SourceDocumentPolicy  # create? (upload)
        └── McpServerPolicy       # show?, update?
```

### What `ApplicationPolicy` enforces

```ruby
# app/policies/application_policy.rb
class ApplicationPolicy < ActionPolicy::Base
  authorize :account, allow_nil: false  # injects current_account; nil → raises

  # Default rule that EVERY action falls through to unless overridden.
  # This is defense-in-depth over PG RLS: if RLS misfires (GUC unset,
  # superuser connection, future BYPASSRLS role), the policy still blocks.
  pre_check :ensure_tenant_match

  private

  def ensure_tenant_match
    # Records without a tenant_id column (e.g., singleton Tenant lookup of
    # current_tenant itself) bypass this check — subclasses opt in.
    return unless record.respond_to?(:tenant_id) && record.tenant_id.present?
    deny! unless record.tenant_id == account.tenant_id
  end
end
```

**Why `pre_check` not a `default_rule`:**
- `pre_check` fires *before* the specific action method (`show?`, `update?`, …), so cross-tenant rejection always wins over a permissive role check.
- A subclass's `show? { true }` can't accidentally bypass tenant isolation.
- `pre_check` is `action_policy`'s native idiom for this — equivalent to a Pundit "first-line check in every method," but DRY.

**`authorize :account, allow_nil: false`** (vs `:user`): the rodauth model in this repo is `Account`, not `User`. Naming the auth-context key `account` keeps the policy DSL aligned with the controller helper (`account.admin?` reads naturally; `user.admin?` would lie).

**Default-deny stance:** subclasses must declare every action they want to allow. `ActionPolicy::Base` already returns `false` from undeclared `*?` methods, so this comes free; we don't override.

### `AccountPolicy` (illustrative)

```ruby
class AccountPolicy < ApplicationPolicy
  def invite?              ; account.admin? ; end
  def remove_member?       ; account.admin? && record.id != account.id ; end
  def change_role?         ; account.admin? && record.id != account.id ; end
  def transfer_ownership?  ; account.admin? ; end
end
```

The `record.id != account.id` guard exists so an admin can't accidentally remove or demote themselves into a lockout. Cheaper to put in the policy than reinvent in every controller.

### `TenantPolicy`

```ruby
class TenantPolicy < ApplicationPolicy
  # Tenant has no tenant_id column — pre_check is a no-op on it.
  # Authorization is purely "are you an admin of THIS tenant?"
  pre_check :ensure_same_tenant

  def update? ; account.admin? ; end
  def show?   ; true ; end  # any member can view tenant settings page

  private

  def ensure_same_tenant
    deny! unless record.id == account.tenant_id
  end
end
```

This is the one place we override `pre_check` because `Tenant#tenant_id` doesn't exist — the record *is* the tenant.

## 2. `authorize!` placement

**Recommendation: per-action explicit `authorize!` calls, NOT `before_action :authorize_resource`.**

```ruby
class NotesController < ApplicationController
  def show
    @note = brain_client.get_note(params[:id])  # may raise NotFound → existing rescue
    authorize! @note, to: :show?
    render Notes::NotePaneComponent.new(note: @note)
  rescue BrainClient::NotFound
    # ... existing handling
  end

  def update
    @note = brain_client.get_note(params[:id])
    authorize! @note, to: :update?
    # ... existing replace_note flow
  end
end
```

### Justification

1. **Brain-backed resources aren't ActiveRecord.** `Note`, `Project`, `McpServer` are JSON hashes from Brain. A blanket `before_action :authorize_resource` macro can't infer the class. Per-action `authorize!` with an explicit subject is the only honest pattern.
2. **The lookup must happen first** because cross-tenant access surfaces as `BrainClient::NotFound` (Brain scopes by `X-Finch-Tenant`), and we want that 404 to win over a 403 — see §3. Putting `authorize!` in a `before_action` runs *before* the controller has the record, so it can only authorize the class, not the instance, and loses the cross-tenant→404 affordance.
3. **`verify_authorized` callback compensates for explicit calls.** action_policy's `verify_authorized` (the equivalent of Pundit's `after_action :verify_authorized`) enforces "every action called `authorize!` at least once," catching the accidental omission. We turn this on in `ApplicationController`:

```ruby
class ApplicationController < ActionController::Base
  include ActionPolicy::Controller
  authorize :account, through: :current_account

  # Catch missed authorize! calls in development/test. Production logs
  # rather than raising — a missing authorize is a code defect, not a
  # request to fail closed (RLS still gates the data).
  verify_authorized unless: -> { skip_verify_authorized? }

  rescue_from ActionPolicy::Unauthorized, with: :handle_unauthorized

  private

  def skip_verify_authorized?
    # Endpoints that legitimately have nothing to authorize:
    #  - healthz (no tenant, no resource)
    #  - mcp_proxy (OAuth scope check IS its authorization; no AR record)
    #  - rodauth noop routes
    self.class.in?([HealthzController, McpProxyController, RodauthController, HomeController, WhoamiController])
  end
end
```

**Controllers needing `authorize!`:**

| Controller | Actions | Subject | Notes |
|---|---|---|---|
| `ProjectsController` | `index`, `create`, `show`, `destroy` | `Project` (Brain hash wrapped in a thin PORO, or symbolized class) | `index` uses class-level: `authorize! Project, to: :index?` |
| `NotesController` | `show`, `update`, `destroy` | `Note` hash | Per-instance |
| `SourceDocumentsController` | `create` | `SourceDocument` class (pre-upload) + `Project` instance (the parent) | Two authorize calls — upload permission AND project access |
| `Projects::McpServersController` | `show`, `update` | `McpServer` hash | Update may eventually need admin gate; spec it open today |
| `Projects::McpLogsController` | `index`, `show` | `McpLog` | Read-only; member-level |
| `McpProxyController` | `admin`, `explore` | (skipped — OAuth scope is the gate) | `skip_verify_authorized` via list |

The `account_policy` admin gates (`invite?`, `remove_member?`, `change_role?`, `transfer_ownership?`) have **no controllers in this PR.** Specs cover the policies; controllers ship with the operator console (deferred, ADR-005 §887).

### Brain-hash subject pattern

`action_policy` matches `record.class.name + "Policy"`. For Brain JSON we need a thin shim:

```ruby
# app/policies/brain_resource.rb
module BrainResource
  Note    = Struct.new(:id, :tenant_id, :project_id, keyword_init: true)
  Project = Struct.new(:id, :tenant_id, keyword_init: true)
  # ...
end

# In NotesController#show
authorize! BrainResource::Note.new(
  id: @note["id"],
  tenant_id: @note["tenant_id"],
  project_id: @note["project_id"]
), to: :show?
```

The struct gives `record.tenant_id` a real method to call from `ApplicationPolicy#ensure_tenant_match`. Trade-off: light boilerplate per fetch; alternative (passing the hash and special-casing in policies) hides the tenant-check contract.

## 3. 404-not-403 for cross-tenant — the load-bearing rescue split

**The threat model:** cross-tenant probes must be indistinguishable from "doesn't exist." A 403 leaks tenant enumeration ("this ID exists, just not for you"); a 404 closes the channel.

### Today's behavior (verified)

- `NotesController#show` (`notes_controller.rb:14-17`): Brain's `get_note` returns 404 when the note's tenant ≠ `X-Finch-Tenant`. That maps to `BrainClient::NotFound` → flash + redirect. **Already 404-equivalent.** No policy code needed for the cross-tenant case.
- `SourceDocumentsController#create` (`source_documents_controller.rb:42-46`): `brain_client.get_project(project_id)` returns 404 cross-tenant. Same story.
- `SourceDocument` AR queries (e.g. `projects_controller.rb:195-199`): RLS filters the row out → `find` returns nil / `find_by` returns nil. **Already 404-equivalent at the DB layer.**

### The actual question

The cross-tenant→404 contract is *already* satisfied by the data layer (Brain + RLS) before policy code runs. The policy layer's `pre_check :ensure_tenant_match` should be **unreachable in production** for cross-tenant cases — the resource is gone before we authorize it. So why have it?

**Two reasons it must still exist:**
1. **Belt-and-suspenders for the RLS edge cases:** superuser connections, BYPASSRLS toggle (operator console, future migrations runner), GUC race during connection checkout.
2. **In-tenant unauthorized writes** (admin-only action by a member): the record loads fine (same tenant), policy denies on role.

### Recommendation: split the rescue by *cause*

```ruby
# app/controllers/application_controller.rb
rescue_from ActionPolicy::Unauthorized do |e|
  # action_policy populates e.result with the failed checks. The pre_check
  # that fired tells us why: tenant mismatch → 404, role denial → 403.
  if e.result.reasons.details.values.flatten.include?(:ensure_tenant_match) ||
     e.result.reasons.details.values.flatten.include?(:ensure_same_tenant)
    render_not_found_for_cross_tenant
  else
    render_forbidden
  end
end

private

def render_not_found_for_cross_tenant
  # Match the format-aware shape of existing rescues. For HTML, redirect
  # to /projects with a generic "not found" — same wording as
  # NotesController's existing NOTE_GONE_MSG path so signal channels
  # don't differ.
  respond_to do |format|
    format.html { redirect_to projects_path, alert: "Not found.", status: :see_other }
    format.json { render json: { error: "not_found" }, status: :not_found }
    format.any  { head :not_found }
  end
end

def render_forbidden
  Rails.logger.warn("[authz] #{current_account&.id} denied: #{request.method} #{request.path}")
  respond_to do |format|
    format.html { redirect_to projects_path, alert: "You don't have permission to do that." }
    format.json { render json: { error: "forbidden" }, status: :forbidden }
    format.any  { head :forbidden }
  end
end
```

**Failure modes considered:**

| Scenario | Today | With this design |
|---|---|---|
| Cross-tenant note show | Brain 404 → `BrainClient::NotFound` rescue (`notes_controller.rb:17`) → redirect+flash. Policy never runs. | Same. Policy is unreachable; defense-in-depth only. |
| In-tenant member tries `notes#update` (no admin gate today, but suppose we add one) | Currently allowed. | `pre_check` passes (same tenant), `update?` returns false → `ActionPolicy::Unauthorized` → 403. |
| RLS misfires (superuser conn) and a cross-tenant `SourceDocument` row is fetched in-band | Today: row leaks. | `pre_check` denies on `tenant_id` mismatch → **404**, not 403. Cross-tenant probe stays opaque. |
| Pre-existing `ActsAsTenant::Errors::NoTenantSet` rescue (`application_controller.rb:45`) | 503 | Untouched — fires before policy, independent path. |
| Pre-existing `StatementInvalid`/RLS rescue (line 57) | 403 with `tenant_isolation_violation` | This is a separate channel (DB-level RLS reject on write). Stays 403 because the request HAS leaked the existence of the record to make it this far — RLS write-reject after policy passes is a system-level violation worth signaling. Different from cross-tenant *read* probing. |

The existing 403 on `StatementInvalid` (line 70) is deliberately *not* changed. That's the "we already let you write because policy and acts_as_tenant agreed, but PG said no" path — it's an internal-error signal, not a probe-response. Document this in the rescue comment.

### Alternative considered and rejected

Convert ALL `ActionPolicy::Unauthorized` to 404. This loses the legitimate 403 signal for the role-gated path (member tries admin action), which is information the bead spec explicitly wants: *"Non-admin → admin-only action: 403."* Split-by-reason is the only way to honor both acceptance criteria.

## 4. `policy_scope` for index actions — DROP IT

**Recommendation: do NOT enable `verify_policy_scoped`. Do not introduce `policy_scope` calls.**

### Why this is load-bearing

`action_policy`'s `verify_policy_scoped` is the equivalent of Pundit's `verify_policy_scoped` — it fails the request in dev/test if an index action didn't go through `authorized_scope(...)`. Enabling it forces us to write a no-op `relation_scope` for every model.

### Why no-op scope is the wrong call here

1. **RLS already filters every read.** The GUC is set by `set_current_tenant` (`application_controller.rb:89-107`) before any action; `source_documents` and `source_extractions` have ENABLE ROW LEVEL SECURITY (PR #119). The DB returns zero cross-tenant rows. A Ruby-level `where(tenant_id: account.tenant_id)` is **redundant**.
2. **Most index actions don't hit AR at all.** `ProjectsController#index` calls `brain_client.list_projects` — Brain filters by `X-Finch-Tenant` header. There's no AR relation to wrap. A `policy_scope` would either be a no-op identity on an Array (lying) or wrap the Brain call (smell).
3. **The no-op-scope-just-to-satisfy-the-guard pattern is anti-pattern theater.** Reviewers learn to skim past `relation_scope { |r| r }`. It adds noise and gives false confidence: "every index is scoped" is true syntactically and meaningless semantically.

### What we do instead

- **Enable `verify_authorized`** (covers the "did you forget authz" gap).
- **Don't enable `verify_policy_scoped`.** Document the choice with a comment block at the include site in `ApplicationController`:

```ruby
# We deliberately do NOT enable `verify_policy_scoped`.
# Tenant scoping is enforced at the data layer (PG RLS for AR-backed
# tables; X-Finch-Tenant for Brain-backed resources). A redundant
# policy_scope would either be a tautology (`r.where(tenant_id: …)`
# when the GUC already filters) or non-applicable (Brain JSON arrays
# aren't AR relations). See 005-tenant-management.md §5B.
```

- **For the one or two AR-relation indexes** (e.g. `fetch_upload_batch_skips` at `projects_controller.rb:195-199`, which scopes by `tenant_id:` explicitly *as defense-in-depth*): leave them as-is. The explicit `where(tenant_id: current_tenant_id, …)` already documents intent.

### Trade-off

If a future controller adds an AR-backed `index` and forgets the `tenant_id` filter, we lose the static guarantee. **Mitigation:** the RLS layer catches it (returns zero rows). **Residual risk:** under a BYPASSRLS connection — acceptable because that's already the same risk surface the rest of this design budgets for.

## 5. Test strategy

### Three test layers, distinct purposes

| Layer | What it proves | Where | GUC handling |
|---|---|---|---|
| **Policy spec** (`spec/policies/`) | Rule logic in isolation: given (account, record), does `to?(:action)` return correct boolean | New dir | None — pure Ruby, no DB writes |
| **Request spec — authz** (`spec/requests/authz/`) | Controller integration: 403 vs 404 split, `authorize!` actually called, `verify_authorized` triggers if removed | New file per controller | `rails_helper.rb:100-106` cascade handles it |
| **Request spec — RLS smoke** (existing `rls_violation_spec.rb`) | Untouched; verifies the data-layer half of defense-in-depth | Existing | Existing |

### Policy spec shape (use `action_policy/rspec`)

```ruby
# spec/policies/account_policy_spec.rb
require "rails_helper"
require "action_policy/rspec"

RSpec.describe AccountPolicy do
  let(:tenant)        { create(:tenant) }
  let(:other_tenant)  { create(:tenant) }
  let(:admin)         { create(:account, tenant: tenant, role: :admin) }
  let(:member)        { create(:account, tenant: tenant, role: :member) }
  let(:target)        { create(:account, tenant: tenant, role: :member) }
  let(:foreign)       { create(:account, tenant: other_tenant, role: :member) }

  describe "invite?" do
    subject { described_class.new(target, account: actor) }

    context "actor is admin in same tenant" do
      let(:actor) { admin }
      it { is_expected.to be_allowed_to(:invite?) }
    end

    context "actor is member in same tenant" do
      let(:actor) { member }
      it { is_expected.not_to be_allowed_to(:invite?) }
    end

    context "actor is admin in DIFFERENT tenant" do
      let(:actor) { create(:account, tenant: other_tenant, role: :admin) }
      let(:target) { admin }  # try to invite into someone else's tenant
      it { is_expected.not_to be_allowed_to(:invite?) }  # pre_check kills it
    end

    context "actor tries to remove self" do
      let(:actor) { admin }
      let(:target) { admin }
      it { is_expected.not_to be_allowed_to(:remove_member?) }
    end
  end
end
```

### Shared examples worth extracting

```ruby
# spec/support/policy_shared_examples.rb
RSpec.shared_examples "denies cross-tenant access" do |action|
  let(:record_in_other_tenant) { create(record_factory, tenant: create(:tenant)) }
  subject { described_class.new(record_in_other_tenant, account: actor) }
  it { is_expected.not_to be_allowed_to(action) }
end

RSpec.shared_examples "requires admin role" do |action|
  context "as member" do
    let(:actor) { create(:account, tenant: tenant, role: :member) }
    it { is_expected.not_to be_allowed_to(action) }
  end
  context "as admin" do
    let(:actor) { create(:account, tenant: tenant, role: :admin) }
    it { is_expected.to be_allowed_to(action) }
  end
end
```

### Request specs — the 404/403 contract

These are the **must-have** integration tests:

```ruby
# spec/requests/authz/notes_authz_spec.rb
RSpec.describe "Notes authorization", type: :request do
  include AuthHelpers  # existing in spec/support

  let(:tenant_a) { create(:tenant, slug: "tenant-a") }
  let(:tenant_b) { create(:tenant, slug: "tenant-b") }
  let(:admin_a)  { create(:account, tenant: tenant_a, role: :admin, verified: true) }
  let(:member_a) { create(:account, tenant: tenant_a, role: :member, verified: true) }

  describe "GET /notes/:id — cross-tenant returns 404, NOT 403" do
    before do
      sign_in_browser_as(member_a)
      # Stub Brain so the note's tenant_id is wired to tenant_b
      stub_brain_get_note(id: "abc", tenant_id: tenant_b.id, project_id: "p1")
    end

    it "redirects with NOT FOUND signal (no tenant existence leak)" do
      get "/notes/abc"
      expect(response).to redirect_to(projects_path)
      expect(flash[:alert]).to eq("Not found.")
      # CRITICAL: no different status, body, or flash text vs "truly doesn't exist"
    end
  end

  describe "PATCH /accounts/:id/role — member denied with 403" do
    # Pending controller exists; spec the policy directly until then.
  end
end
```

### How specs avoid RLS-vs-policy masking

The risk is real: an authz spec passes because *RLS* rejected the row, not because *policy* did. Two countermeasures:

1. **Policy specs run with no controller/GUC interaction.** They drive `AccountPolicy.new(record, account: actor).apply(:invite?)` directly. RLS is irrelevant — no DB read of `record` happens during the predicate evaluation; the in-memory record's `tenant_id` is what gets compared.

2. **Request specs that test cross-tenant must use *Brain stubs* with mismatched tenant_id**, not real AR records. RLS would filter an AR cross-tenant record to nil before the controller could even invoke `authorize!`, so we'd be testing the wrong rescue path. Brain stubs let us return a note hash whose `tenant_id` is `tenant_b.id` even though `current_tenant` is `tenant_a` — `BrainClient::NotFound` is suppressed (we stub a 200) so the request reaches the `authorize!` call and the policy `pre_check` fires.

3. **One dedicated spec for the in-tenant role denial** uses an AR record in `current_tenant` (RLS happy) and a member account to prove the 403 path is reachable independent of RLS:

```ruby
it "in-tenant member trying admin-only action gets 403" do
  sign_in_browser_as(member_a)
  target = create(:account, tenant: tenant_a)  # same tenant, RLS allows read
  patch "/accounts/#{target.id}/role", params: { role: "admin" }
  expect(response).to have_http_status(:forbidden)
end
```

### Spec helper additions

- `spec/support/auth_helpers.rb` already exists. Add `sign_in_browser_as(account)` if not present.
- New: `spec/support/brain_stubs/notes_stubs.rb` — helper for stubbing `get_note` with arbitrary tenant_id.
- New: `spec/policies/spec_helper_extensions.rb` requires `action_policy/rspec` once.

### Don't add

- A "test that `verify_authorized` raises if you forget" — this is action_policy's own test surface, not ours. We rely on the gem.
- Policy specs that exercise the entire `pre_check` cascade for every action of every policy. The `ApplicationPolicy#ensure_tenant_match` test exists once; subclasses inherit it and don't need to re-prove it. (One shared example asserting "every subclass denies cross-tenant" can cover the regression risk.)

## Recommendations (prioritized)

1. **Ship policies + `authorize!` calls + rescue split first.** (high impact, ~1 day) — covers acceptance criteria.
2. **Skip `verify_policy_scoped` entirely.** (high impact, zero effort) — avoids no-op-scope theater.
3. **`verify_authorized` enabled with explicit skip list.** (medium impact, ~2hr) — catches future omissions.
4. **Policy specs + 2-3 request specs per controller proving the 404/403 split.** (high impact, ~half-day) — the bead's acceptance bar.
5. **Defer `AccountPolicy` / `TenantPolicy` controller wiring** to the operator-console bead (ADR-005:885). Ship policies + specs only in this PR.

## Trade-offs

| Decision | Pros | Cons |
|---|---|---|
| `pre_check` for tenant-match | DRY; runs before all actions; can't be bypassed by a permissive subclass | `Tenant` model has to override (it's its own tenant); BrainResource structs must expose `tenant_id` |
| Per-action `authorize!` over before_action | Honest about Brain-backed resources; lookup ordering controls 404 vs 403 | More boilerplate per action; relies on `verify_authorized` to catch omissions |
| Split rescue by `pre_check` reason | Preserves both 404 (cross-tenant) and 403 (role) signals correctly | Couples rescue logic to internal `e.result.reasons` shape; if action_policy renames the API, we touch one place |
| Disable `verify_policy_scoped` | No no-op-scope theater; matches data-layer reality | Future AR-backed index that forgets `tenant_id` lacks Ruby-level guard (RLS still catches) |
| BrainResource structs | Gives policy a real `tenant_id` method; explicit contract | Light boilerplate at each Brain call site |

## References

- `ship/bird/Gemfile:27` — `action_policy` gem already present, unused
- `ship/bird/Gemfile.lock:4` — version 0.7.6
- `ship/bird/app/controllers/application_controller.rb:10` — `helper_method :current_tenant, :current_tenant_id, :current_account`
- `ship/bird/app/controllers/application_controller.rb:14-15` — `before_action :require_browser_account, :set_current_tenant`
- `ship/bird/app/controllers/application_controller.rb:45-51` — existing `ActsAsTenant::Errors::NoTenantSet` rescue (untouched)
- `ship/bird/app/controllers/application_controller.rb:57-71` — existing RLS `StatementInvalid` → 403 rescue (untouched; semantically different from policy 403)
- `ship/bird/app/controllers/application_controller.rb:89-107` — `set_current_tenant` writes `app.tenant_id` GUC
- `ship/bird/app/controllers/application_controller.rb:114-128` — `current_account`, `current_tenant`, `current_tenant_id` helpers
- `ship/bird/app/models/account.rb:20` — `acts_as_tenant :tenant`
- `ship/bird/app/models/account.rb:40` — `enum :role, { admin: 0, member: 1 }`
- `ship/bird/app/models/tenant.rb` — Tenant model (no `tenant_id` column on itself)
- `ship/bird/app/controllers/notes_controller.rb:14-27` — existing `BrainClient::NotFound` → redirect (already 404-equivalent for cross-tenant)
- `ship/bird/app/controllers/source_documents_controller.rb:42-58` — Brain pre-check pattern this design preserves
- `ship/bird/app/controllers/projects_controller.rb:195-199` — explicit `tenant_id:` filter on AR query (defense-in-depth example)
- `ship/bird/config/routes.rb` — no `Account` or `Tenant` routes exist yet (admin console deferred per ADR-005:885)
- `ship/bird/spec/rails_helper.rb:100-106` — GUC sync before every example
- `ship/bird/spec/support/rls_tenant_guc.rb:23-35` — GUC reset before example
- `ship/bird/spec/support/auth_helpers.rb` — existing sign-in helper for request specs
- `005-tenant-management.md:513-547` — §5B Option (admin/member two-role enum) — adopted
- `005-tenant-management.md:885-887` — this bead's exact scope statement
- `005-tenant-management.md:530-534` — `action_policy` rules reference both tenant match and role
