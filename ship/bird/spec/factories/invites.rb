# frozen_string_literal: true

# Invite factory.
#
# Required for invite_spec, invite_service_spec, invite_policy_spec, and
# invites request spec to compile.
#
# token_digest defaults to SHA256 of a fresh random token so the uniqueness
# constraint never collides across invocations. Real invites flow through
# InviteService.create_invite which mints + hashes the raw token; the factory
# is used for read-side specs (scopes, policies, index views) where we don't
# need the raw token.
FactoryBot.define do
  factory :invite do
    tenant       { Tenant.find_by(slug: Tenant::FINCH_SLUG) || create(:tenant) }
    invited_by   { association :account, tenant: tenant }
    sequence(:email) { |n| "invitee-#{n}-#{SecureRandom.hex(4)}@finch.local" }
    token_digest { Digest::SHA256.hexdigest(SecureRandom.urlsafe_base64(32)) }
    role         { :admin }
    expires_at   { 7.days.from_now }
    accepted_at  { nil }

    # RLS WITH CHECK requires the session GUC `app.tenant_id` to match the
    # row's tenant_id at INSERT time. Mirror the pattern from
    # spec/factories/source_documents.rb: set the GUC directly before save!
    # so RLS accepts the insert even when TenantGucSync defers to the active
    # scope (which may have had its GUC cleared by a prior without_tenant restore).
    to_create do |instance|
      tid = instance.tenant_id.to_s
      if /\A[0-9a-f-]{36}\z/i.match?(tid)
        tenant = Tenant.find_by(id: tid)
        if tenant
          conn = ActiveRecord::Base.connection
          if conn.instance_variable_get(:@bird_guc_last_tenant_id) != tid
            conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tid)}, false)")
            conn.instance_variable_set(:@bird_guc_last_tenant_id, tid)
          end
        end
      end
      instance.save!
    end

    trait :member_role do
      role { :member }
    end

    trait :accepted do
      accepted_at { 1.hour.ago }
    end

    trait :expired do
      expires_at { 1.hour.ago }
    end
  end
end
