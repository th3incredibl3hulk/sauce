# frozen_string_literal: true

class ApplicationJob < ActiveJob::Base
  class MissingTenantError < StandardError; end

  UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  # Permanent failure: jobs enqueued without resolvable tenant context are
  # programming errors. discard_on tells Solid Queue not to retry.
  #
  # SUBCLASS WARNING — fragile invariant:
  # ActiveSupport::Rescuable searches `rescue_handlers.reverse_each` (last
  # registered wins). Any subclass that declares `rescue_from StandardError`
  # in its class body AFTER inheritance shadows this discard_on, because
  # MissingTenantError IS-A StandardError. The subclass MUST re-register
  # `discard_on MissingTenantError` AFTER the rescue_from to restore the
  # no-retry guarantee. SourceDocumentExtractionJob does this; see its
  # class-body comment for the rationale. An `inherited` hook cannot fix
  # this generally because `inherited` fires BEFORE the subclass body runs,
  # so any hook-added discard_on lands first and is still shadowed.
  discard_on MissingTenantError

  around_perform :wrap_in_tenant_context

  def wrap_in_tenant_context
    tenant = tenant_for_perform
    raise MissingTenantError, "#{self.class} requires tenant context (RLS-protected)" if tenant.nil?

    tid = tenant.id.to_s
    conn = ActiveRecord::Base.connection
    @_previous_tenant_guc = conn.select_value("SELECT current_setting('app.tenant_id', true)")
    conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid)}, false)")

    ActsAsTenant.with_tenant(tenant) { yield }
  ensure
    restore = @_previous_tenant_guc.presence || ""
    conn&.execute("SELECT set_config('app.tenant_id', #{conn&.quote(restore)}, false)")
  end

  def tenant_for_perform
    explicit = arguments_tenant_id
    if explicit.present?
      tid = explicit.to_s
      # Reject non-UUID kwargs up-front so we raise MissingTenantError
      # instead of letting Postgres raise StatementInvalid from Tenant.find.
      raise MissingTenantError, "#{self.class} tenant_id kwarg is malformed" unless UUID_FORMAT.match?(tid)

      # Short-circuit: if the ambient tenant is already loaded and matches the
      # kwarg, skip the DB round-trip. ActsAsTenant::ActiveJobExtensions IS
      # active in Bird — the gem auto-prepends it onto ActiveJob::Base via
      # ActiveSupport.on_load(:active_job) (acts_as_tenant lib/acts_as_tenant.rb:165).
      # Its `deserialize` resolves the serialized tenant GlobalID and sets
      # ActsAsTenant.current_tenant BEFORE around_perform runs, so on the kwarg
      # path the ambient tenant is typically already populated and equal to the
      # kwarg-supplied UUID. This guard fires on the normal SDE job path.
      # Explicit `tenant_id:` kwargs are still preferred for new jobs because
      # the resolver path is deterministic and auditable (the kwarg short-circuits
      # any reliance on enqueuer-context resolution).
      existing = ActsAsTenant.current_tenant
      return existing if existing && existing.id.to_s == tid

      return Tenant.find(tid)
    end

    ActsAsTenant.current_tenant
  end

  private

  # Only treat the trailing Hash as a tenant-bearing kwargs hash when Ruby has
  # flagged it as such via `ruby2_keywords`. A bare positional Hash that happens
  # to carry a `:tenant_id` key (e.g. `perform_later(doc_id, {tenant_id: x})`)
  # MUST NOT be used to scope the job — that would let any caller silently
  # change tenant scope by passing an opts-hash with a tenant_id key.
  # The kwarg path (`perform_later(doc_id, tenant_id: x)`) is flagged by
  # `Hash.ruby2_keywords_hash?`; the ActiveJob serialize/deserialize roundtrip
  # preserves the flag via the `_aj_ruby2_keywords` / `_aj_symbol_keys`
  # markers in the serialized payload.
  #
  # ActiveJob::Arguments.deserialize_hash restores symbol keys via _aj_symbol_keys,
  # so deserialized kwargs arrive symbol-keyed. The string-key branch handles
  # direct perform_now calls with string-keyed positional hashes (rare but legal).
  def arguments_tenant_id
    last = arguments.last
    return nil unless last.is_a?(Hash) && Hash.ruby2_keywords_hash?(last)

    last[:tenant_id] || last["tenant_id"]
  end
end
