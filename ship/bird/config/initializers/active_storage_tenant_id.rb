# frozen_string_literal: true

# Stamp tenant_id onto ActiveStorage rows at create time
# so the RLS WITH CHECK policy on active_storage_blobs / active_storage_attachments
# accepts the INSERT.
#
# Tenant resolution order (first non-blank wins):
#   1. ActsAsTenant.current_tenant — set by request-cycle scoping or
#      ActsAsTenant.with_tenant blocks (production + most specs).
#   2. ActsAsTenant.test_tenant — used by raw model-layer specs that set
#      the in-process scope without entering a with_tenant block.
#   3. Postgres `app.tenant_id` GUC — kept in sync by TenantGucSync on the
#      owning record's save. This catches code paths that bypass
#      ActsAsTenant entirely (background jobs, demo bootstrap) but where
#      a domain model write has already pushed the tenant into the GUC.
#   4. (attachments only) the owning record.tenant_id — authoritative when
#      the record is in memory at attach time, and tried before the chain.
#
# Loaded via to_prepare so the callback registers exactly once at boot
# regardless of autoloading order in test/dev/prod.
Rails.application.config.to_prepare do
  # Resolve the tenant id from in-process scope, falling back to the GUC.
  # Returns a uuid String or nil. Narrow rescues only — we want a
  # connection failure to fail closed (nil → no stamp → RLS WITH CHECK
  # rejects the INSERT) but anything broader could mask real bugs.
  resolve_tenant_id = lambda do
    tenant = ActsAsTenant.current_tenant
    return tenant.id if tenant.respond_to?(:id) && tenant.id.present?

    if Rails.env.test? && ActsAsTenant.respond_to?(:test_tenant)
      tt = ActsAsTenant.test_tenant
      return tt.id if tt.respond_to?(:id) && tt.id.present?
    end

    # Fall back to the GUC. NULLIF handles the empty-string sentinel used
    # by the fail-closed reset path.
    raw = ActiveRecord::Base.connection.select_value(
      "SELECT NULLIF(current_setting('app.tenant_id', true), '')"
    )
    raw.presence
  rescue ActiveRecord::ConnectionNotEstablished, PG::Error
    nil
  end

  # Shared stamping body for blobs and attachments. `preferred` is the
  # authoritative tenant_id from the calling row's context (currently
  # only attachments use this — they prefer the owning record's tenant
  # over the resolution chain). Blobs pass nil and skip to the chain.
  stamp_tenant = lambda do |row, preferred|
    return if row[:tenant_id].present?

    if preferred.present?
      row[:tenant_id] = preferred
      return
    end

    tid = resolve_tenant_id.call
    row[:tenant_id] = tid if tid.present?
  end

  ActiveSupport.on_load(:active_storage_blob) do
    before_validation :assign_tenant_from_acts_as_tenant, on: :create

    define_method(:assign_tenant_from_acts_as_tenant) do
      stamp_tenant.call(self, nil)
    end
  end

  ActiveSupport.on_load(:active_storage_attachment) do
    before_validation :assign_tenant_from_acts_as_tenant, on: :create

    define_method(:assign_tenant_from_acts_as_tenant) do
      preferred = record.respond_to?(:tenant_id) ? record.tenant_id : nil
      stamp_tenant.call(self, preferred)
    end
  end

  # Stamp tenant_id on the remaining AS tables so the FORCE RLS WITH CHECK
  # policies accept writes. variant_records prefer the parent blob's tenant_id
  # (variants belong to the same tenant as their source blob); postgresql_files
  # have no AR association back to the blob, so they fall back to the
  # resolution chain (GUC / ActsAsTenant).
  ActiveSupport.on_load(:active_storage_variant_record) do
    before_validation :assign_tenant_from_acts_as_tenant, on: :create

    define_method(:assign_tenant_from_acts_as_tenant) do
      # Blob may be nil when the parent blob row is hidden by RLS
      # (wrong tenant GUC) or has been deleted. In that case we fall through
      # to the resolution chain (GUC / ActsAsTenant), which is correct for
      # normal request-cycle writes but can stamp the wrong tenant in
      # background jobs that switch tenant context between blob write and
      # variant creation. Document the limitation in the surrounding comment.
      preferred = begin
        b = blob
        b && b.respond_to?(:tenant_id) ? b.tenant_id : nil
      rescue ActiveRecord::RecordNotFound
        nil
      end
      stamp_tenant.call(self, preferred)
    end
  end

  # ActiveStorage::PostgreSQL::File (from the active_storage-postgresql gem)
  # has no on_load hook, so register the callback directly. The constant
  # resolves lazily — guard with defined? so non-PG service configs (e.g.
  # test envs using :test service) don't choke at boot.
  #
  # Confirmed: ActiveStorage::PostgreSQL::File < ActiveRecord::Base (gem
  # v0.3.1, lib/active_storage/postgresql/file.rb line 1), so
  # before_validation is a fully valid AR callback registration here.
  if defined?(ActiveStorage::PostgreSQL::File)
    ActiveStorage::PostgreSQL::File.class_eval do
      before_validation :assign_tenant_from_acts_as_tenant, on: :create

      define_method(:assign_tenant_from_acts_as_tenant) do
        stamp_tenant.call(self, nil)
      end
    end
  end
end
