# Memory Index

- [feedback_finch_tenant_setup_around_order.md](feedback_finch_tenant_setup_around_order.md) — FinchTenantSetup must seed the finch row inside the around block before with_tenant; before-hooks run too late
- [feedback_acts_as_tenant_require_tenant_test.md](feedback_acts_as_tenant_require_tenant_test.md) — Don't relax require_tenant in test env; wrap specs via FinchTenantSetup or with_tenant/without_tenant blocks
- [feedback_shoulda_acts_as_tenant_matchers.md](feedback_shoulda_acts_as_tenant_matchers.md) — shoulda's belong_to(required:true) and validate_presence_of fight acts_as_tenant; assert reflection + validators_on directly
- [project_c9_tenant_isolation_pr113.md](project_c9_tenant_isolation_pr113.md) — C9-TenantIsolation PR #113 refactor pass on 2026-05-08: state of branch + cleanup decisions
