---
name: Don't relax require_tenant in test env
description: acts_as_tenant's require_tenant=true must run in every env including test; specs that need a no-tenant or alternate-tenant path use with_tenant/without_tenant blocks explicitly
type: feedback
---

When a GREEN agent hits factory failures with `NoTenantSet`, the convenient
fix is `config.require_tenant = !Rails.env.test?` in
`config/initializers/acts_as_tenant.rb`. Don't accept that. The guard is
load-bearing in production — relaxing it in test means the production
codepath isn't actually exercised by the spec suite, and the same factory
that "works in test" can write rows under the wrong tenant in prod.

**Why:** acts_as_tenant's auto-stamp + scope-required guard is exactly the
production-correctness invariant. If it's off in test, no one ever
discovers that a controller is missing a `set_current_tenant` call until
prod traffic exposes the cross-tenant write.

**How to apply:**
1. Keep `config.require_tenant = true` in the initializer.
2. Have FinchTenantSetup wrap each example in `with_tenant(finch)`.
3. Specs that need to exercise no-tenant or alternate-tenant nest their own
   `ActsAsTenant.with_tenant(...)` / `ActsAsTenant.without_tenant { ... }`.
4. There's a pin spec at `spec/initializers/acts_as_tenant_spec.rb` —
   if a future change re-relaxes it, that spec fails.
