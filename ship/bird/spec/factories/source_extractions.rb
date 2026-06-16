# frozen_string_literal: true

FactoryBot.define do
  factory :source_extraction do
    id                { SecureRandom.uuid }
    source_document
    extractor_version { "finch-extractor:claude-haiku-4-5:1.0.0" }
    status            { "pending" }
    note_count        { 0 }

    # Anchor the in-process tenant scope via ActsAsTenant.test_tenant
    # so BirdActsAsTenantGucSync mirrors it into the GUC, satisfying RLS
    # WITH CHECK on insert and surviving nested with_tenant restores in
    # code-under-test.
    to_create do |instance|
      tid = (instance.tenant_id || instance.source_document&.tenant_id).to_s
      if /\A[0-9a-f-]{36}\z/i.match?(tid)
        tenant = Tenant.find_by(id: tid)
        if tenant
          ActsAsTenant.test_tenant = tenant
          # Defensively write the GUC directly — see explanation in
          # spec/factories/source_documents.rb. `test_tenant=` early-returns
          # at `active_connection?` check when no connection is checked out
          # (e.g. after sign_in's without_tenant ensure-restore), silently
          # dropping the GUC write the RLS policy needs. Cache-check matches
          # Bird.sync_tenant_guc's dedup contract.
          conn = ActiveRecord::Base.connection
          tid_str = tenant.id.to_s
          if conn.instance_variable_get(:@bird_guc_last_tenant_id) != tid_str
            conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid_str)}, false)")
            conn.instance_variable_set(:@bird_guc_last_tenant_id, tid_str)
          end
        end
      end
      instance.save!
    end

    trait :running do
      status     { "running" }
      started_at { Time.current }
    end

    trait :completed do
      status      { "completed" }
      started_at  { 1.minute.ago }
      finished_at { Time.current }
      note_count  { 3 }
    end

    trait :failed do
      status        { "failed" }
      started_at    { 1.minute.ago }
      finished_at   { Time.current }
      error_payload { { "class" => "Anthropic::APIError", "message" => "boom", "retryable" => false } }
    end
  end
end
