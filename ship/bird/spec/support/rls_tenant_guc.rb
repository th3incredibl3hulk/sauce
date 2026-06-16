# frozen_string_literal: true

# RLS test infrastructure.
#
# Many specs run under bird_app (a non-superuser) and write to RLS-protected
# tables (source_documents, source_extractions). Without the per-session
# `app.tenant_id` GUC set, the policy fails closed and writes raise
# `PG::InsufficientPrivilege: row violates row-level security policy`.
#
# This support file does NOT add tenant scoping to the specs themselves —
# the existing tests intentionally exercise the model layer at a low
# granularity. It just keeps the GUC in lock-step with whatever tenant
# the test happens to be operating on (via the row's tenant_id) so RLS
# is satisfied without the spec having to know about it.
RSpec.configure do |config|
  # Before every example, clear the GUC so prior-example state can't leak.
  # The first model write inside the example will then push the GUC via
  # the TenantGucSync concern on SourceDocument / SourceExtraction.
  # Ordering dependency: specs that read before any write will see zero rows
  # because the GUC is cleared on entry. The GUC is re-populated only by the
  # first write, which triggers TenantGucSync. Spec authors should be aware
  # of this pattern when writing fixture-based assertions.
  config.before do
    if ActiveRecord::Base.connection_pool.connected?
      conn = ActiveRecord::Base.connection
      begin
        conn.execute("SELECT set_config('app.tenant_id', '', false)")
        # Clear the connection-level dedup cache (prevent cache-hit false negatives)
        conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        conn.instance_variable_set(:@bird_guc_dirty, false)
      rescue ActiveRecord::ConnectionNotEstablished
        Rails.logger.warn("[rls_tenant_guc] GUC reset skipped — connection not established")
      end
    end
  end

  # Clear ActsAsTenant.test_tenant after each example to prevent fixture state
  # from leaking to subsequent tests. The GUC is cleared by the before hook,
  # but ActsAsTenant.test_tenant itself persists across examples.
  config.after do
    ActsAsTenant.test_tenant = nil if ActsAsTenant.respond_to?(:test_tenant=)
  end
end
