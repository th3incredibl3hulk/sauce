---
name: acts_as_tenant before_validation override pattern
description: How to honor an explicit tenant_id without acts_as_tenant overwriting it via current_tenant
type: feedback
---

acts_as_tenant 1.0.1 installs a `before_validation on: :create` callback that
unconditionally writes `tenant_id = ActsAsTenant.current_tenant.id` for non-
polymorphic models. To preserve a caller's explicit tenant_id, register a
SECOND `before_validation` AFTER `acts_as_tenant :tenant` that restores the
caller's value. Capture the pre-existing value in a `before_validation`
registered BEFORE `acts_as_tenant :tenant` (use `attr_accessor` for the slot).

**Why:** acts_as_tenant's hook is non-conditional — it does not check
`tenant_id.nil?`. Silent rewrite is a cross-tenant write-leak boundary
issue; the model must defend its callers' intent.

**How to apply:** Any tenant-scoped model where callers may pass
`tenant_id:` (e.g. fixtures, admin tooling, cross-tenant migrations).
The same pattern fits `Account` and any future multi-tenant model in Bird.

Source for gem behavior:
`acts_as_tenant-1.0.1/lib/acts_as_tenant/model_extensions.rb:46`.
