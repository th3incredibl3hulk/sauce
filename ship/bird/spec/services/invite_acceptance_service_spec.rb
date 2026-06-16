# frozen_string_literal: true

require "rails_helper"

# InviteAcceptanceService spec.
#
# Contract:
#   - Resolves an Invite by SHA256-digested token with FOR UPDATE lock.
#   - Returns Success(account:) or Failure(reason:).
#   - seed_admin invite mints Account with role: :admin regardless of invite.role.
#   - Non-seed-admin invite preserves invite.role on the resulting Account.
#
# Phase 2.D additions (Groups 1a and 1b in sauce-nj1r):
#   - seed-admin ternary: `invite.seed_admin? ? :admin : invite.role`
#   - Non-seed-admin regression guard for the ternary.
RSpec.describe InviteAcceptanceService, type: :service do
  include FinchTenantSetup

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:password)     { "Str0ng-S3rvice-P@ssword-#{SecureRandom.hex(4)}" }

  # ── Group 1a: seed_admin invite mints role: :admin ─────────────────────────
  #
  # Design §5 / §13: the service currently hard-codes `role: invite.role`.
  # The one-line tweak replaces it with `invite.seed_admin? ? :admin : invite.role`.
  # These examples are RED until that ternary lands.
  describe "seed-admin invite (seed_admin: true)" do
    # Build a seed-admin invite whose `.role` column is intentionally :member.
    # The ternary must take precedence — the resulting Account must be :admin.
    let(:issued) do
      raw_token = SecureRandom.urlsafe_base64(32)
      digest    = Digest::SHA256.hexdigest(raw_token)

      invite = ActsAsTenant.without_tenant do
        conn = ActiveRecord::Base.connection
        conn.execute(
          "SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)"
        )
        conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)

        Invite.create!(
          tenant:       finch_tenant,
          invited_by:   nil,
          email:        "seed-admin-test-#{SecureRandom.hex(4)}@finch.local",
          role:         :member,       # intentionally member — ternary must override
          seed_admin:   true,
          token_digest: digest,
          expires_at:   7.days.from_now
        )
      end

      { invite: invite, raw_token: raw_token, token_digest: digest }
    end

    it "mints an Account with role: :admin even though invite.role is :member" do
      result = described_class.accept(
        tenant:       finch_tenant,
        token_digest: issued[:token_digest],
        password:     password
      )

      expect(result).to be_a(InviteAcceptanceService::Success)
      account = result.account
      expect(account.role).to eq("admin"),
        "expected Account#role to be 'admin' (seed_admin ternary), " \
        "but invite.role was 'member' and got: #{account.role.inspect}"
    end

    it "creates exactly one Account" do
      expect {
        described_class.accept(
          tenant:       finch_tenant,
          token_digest: issued[:token_digest],
          password:     password
        )
      }.to change(Account, :count).by(1)
    end

    it "marks the invite as accepted (accepted_at is set)" do
      described_class.accept(
        tenant:       finch_tenant,
        token_digest: issued[:token_digest],
        password:     password
      )

      # Reload unscoped so RLS tenant scope doesn't interfere post-with_tenant exit.
      conn = ActiveRecord::Base.connection
      conn.execute(
        "SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)"
      )
      conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)
      reloaded = Invite.unscoped.find(issued[:invite].id)
      expect(reloaded.accepted_at).not_to be_nil
    end
  end

  # ── Group 1b: non-seed-admin invite preserves invite.role ──────────────────
  #
  # Regression guard: the ternary must NOT change non-seed-admin invites.
  # An invite with seed_admin: false, role: :member must produce a :member Account.
  describe "non-seed-admin invite (seed_admin: false)" do
    let(:issued) do
      raw_token = SecureRandom.urlsafe_base64(32)
      digest    = Digest::SHA256.hexdigest(raw_token)

      # Use InviteService so we get a real invite with an inviter account.
      admin = ActsAsTenant.without_tenant do
        Account.create!(
          email:     "admin-nonsa-#{SecureRandom.hex(4)}@finch.local",
          tenant:    finch_tenant,
          status:    :verified,
          role:      :admin
        ).tap { |a| a.set_password("admin-pw-123!") }.tap(&:save!)
      end

      # Create a member invite directly (seed_admin: false is the default).
      invite = ActsAsTenant.without_tenant do
        conn = ActiveRecord::Base.connection
        conn.execute(
          "SELECT set_config('app.tenant_id', #{conn.quote(finch_tenant.id.to_s)}, false)"
        )
        conn.instance_variable_set(:@bird_guc_last_tenant_id, finch_tenant.id.to_s)

        Invite.create!(
          tenant:       finch_tenant,
          invited_by:   admin,
          email:        "member-test-#{SecureRandom.hex(4)}@finch.local",
          role:         :member,
          seed_admin:   false,
          token_digest: digest,
          expires_at:   7.days.from_now
        )
      end

      { invite: invite, raw_token: raw_token, token_digest: digest }
    end

    it "mints an Account with role: :member (invite.role is preserved, not elevated)" do
      result = described_class.accept(
        tenant:       finch_tenant,
        token_digest: issued[:token_digest],
        password:     password
      )

      expect(result).to be_a(InviteAcceptanceService::Success)
      account = result.account
      expect(account.role).to eq("member"),
        "expected Account#role to be 'member' (invite.role preserved for non-seed-admin), " \
        "but got: #{account.role.inspect}"
    end

    it "creates exactly one Account (the invitee — admin is pre-existing)" do
      # Force the issued let (which creates the admin account) to evaluate
      # before the count baseline is taken.
      token_digest = issued[:token_digest]
      expect {
        described_class.accept(
          tenant:       finch_tenant,
          token_digest: token_digest,
          password:     password
        )
      }.to change(Account, :count).by(1)
    end
  end
end
