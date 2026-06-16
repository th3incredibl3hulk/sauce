# frozen_string_literal: true

FactoryBot.define do
  factory :source_document do
    id              { SecureRandom.uuid }
    project_id      { SecureRandom.uuid }
    upload_batch_id { SecureRandom.uuid }
    # tenant_id denormalized on the row — resolved by the job
    # from the record rather than from ENV["FINCH_TENANT_SLUG"].
    tenant_id { ActsAsTenant.current_tenant&.id || create(:tenant).id }

    # RLS WITH CHECK requires that the session GUC `app.tenant_id`
    # match the row's tenant_id at INSERT time. We anchor the in-process
    # tenant scope by setting ActsAsTenant.test_tenant — the
    # BirdActsAsTenantGucSync hook then mirrors that into the Postgres GUC.
    # Setting test_tenant (rather than directly executing set_config) means
    # any nested ActsAsTenant.with_tenant block in code-under-test (e.g.
    # SourceDocumentExtractionJob) restores BACK to this tenant on exit,
    # rather than clearing the GUC and breaking post-job assertions.
    to_create do |instance|
      tid = instance.tenant_id.to_s
      if /\A[0-9a-f-]{36}\z/i.match?(tid)
        tenant = Tenant.find_by(id: tid) ||
                 Tenant.unscoped.where(id: tid).first
        if tenant
          ActsAsTenant.test_tenant = tenant
          # Defensively write the GUC directly. `test_tenant=` cascades through
          # BirdActsAsTenantGucSync → Bird.sync_tenant_guc, which early-returns
          # when no connection is checked out at that exact moment (a window
          # opened, for example, by ActsAsTenant.without_tenant's ensure-restore
          # in sign_in firing before the next request's connection checkout).
          # The model-level TenantGucSync safety net then defers because
          # `scope_tenant_set?` is true — trusting the scope-entry path that
          # silently dropped its write. Mirror the explicit-GUC pattern used
          # in the `else` branch below so both code paths land the GUC.
          #
          # The cache check matches Bird.sync_tenant_guc's dedup contract —
          # consecutive creates of the same tenant issue at most one set_config.
          conn = ActiveRecord::Base.connection
          tid_str = tenant.id.to_s
          if conn.instance_variable_get(:@bird_guc_last_tenant_id) != tid_str
            conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid_str)}, false)")
            conn.instance_variable_set(:@bird_guc_last_tenant_id, tid_str)
          end
        else
          # Tenant not in DB (e.g. a hardcoded test UUID). TenantGucSync defers
          # to the active scope when one is set, so prime the GUC directly here
          # so the RLS WITH CHECK accepts the insert.
          conn = ActiveRecord::Base.connection
          conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid)}, false)")
          conn.instance_variable_set(:@bird_guc_last_tenant_id, tid)
        end
      end
      instance.save!
    end
    sequence(:filename)      { |n| "doc-#{n}.md" }
    sequence(:relative_path) { |n| "doc-#{n}.md" }
    mime_type     { "text/markdown" }
    byte_size     { 100 }
    content_hash  { Digest::SHA256.hexdigest("doc-#{SecureRandom.hex(4)}") }
    status        { "pending" }

    # Trait that attaches a small in-memory text blob via ActiveStorage.
    trait :with_file do
      after(:build) do |doc|
        doc.file.attach(
          io:           StringIO.new("# sample\n\nhello world\n"),
          filename:     doc.filename,
          content_type: doc.mime_type
        )
      end
    end

    trait :skipped_too_large do
      byte_size   { SourceDocument::MAX_BYTE_SIZE + 1 }
      status      { "skipped" }
      skip_reason { "file too large" }
    end

    trait :completed do
      status { "completed" }
    end

    trait :failed do
      status { "failed" }
    end

    trait :soft_deleted do
      after(:create, &:soft_delete!)
    end
  end
end
