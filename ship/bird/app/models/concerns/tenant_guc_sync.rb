# frozen_string_literal: true

# TenantGucSync — keeps the Postgres `app.tenant_id` GUC aligned with the
# row's tenant_id around save and reload, so tenant-scoped models can be
# created and queried from any in-process context (controllers, jobs,
# services, specs) without each caller having to remember to set the GUC.
#
# Why a model-level concern rather than relying solely on the request-cycle
# before_action: many code paths (background jobs, demo bootstrap, raw
# specs that bypass ActsAsTenant.with_tenant) don't go through
# ApplicationController. Without this, the RLS WITH CHECK policy would
# reject those legitimate writes. The concern sets the GUC defensively
# from the row itself, which is the only correct value at insert/update
# time anyway.
module TenantGucSync
  extend ActiveSupport::Concern

  included do
    before_save :sync_tenant_guc_for_save
  end

  private

  # Sync the row's tenant_id into the Postgres `app.tenant_id` GUC so the
  # RLS WITH CHECK policy will accept the impending INSERT/UPDATE.
  #
  # Behavior contract:
  #
  #   * Malformed tenant_id (non-UUID) emits a `[Bird]`-prefixed warn
  #     and returns without touching the GUC.
  #
  #   * When an in-process tenant scope is already set
  #     (`ActsAsTenant.current_tenant` in prod / `test_tenant` in test), the
  #     scope-entry GUC sync (BirdActsAsTenantGucSync) already aligned the
  #     GUC with that scope. Clobbering it here would leave the GUC pointing
  #     at the row's tenant after the save, leaking into surrounding code that
  #     still believes it's operating under the original scope. Callers that
  #     need to write a row for a different tenant while a scope is active must
  #     prime the GUC themselves (e.g. the source_documents factory does this
  #     when the tenant isn't in the DB).
  #
  #   * Connection-keyed dedup cache (`@bird_guc_last_tenant_id`) skips
  #     redundant set_config round-trips. Bulk saves of N rows for one tenant
  #     issue at most one set_config, not N.
  #
  #   The concern fires defensively when there is NO scope (background jobs,
  #   demo bootstrap, raw model-layer specs) — that is its core purpose.
  def sync_tenant_guc_for_save
    return unless respond_to?(:tenant_id)

    tid = self.tenant_id
    # Postgres' UUID column type silently coerces malformed strings to nil
    # at attribute-write time, so `self.tenant_id` alone cannot tell us
    # whether a caller assigned garbage. Pull the pre-cast value and surface
    # the misconfiguration loudly when it was set but failed to coerce.
    raw = respond_to?(:read_attribute_before_type_cast) ? read_attribute_before_type_cast(:tenant_id) : nil
    if tid.blank?
      if raw.present? && raw.is_a?(String)
        Rails.logger.warn(
          "[Bird] TenantGucSync: invalid UUID format '#{raw}' on " \
            "#{self.class.name}##{respond_to?(:id) ? id : '?'} — GUC not set"
        )
      end
      return
    end

    tid_str = tid.to_s
    unless /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/.match?(tid_str)
      Rails.logger.warn(
        "[Bird] TenantGucSync: invalid UUID format '#{tid_str}' on " \
          "#{self.class.name}##{respond_to?(:id) ? id : '?'} — GUC not set"
      )
      return
    end

    # An in-process scope owns the GUC. Don't fight it.
    return if scope_tenant_set?

    # Cache key (`@bird_guc_last_tenant_id`) and dirty flag
    # (`@bird_guc_dirty`) are shared with `Bird.sync_tenant_guc` (see
    # config/initializers/rls_connection_reset.rb) and with
    # `BirdRlsConnectionReset#checkin`, all keyed on the same connection
    # object. Whichever path most recently set the GUC primes the cache;
    # subsequent calls from any path short-circuit on a cache hit.
    conn = self.class.connection
    return if conn.instance_variable_get(:@bird_guc_last_tenant_id) == tid_str

    conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid_str)}, false)")
    conn.instance_variable_set(:@bird_guc_dirty, true)
    conn.instance_variable_set(:@bird_guc_last_tenant_id, tid_str)
  end

  def scope_tenant_set?
    return true if ActsAsTenant.respond_to?(:current_tenant) && ActsAsTenant.current_tenant
    Rails.env.test? && ActsAsTenant.respond_to?(:test_tenant) && ActsAsTenant.test_tenant
  end
end
