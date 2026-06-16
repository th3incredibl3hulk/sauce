---
name: FinchTenantSetup tenant-seeding order
description: When wrapping each example in ActsAsTenant.with_tenant inside FinchTenantSetup, the finch row must be created inside the around block — not in a separate before block — or current_tenant binds to nil
type: feedback
---

If FinchTenantSetup uses both a `before` hook (find_or_create_by!) and an
`around` hook (with_tenant), the around runs first and `Tenant.find_by(slug:)`
returns nil because the before hook hasn't fired yet. The example then runs
under `with_tenant(nil)`, which behaves the same as no tenant — and with
`require_tenant=true` every Account write raises NoTenantSet.

**Why:** RSpec runs around hooks outermost; befores fire inside example.run.
The seed needs to happen before `with_tenant` is called.

**How to apply:** Collapse seeding + ENV setup + `with_tenant` into a single
`around` block. The pattern in `spec/support/finch_tenant_setup.rb`:

```ruby
base.around do |example|
  saved_secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
  ENV["BIRD_BRAIN_SHARED_SECRET"] = "test-secret"
  finch = Tenant.find_or_create_by!(slug: Tenant::FINCH_SLUG) do |t|
    t.id   = BrainStub::DEFAULT_TENANT_ID
    t.name = "Finch"
  end
  ActsAsTenant.with_tenant(finch) { example.run }
ensure
  ENV["BIRD_BRAIN_SHARED_SECRET"] = saved_secret
end
```
