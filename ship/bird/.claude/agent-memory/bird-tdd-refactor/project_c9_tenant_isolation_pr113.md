---
name: C9-TenantIsolation PR #113 refactor pass
description: 2026-05-08 refactor pass on the Account↔Tenant tenant-isolation work; details cleanups applied and known follow-ups
type: project
---

C9-TenantIsolation refactor pass completed 2026-05-08 on branch
`feature/sauce-wxdp-account-tenant`. Final state: 2160 examples,
0 failures, 2 pending; spec-quality verdict PASS.

**Why:** The GREEN agent shipped the feature but punted on spec edits
(TDD guard blocked them) and worked around `NoTenantSet` factory failures
by setting `config.require_tenant = !Rails.env.test?`. The refactor pass
restores the production-correct guard, wraps specs via FinchTenantSetup,
and adds typed-error + instance-state hygiene.

**How to apply:** When picking up follow-up work in this area, the
load-bearing changes from this pass are:
- `config/initializers/acts_as_tenant.rb` is `require_tenant = true` in
  every env. Don't re-relax it; the pin spec at
  `spec/initializers/acts_as_tenant_spec.rb` fails if you do.
- `FinchTenantSetup` is the production-correct way to give specs a tenant
  context. The seeding + ENV setup + `with_tenant(finch)` all live in one
  around block (order matters — see related feedback memory).
- `RodauthBrowser::FinchTenantMissing < StandardError` (was RuntimeError —
  that was the workaround for an old spec).
- Migration `20260507000001_add_tenant_to_accounts.rb` skips backfill on
  empty accounts table; uses `connection.quote` instead of the private
  `sanitize_sql_array`. Both fixes were needed for `db:migrate` to run on
  fresh test DBs.

**Known follow-ups (flagged for future cycles):**
- Contract 4 ("acts_as_tenant pathway") at
  `spec/requests/auth_rodauth_create_account_tenant_spec.rb` only covers
  the happy path where current_tenant=finch. A mutation that drops the
  `ActsAsTenant.current_tenant ||` from `RodauthBrowser#before_create_account`
  would be MISSED — the spec doesn't drive a request under a non-finch
  current_tenant. Strengthening would require either a request driven under
  an alternate tenant, or a non-finch signup pathway (open-signup readiness
  at `sauce-91b`).
