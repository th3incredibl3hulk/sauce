# frozen_string_literal: true

# Tenants::CreateEmpty — mints a new Tenant row and a seed-admin Invite in one
# atomic transaction. Called by the signup-link rake task (Phase 2.C) to
# bootstrap empty tenants from the operator CLI. See design §5 of
# docs/signup-link-onboarding.md for the full contract.
#
# On success returns a Tenants::CreateEmpty::Result with:
#   tenant    - the persisted Tenant
#   invite    - the persisted seed-admin Invite (token not yet consumed)
#   raw_token - the plaintext token to embed in the accept URL (never persisted)
#   accept_url - the full accept URL ready to send to the admin
module Tenants
  class CreateEmpty
    Result = Data.define(:tenant, :invite, :raw_token, :accept_url)

    def initialize(name:, slug:, admin_email:, issued_by_label: nil)
      @name            = name
      @slug            = slug.to_s.strip.downcase
      @admin_email     = admin_email.to_s.strip.downcase
      @issued_by_label = issued_by_label
    end

    def call
      raw_token = SecureRandom.urlsafe_base64(32)
      digest    = Digest::SHA256.hexdigest(raw_token)

      ActiveRecord::Base.transaction do
        # Cross-tenant email pre-check — accounts.email is globally unique
        # per ADR-005 §"Email uniqueness stays global". Catch the collision
        # at issuance time so we don't mint a Tenant + signup URL for an
        # email that can never redeem.
        if ActsAsTenant.without_tenant { Account.unscoped.where(email: @admin_email).exists? }
          invalid = Tenant.new(name: @name, slug: @slug)
          invalid.errors.add(:base, "admin email '#{@admin_email}' already taken by an account in another tenant")
          raise ActiveRecord::RecordInvalid, invalid
        end

        tenant = Tenant.create!(name: @name, slug: @slug)

        # URL helper BEFORE Invite INSERT — orphan-row guard pattern from sauce-odip.
        # NOTE: NEVER use bare `return` from inside this block — AR transactions do
        # not roll back on return, only on raised exceptions. Mirrors the same
        # warning in invite_acceptance_service.rb (eng-review m4).
        accept_url = Rails.application.routes.url_helpers.accept_signup_url(
          tenant_slug: tenant.slug, token: raw_token
        )

        # Wrap Invite.create! in with_tenant(tenant): acts_as_tenant's
        # require_tenant guard (config/initializers/acts_as_tenant.rb) raises
        # NoTenantSet on Invite save unless a current tenant is in scope, and
        # the rake context has none. with_tenant also drives TenantGucSync so
        # the RLS WITH CHECK on invites passes.
        invite = ActsAsTenant.with_tenant(tenant) do
          Invite.create!(
            tenant:       tenant,
            invited_by:   nil,
            email:        @admin_email,
            role:         :admin,
            seed_admin:   true,
            token_digest: digest,
            expires_at:   7.days.from_now
          )
        end

        Rails.logger.info(
          "[signup_link] issued tenant=#{tenant.id} slug=#{tenant.slug} " \
          "email=#{@admin_email} issued_by=#{@issued_by_label || "unknown"} " \
          "invite=#{invite.id} digest_prefix=#{digest[0, 8]}"
        )

        Result.new(tenant: tenant, invite: invite, raw_token: raw_token, accept_url: accept_url)
      end
    end
  end
end
