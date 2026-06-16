# sauce-3ldq — Eng Review of `action_policy` Wiring Design

**Reviewer:** eng-reviewer
**Plan under review:** `ship/docs/plans/sauce-3ldq-architect.md`
**Verified against:** worktree `/Users/connor.savage/collibra/sauce-3ldq`, `feature/sauce-3ldq-action-policy` on top of `feature/tenant-management`.

---

## Verdict

**SEND BACK TO ARCHITECT** for one load-bearing correction (Must-fix #1) plus a handful of smaller fixes. The high-level shape — `ApplicationPolicy` with a tenant-match guard, per-action `authorize!`, `verify_authorized` on, `verify_policy_scoped` off, three test layers — is sound and aligns with the codebase. The rescue-split mechanism that anchors the 404-vs-403 acceptance criterion is wired to an action_policy API that does not behave the way the architect believes. That has to be fixed before the TDD chain starts or the chain will be writing tests against a contract the implementation cannot satisfy.

---

## Must-fix before TDD chain starts

### 1. The `e.result.reasons.details` rescue-split DOES NOT WORK. The 404-vs-403 mechanism must be redesigned.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §3, lines 213-224. **Severity: blocking.**

The plan splits the rescue with:

```ruby
if e.result.reasons.details.values.flatten.include?(:ensure_tenant_match) ||
   e.result.reasons.details.values.flatten.include?(:ensure_same_tenant)
  render_not_found_for_cross_tenant
else
  render_forbidden
end
```

This assumes `pre_check` failures register the pre_check method name in `result.reasons.details`. **They do not, in action_policy 0.7.6.** Confirmed by reading the gem:

- `lib/action_policy/policy/pre_check.rb` — `run_pre_checks` calls `check.call(self)`, which invokes the named method on the policy. The pre_check name is **never passed to `deny!`** and is **never recorded anywhere on the result**. It's purely a registration identifier used for `only:`/`except:` filtering.
- `lib/action_policy/policy/core.rb` — `deny!` is `result&.load(false); throw :policy_fulfilled`. No reason tagging.
- `lib/action_policy/policy/reasons.rb` — `FailureReasons#add(policy, rule, details)` is called **only** from the `allowed_to?` / `check?` cross-policy machinery (`if res.fail? && result&.reasons; result.reasons.add(policy, rule, res.details); end`). A pre_check denying does not go through that path. The `details` hash shape `{ policy_identifier => [rule_symbols] }` records the *rule* being checked (`:show?`, `:update?`), never the pre_check method name.

Net effect of shipping the design as written: every `ActionPolicy::Unauthorized` falls into the `else` branch and renders 403. The cross-tenant probe channel that the bead spec explicitly requires to be 404 leaks tenant existence via the 403/404 status difference. The acceptance criterion is silently violated, and the request specs will pass against the design because they'll be written to assert what was implemented.

**Recommended fix — `details:` keyword on `deny!`:** action_policy *does* let `deny!` attach a details hash to the rule's failure record, but only via `allowed_to?` / `check?`. The clean pattern for "tag the failure cause" is:

**Option A (preferred): use `check?`/`allowed_to?` from each rule, not `pre_check`.** Recast `ensure_tenant_match` as a separate rule method that policies invoke. This is invasive and removes the DRY win of `pre_check`.

**Option B (less invasive, recommended): inspect the failed *rule* name plus a per-policy "is the record cross-tenant" predicate computed on the rescue side.** The rescue has the controller's record (we pass it explicitly to `authorize!`) and `current_account`; do the comparison there:

```ruby
rescue_from ActionPolicy::Unauthorized do |e|
  if cross_tenant_failure?(e)
    render_not_found_for_cross_tenant
  else
    render_forbidden
  end
end

# Compares the authorized record's tenant_id (if any) against
# current_account.tenant_id. This is the source of truth the pre_check used.
def cross_tenant_failure?(e)
  record = e.policy&.record
  return false if record.nil?
  return false unless record.respond_to?(:tenant_id) && record.tenant_id.present?
  record.tenant_id != current_account&.tenant_id
end
```

`e.policy` IS part of action_policy's public Unauthorized API (`ActionPolicy::Unauthorized.new(policy, rule)` — verified in `lib/action_policy/behaviours/policy_for.rb` / `unauthorized.rb`). The `TenantPolicy` case is handled by extending the predicate to also check `record.is_a?(Tenant) && record.id != current_account.tenant_id`.

**Option C (closest to architect's intent): pass the pre_check name explicitly into reasons.** Inside each pre_check, do `result.reasons.add(self.class, :ensure_tenant_match)` before `deny!`. This is fragile (couples to internal `result.reasons` API) and was not the design as written; not recommended.

Pick B. Document the choice in `ApplicationController`. The TDD chain can write a fixture-style spec that asserts cross-tenant authorize on a record with a mismatched `tenant_id` returns 404 and an in-tenant role denial returns 403 — both pass cleanly against B.

### 2. `verify_authorized` skip-list class-equality is fragile and at least one entry is wrong.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §2, lines 152-155. **Severity: high.**

```ruby
self.class.in?([HealthzController, McpProxyController, RodauthController, HomeController, WhoamiController])
```

Problems:

- `RodauthController#noop` (`ship/bird/app/controllers/rodauth_controller.rb:30-33`) **raises unconditionally** because rodauth middleware intercepts these paths. Including it in the skip list is fine but the rationale "rodauth noop routes" is correct only because the action never actually executes — not because the controller is intentionally unauthorizing.
- `HomeController#index` (`ship/bird/app/controllers/home_controller.rb`) just renders `HomeView`. The root route is `redirect("/projects")` per `config/routes.rb:70`, so `HomeController#index` is **never hit** in normal browser flow. Either remove the unused controller or leave it on the skip list, but the rationale "endpoints that legitimately have nothing to authorize" is post-hoc. Confirm this controller is actually wired anywhere; if not, drop it from the skip list and delete the controller in a follow-up.
- `WhoamiController` (`ship/bird/app/controllers/whoami_controller.rb`) gates with `rodauth.require_oauth_authorization("mcp")` — same pattern as `McpProxyController`. Fine to skip; the OAuth scope IS the authorization. Document it the same way.
- **Class-equality (`self.class.in?([...])`) breaks any subclassing.** Today there is no subclassing among these controllers, but a future `Api::HealthzController < HealthzController` would silently fail `verify_authorized`. Cheap fix: use `is_a?` against each, or — better — declare `skip_verify_authorized` on each individual controller via `verify_authorized unless: -> { ... }` configured per-controller, or use action_policy's own `skip_verify_authorized!` macro at the subclass level. Per-controller `skip_verify_authorized!` is the action_policy-idiomatic pattern; the global allow-list in `ApplicationController` is doing work that the gem already does.
- **`Rails::HealthController` (`/up`)** also exists per `routes.rb:6` (`get "up" => "rails/health#show"`). That controller doesn't inherit from `ApplicationController`, so it won't run `verify_authorized`. Verify this assumption before merging — if Rails 8's `Rails::HealthController` ever inherits from `ApplicationController` in a future Rails minor, `/up` starts 500ing.

**Concrete fix:**

```ruby
# In each of HealthzController, McpProxyController, RodauthController,
# WhoamiController (and HomeController if it's still wired):
skip_verify_authorized
```

Drop the allow-list from `ApplicationController`. This is the gem's intended idiom and eliminates the class-equality footgun.

### 3. The architect's `BrainResource::Note` struct nested in a module will **not** route to `BrainResource::NotePolicy`.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §2, lines 176-189. **Severity: medium.**

action_policy resolves the policy class from `record.policy_class` or `"#{record.class.name}Policy".safe_constantize`. With `BrainResource::Note = Struct.new(...)`, `record.class.name == "BrainResource::Note"`, so action_policy will look for `BrainResource::NotePolicy`. The architect's policy tree is at top level (`NotePolicy`, not `BrainResource::NotePolicy`). Either:

- Define the policies under the same module (`module BrainResource; class NotePolicy ...; end; end`), or
- Pass the policy explicitly at the call site: `authorize! brain_note, to: :show?, with: NotePolicy`, or
- Define a `policy_class` class method on each struct returning the top-level policy.

The third option is the smallest diff:

```ruby
module BrainResource
  class Note < Struct.new(:id, :tenant_id, :project_id, keyword_init: true)
    def self.policy_class = ::NotePolicy
  end
end
```

This is mechanical, but it must be in the plan so the TDD chain doesn't write specs that fail on policy lookup and then "fix forward" by renaming the policies into the module.

### 4. `SourceDocumentsController#create` already does the cross-tenant pre-check at the Brain layer — calling `authorize!` after the Brain check is redundant for the cross-tenant arm and adds nothing.

**File:** `ship/bird/app/controllers/source_documents_controller.rb:42-58`. **Severity: medium (correctness/clarity, not blocking).**

The architect's table says `SourceDocumentsController#create` needs two authorize calls (upload permission + project access). Read the controller: Brain's `get_project` already returns 404 for cross-tenant projects (the comment at lines 38-41 makes this explicit). The only thing a `ProjectPolicy#upload?` rule adds today is a future role gate. **There is no current role gate** — any member can upload. So an `authorize! Project, to: :upload?` at the head would be enforcing `true`, satisfying `verify_authorized`, and doing nothing else.

That's fine — it's a placeholder for the future role gate, and `verify_authorized` will scream when someone removes it. But the plan should state explicitly: "We add the `authorize!` call as a `verify_authorized` hook even when the policy currently returns `true`; the role gate lands later." Otherwise reviewers see redundant code and delete it.

Also: the architect's "Two authorize calls" instruction (upload permission AND project access) needs to enumerate which subject feeds which call. The current draft is ambiguous. Concretely:

```ruby
project = brain_client.get_project(project_id)  # may 404 cross-tenant
authorize! BrainResource::Project.new(id: project.fetch("id"), tenant_id: project.fetch("tenant_id")), to: :upload_documents?
```

One call, one subject. Don't introduce a second one for an "upload class" pseudo-resource.

### 5. The `pre_check :ensure_tenant_match` predicate is wrong for AR records loaded under RLS.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §1, lines 53-60. **Severity: medium.**

```ruby
return unless record.respond_to?(:tenant_id) && record.tenant_id.present?
deny! unless record.tenant_id == account.tenant_id
```

Type-confusion risk the user explicitly asked about: `tenant_id` is a `uuid` column in Postgres, comes back from AR as a `String` instance. `account.tenant_id` is also a `String`. Same type, fine. **But** `BrainResource::Note.new(tenant_id: @note["tenant_id"])` will be whatever Brain returns — typically a string, but if Brain ever emits a UUID-typed JSON column without stringification or with different case-folding (Postgres uppercase vs lowercase hex), `==` will be `false` and an in-tenant request would get spuriously denied → routed to your 404 branch → user sees "Not found" for a record they own.

**Fix:** normalize before compare:

```ruby
deny! unless record.tenant_id.to_s.downcase == account.tenant_id.to_s.downcase
```

UUIDs are case-insensitive per RFC 4122; Postgres normalizes to lowercase on write but Brain handlers may or may not. Cheap insurance.

Related: `account.tenant_id` is computed via the `acts_as_tenant :tenant` association and the `tenant_id` column on `accounts`. That column has `validates :tenant_id, presence: true` (`account.rb:37`). Safe to call directly; no nil branch needed.

---

## Should-fix during TDD chain

### 6. Spec factory naming: the architect's request-spec snippet uses `create(:account, ..., verified: true)`.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §5, line 386. **Severity: low.**

The actual factory is `status: :verified` (see `spec/factories/accounts.rb:14`). `verified: true` would either be ignored (no such attribute) or raise. Trivial; the TDD chain will catch on first run.

### 7. `policy_scope` decision should call out the `SourceDocument` AR query on `projects_controller.rb:195-199` as the canonical "we already scope by tenant_id at the call site" case worth one explanatory comment.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §4. **Severity: low.**

The architect already references this line but the rationale needs to be promoted: it's the **one** AR-relation query in the changed-surface that takes `tenant_id` as a `where` clause. Add a comment at `projects_controller.rb:195-199` along the lines of "explicit tenant_id filter is defense-in-depth over RLS; we deliberately do not introduce `policy_scope` here — see ApplicationController for the rationale." Forward-link both directions.

### 8. Document the precedence ordering of `rescue_from` declarations.

**File:** `ship/bird/app/controllers/application_controller.rb` lines 27, 36, 40, 45, 57, 77. **Severity: low.**

Rails `rescue_from` matches in **reverse declaration order** (last declared wins for the first matching ancestor). The new `rescue_from ActionPolicy::Unauthorized` should be declared **after** the existing rescues so it doesn't accidentally shadow them — and crucially, `ActionPolicy::Unauthorized < StandardError` is unrelated to `ActsAsTenant::Errors::NoTenantSet` and `ActiveRecord::StatementInvalid`, so there's no genuine collision. But the TDD chain should add a comment block at the rescue declaration making the ordering intent explicit, because the file is becoming load-bearing.

Side note: `ActsAsTenant::Errors::NoTenantSet` fires from `set_current_tenant` (a `before_action`) before any policy code runs, and `ActiveRecord::StatementInvalid` fires from DB writes which happen inside actions. Both are orthogonal to the policy rescue — fine.

### 9. Policy specs need a shared example asserting **every** subclass inherits the `pre_check :ensure_tenant_match`.

**File:** `ship/docs/plans/sauce-3ldq-architect.md` §5, line 438. **Severity: low.**

The architect already mentions this; promote it to a concrete spec file (`spec/policies/cross_tenant_shared_spec.rb`) that iterates over the policy classes and asserts each denies a cross-tenant record on its declared rules. Otherwise a future policy class that forgets to inherit from `ApplicationPolicy` (or overrides `ensure_tenant_match` to a no-op) silently breaks defense-in-depth and only the once-per-class `ensure_tenant_match` test would catch it — easy to skip.

### 10. The plan's claim "no `Tenant` controller and no `Account` controller in the tree yet" is correct (verified against `config/routes.rb:25-34, 52-60`), so `AccountPolicy` and `TenantPolicy` ship as code with specs but no controller wiring.

Make this explicit in the implementation checklist so the TDD chain doesn't go looking for routes to wire. The chain delivers: policy classes + policy specs only for `AccountPolicy` and `TenantPolicy`; full policy + `authorize!` + request specs for `ProjectPolicy`, `NotePolicy`, `SourceDocumentPolicy`, `McpServerPolicy`.

---

## Nice-to-have / followups

### 11. `Projects::McpLogsController` is missing from the architect's `authorize!` table.

The plan lists `Projects::McpServersController` but not `Projects::McpLogsController` (`ship/bird/app/controllers/projects/mcp_logs_controller.rb`). It has `index` and `show` actions hitting Brain. Either add `McpLogPolicy` with `index?`/`show?` returning `true` for any member, or put `McpLogsController` on the skip list with a rationale ("read-only, member-level, Brain enforces tenant scope"). Don't leave it silently failing `verify_authorized` once the gate flips on.

### 12. `Project` does not have an AR model — confirm.

The architect's `BrainResource::Project` struct implies Project is Brain-only. Verify there's no `app/models/project.rb` colliding with the struct's eventual policy lookup. (Quick check: there isn't one; `find` shows only `Account`, `SourceDocument`, `SourceExtraction`, `Tenant` models. Good.)

### 13. Rollback risk

Low. Policies are additive; reverting is `git revert`. The two ways this could go wrong in production:

- `verify_authorized` enabled in production by default would turn a forgotten `authorize!` into a 500. The architect doesn't say which environments enable it. Recommendation: enable in dev + test only; in production, log a warning instead. Pattern:

```ruby
verify_authorized unless: -> { Rails.env.production? || skip_verify_authorized? }
```

- The 404-vs-403 rescue split: if Must-fix #1 is implemented wrong and **every** authorization failure renders 404 (or every one renders 403), the impact is user-visible immediately (admins can't admin, or cross-tenant probes leak status). Mitigation: ship behind no flag — it's small enough to verify in staging by running the request specs against staging Brain stubs. The bead's acceptance criteria are the smoke test.

### 14. Document the cross-tenant probe contract in `005-tenant-management.md`.

The "cross-tenant returns 404, in-tenant role denial returns 403" rule lives implicitly in the bead spec and explicitly in the request specs. Promote it to the ADR so future controllers added outside this PR know the contract.

---

## Verified claims (architect statements I spot-checked and confirmed)

- `action_policy 0.7.6` in `Gemfile.lock` (line 4). Confirmed via grep.
- No `ActionPolicy` usage anywhere in `ship/bird/` (`grep -rn ActionPolicy ship/bird` returns zero hits). Greenfield.
- `Account` has `enum :role, { admin: 0, member: 1 }` (`account.rb:40`).
- `Account` calls `acts_as_tenant :tenant` (`account.rb:20`).
- `ApplicationController` exposes `current_account`, `current_tenant`, `current_tenant_id` as helpers (`application_controller.rb:10, 114-128`).
- `ApplicationController` rescues `ActsAsTenant::Errors::NoTenantSet` (line 45) and `ActiveRecord::StatementInvalid` (line 57).
- `set_current_tenant` writes the GUC via `set_config('app.tenant_id', ...)` (`application_controller.rb:89-107`).
- `spec/rails_helper.rb:100-106` syncs the GUC before every example.
- No `Tenant` or `Account` controllers exist; no routes for them in `config/routes.rb`.
- `NotesController#show` rescues `BrainClient::NotFound` → redirect to projects (`notes_controller.rb:17-19`). Cross-tenant Brain calls already surface as `NotFound`.
- `SourceDocumentsController#create` does pre-check `get_project` for cross-tenant (`source_documents_controller.rb:42-58`).
- `ProjectsController#fetch_upload_batch_skips` filters by `tenant_id:` explicitly (`projects_controller.rb:195-199`).
- All five controllers on the architect's skip-list exist: `HealthzController`, `McpProxyController`, `RodauthController`, `HomeController`, `WhoamiController`.

## Disputed claims (architect statements I could not verify or that are wrong)

- **`e.result.reasons.details.values.flatten.include?(:ensure_tenant_match)` will tag pre_check failures by method name.** Wrong — pre_check denials do not register reasons. See Must-fix #1.
- "**action_policy matches `record.class.name + 'Policy'`**" — true, but the architect's struct is namespaced `BrainResource::Note` while the policies are top-level `NotePolicy`. Mismatch. See Must-fix #3.
- The spec snippet's `verified: true` attribute on `:account` factory — factory uses `status: :verified`. See Should-fix #6.
- "**`HomeController` legitimately has nothing to authorize**" — `HomeController` is unrouted in `config/routes.rb` (root redirects to `/projects` per line 70). Either delete it or document it as dead code. See Must-fix #2.
- "**`pre_check` is action_policy's native idiom for [tenant isolation]**" — true that pre_check is the native idiom for "run a check before every rule," but the design also depends on identifying *which* pre_check denied, and that is not part of the idiom (see Must-fix #1).

---

## Summary action list for the TDD chain (after architect addresses Must-fix items)

1. Implement the rescue-split using the `e.policy.record` predicate approach (Must-fix #1).
2. Replace the class-equality allow-list with per-controller `skip_verify_authorized` declarations (Must-fix #2).
3. Add `policy_class` class method to each `BrainResource::*` struct or move policies into the module (Must-fix #3).
4. Single `authorize!` call per Brain-backed controller action with the project/note/etc. as subject (Must-fix #4).
5. Normalize UUID compare in `ensure_tenant_match` with `.to_s.downcase` (Must-fix #5).
6. Three test layers as the architect described, with the shared `cross_tenant_shared_spec.rb` (Should-fix #9) and factory fix (Should-fix #6).
7. Add `Projects::McpLogsController` to the policy plan (followup #11).
8. Disable `verify_authorized` in production, log-only (followup #13).
