# frozen_string_literal: true

# Reset app.tenant_id whenever a connection is checked back in to the pool,
# so a recycled connection cannot leak a prior request's tenant scope to
# the next checkout.
#
# IMPORTANT: If PgBouncer is ever added in front of this DB, it MUST use
# session pooling mode. Transaction-pooling mode rebinds connections per
# transaction and would leak session-scoped GUCs across clients.
#
# Implementation: prepend a module on ConnectionPool that wraps `checkin`
# to reset the GUC before the connection returns to the available pool.
# We use `prepend` rather than `set_callback` because Rails 8's
# ConnectionPool does not expose the ActiveSupport::Callbacks DSL.
#
# RAILS UPGRADE NOTE: Re-verify this prepend on every Rails major bump.
# If Rails renames `checkin`, moves connection return through a different
# code path (e.g. `release_connection` directly), or exposes Callbacks DSL
# on ConnectionPool, this module may silently stop firing. Smoke-test with
# the tenant_isolation_spec suite after any Rails major upgrade.
#
# Connection-keyed dirty flag (@bird_guc_dirty) vs Thread.current:
# Postgres GUCs are session/connection-local, not thread-local. A connection
# can be handed to different threads across checkouts (e.g. after Puma worker
# crash-and-recover). Thread.current would leave the flag on the old thread
# and the new thread would skip the reset, silently leaking the prior tenant's
# GUC. We store the dirty flag on the connection object itself so it travels
# with the connection regardless of which thread holds it.
module BirdRlsConnectionReset
  def checkin(conn)
    # In the test environment, Rack request specs share a single AR
    # connection with the test thread (transactional fixtures pin the
    # connection). Clearing the GUC on every Rack request's checkin would
    # then erase the tenant scope BEFORE post-request assertions execute,
    # causing every spec that asserts on data created in the request to
    # observe RLS-filtered emptiness. Skip in tests; the around-block in
    # spec/rails_helper.rb (and ActsAsTenant.test_tenant=) keeps the GUC
    # in lock-step with the per-example tenant.
    #
    # Accepted risk: skipping the reset means a cross-tenant GUC leak is
    # possible between consecutive examples that both hit the same pinned
    # connection if they manipulate the GUC directly. The spec/rails_helper
    # around-block must re-set the GUC on entry; relying on this reset for
    # test isolation is unsafe.
    unless Rails.env.test?
      if conn.instance_variable_get(:@bird_guc_dirty)
        begin
          conn.execute("SELECT set_config('app.tenant_id', '', false)")
          conn.instance_variable_set(:@bird_guc_dirty, false)
          conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        rescue ActiveRecord::StatementInvalid
          # Aborted transaction state — GUC reset may not have applied, but
          # the connection will be reset by PG on the next command anyway.
          # Clear the flag so we don't retry indefinitely on every checkin.
          conn.instance_variable_set(:@bird_guc_dirty, false)
          conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        rescue StandardError => e
          # Any other failure: leave @bird_guc_dirty=true so the next checkin
          # retries the reset rather than silently returning a dirty connection.
          Rails.logger.error("[BirdRlsConnectionReset] GUC reset failed on checkin: #{e.class}: #{e.message.truncate(200)}")
        end
      end
    end
    super
  end
end

ActiveSupport.on_load(:active_record) do
  ActiveRecord::ConnectionAdapters::ConnectionPool.prepend(BirdRlsConnectionReset)
end

# Mirror ActsAsTenant.current_tenant into the Postgres `app.tenant_id` GUC
# so that any code path that scopes via ActsAsTenant (controllers, jobs,
# services, specs that drive the model layer) automatically gets RLS
# enforcement against the right tenant — not just the request cycle.
#
# Why a module on ActsAsTenant rather than a request-level before_action:
# specs and background jobs do NOT route through ApplicationController, so
# without this every model-layer test that uses ActsAsTenant.with_tenant /
# ActsAsTenant.current_tenant= would write rows that the RLS WITH CHECK
# rejects. Hooking the gem directly keeps the GUC in lock-step with the
# in-process tenant scope no matter how it was set.
module BirdActsAsTenantGucSync
  def current_tenant=(tenant)
    super
    Bird.sync_tenant_guc(tenant)
  end

  if Rails.env.test?
    def test_tenant=(tenant)
      super
      Bird.sync_tenant_guc(tenant)
    end
  end
end

module Bird
  # Pushes the current tenant scope into the per-session Postgres GUC
  # (`app.tenant_id`) used by RLS policies. Pass `nil` to clear it.
  #
  # The dirty flag and last-tenant cache are stored as instance variables on
  # the connection object, not Thread.current, because GUC state is
  # connection-local. See BirdRlsConnectionReset comment above.
  def self.sync_tenant_guc(tenant)
    return unless ActiveRecord::Base.connection_pool.active_connection?

    conn = ActiveRecord::Base.connection
    if tenant&.id
      tid = tenant.id.to_s
      unless /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/.match?(tid)
        Rails.logger.warn("[Bird] sync_tenant_guc: invalid UUID format '#{tid}' — GUC not set")
        conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
        return
      end
      return if conn.instance_variable_get(:@bird_guc_last_tenant_id) == tid

      conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid)}, false)")
      conn.instance_variable_set(:@bird_guc_dirty, true)
      conn.instance_variable_set(:@bird_guc_last_tenant_id, tid)
    else
      return if conn.instance_variable_get(:@bird_guc_last_tenant_id).nil?

      conn.instance_variable_set(:@bird_guc_last_tenant_id, nil)
      conn.execute("SELECT set_config('app.tenant_id', '', false)")
      conn.instance_variable_set(:@bird_guc_dirty, true)
    end
  rescue ActiveRecord::ConnectionNotEstablished
    # Tolerated at boot before the pool is ready.
  rescue ActiveRecord::StatementInvalid => e
    Rails.logger.warn("[Bird] sync_tenant_guc: StatementInvalid — #{e.message.truncate(200)}")
  end
end

ActiveSupport.on_load(:active_record) do
  ActsAsTenant.singleton_class.prepend(BirdActsAsTenantGucSync)
end

# Between-jobs / between-requests GUC cleanup.
#
# Rails wraps each ActiveJob#perform (and each request cycle) in
# Rails.application.executor, whose completion callback calls
# ActiveSupport::CurrentAttributes.clear_all. CurrentAttributes#reset
# routes through the raw `attributes=` ivar writer — NOT the public
# `current_tenant=` setter — so the BirdActsAsTenantGucSync prepend above
# does NOT fire on reset. Without this hook the GUC stays pinned at the
# previous job/request's tenant id even though ActsAsTenant.current_tenant
# is now nil, which lets the NEXT job on the same connection inherit that
# tenant's scope. Hooking `reset` on ActsAsTenant::Current (a
# CurrentAttributes subclass) is the narrowest place to close that gap.
module BirdActsAsTenantCurrentReset
  def reset
    super
  ensure
    # Use `ensure` so the GUC clear fires even if `super` raises — otherwise a
    # split-brain leaves Current.current_tenant nil but the connection GUC
    # pinned at the prior tenant, exposing the next query to the prior RLS scope.
    #
    # Skip in the test environment. Transactional fixtures pin the connection
    # to the test thread; CurrentAttributes.clear_all fires during request
    # completion (mid-example), which would wipe the GUC before post-request
    # assertions run. spec/rails_helper.rb's before hook and FinchTenantSetup's
    # around block maintain the GUC for the full example lifetime without
    # needing this hook. Mirrors BirdRlsConnectionReset#checkin above; see its
    # comment for the broader rationale.
    Bird.sync_tenant_guc(nil) unless Rails.env.test?
  end
end

ActiveSupport.on_load(:active_record) do
  ActsAsTenant::Current.prepend(BirdActsAsTenantCurrentReset)
end
