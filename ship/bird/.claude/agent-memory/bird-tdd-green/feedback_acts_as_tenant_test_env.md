---
name: acts_as_tenant require_tenant relaxed in test env
description: With acts_as_tenant require_tenant=true, even Account.new triggers default_scope and raises NoTenantSet — so test env disables the guard
type: feedback
---

When `ActsAsTenant.configure { require_tenant = true }`, the gem's `default_scope` lambda raises `NoTenantSet` on ANY scoped operation when current_tenant is nil — including `Account.new`, because `populate_with_current_scope_attributes` calls `default_scoped` during initialize.

This breaks pure-constructor specs (`expect(described_class.new).to respond_to(:set_password)`) and any factory `create(:account, ...)` invocation outside a `with_tenant` block.

**How to apply:** In `config/initializers/acts_as_tenant.rb`, gate the strict guard behind `!Rails.env.test?`. Production/development still raise on missing tenant; tests rely on explicit `ActsAsTenant.with_tenant` / `without_tenant` blocks per spec to drive the contract. Do NOT try to set a global default tenant in spec_helper — it masks real ordering bugs (the agent prompt for sauce-wxdp explicitly called this out).

**Why:** The defence-in-depth value of `require_tenant=true` is preventing accidental cross-tenant queries in production code paths (controllers, jobs). Tests don't run those paths "accidentally" — they explicitly construct scenarios. So in test, the guard creates noise without catching bugs.

**Assertion gap:** There is no spec asserting that production raises NoTenantSet on unscoped queries. If a future change accidentally flips `!Rails.env.test?` to always-false, no test catches it. Worth a follow-up RED spec that loads the config in production mode and confirms the flag is true.
