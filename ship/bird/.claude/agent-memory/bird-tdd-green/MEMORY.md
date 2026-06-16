# Memory Index

- [feedback_acts_as_tenant_override.md](feedback_acts_as_tenant_override.md) — When an explicit tenant_id must be honored over current_tenant, register before_validation AFTER `acts_as_tenant :tenant`
- [feedback_acts_as_tenant_test_env.md](feedback_acts_as_tenant_test_env.md) — acts_as_tenant `require_tenant=true` raises on `Account.new`; gate to `!Rails.env.test?` so tests can construct models freely
