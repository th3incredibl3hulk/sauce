# frozen_string_literal: true

require "rails_helper"

# InviteService spec.
#
# Contract:
#   - Mints a 256-bit URL-safe raw token (43 chars base64url).
#   - Persists only SHA256(raw_token) — raw token never lands in the DB.
#   - Returns Data class `Issued(invite, raw_token, accept_url)`.
#   - Expires 7 days from now.
#   - Raises ArgumentError when inviter.tenant_id != tenant.id.
#   - Emits a structured audit log line that omits both raw_token and email.
#   - RLS WITH CHECK rejects writes when GUC names a different tenant.
#   - URL generation runs BEFORE the INSERT; a routing error leaves no orphan row.
RSpec.describe InviteService, type: :service do
  include FinchTenantSetup
  include ActiveSupport::Testing::TimeHelpers

  let(:finch_tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:inviter)      { create(:account, tenant: finch_tenant, role: :admin) }
  let(:email)        { "new-hire@finch.local" }
  let(:role)         { :member }

  describe ".create_invite" do
    it "returns an InviteService::Issued struct exposing :invite, :raw_token, :accept_url" do
      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      expect(issued).to be_a(InviteService::Issued)
      expect(issued).to respond_to(:invite, :raw_token, :accept_url)
      expect(issued.invite).to be_a(Invite)
    end

    it "mints a 43-char URL-safe raw_token (urlsafe_base64(32))" do
      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      expect(issued.raw_token.length).to eq(43)
      expect(issued.raw_token).to match(/\A[A-Za-z0-9_-]+\z/)
    end

    it "persists token_digest as SHA256(raw_token)" do
      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      expect(issued.invite.token_digest).to eq(Digest::SHA256.hexdigest(issued.raw_token))
    end

    it "sets expires_at to 7 days from now" do
      freeze_time do
        issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
        expect(issued.invite.expires_at).to eq(7.days.from_now)
      end
    end

    it "does NOT persist the raw token as an attribute on the invite row" do
      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      attrs = issued.invite.attributes
      expect(attrs).not_to have_key("token")
      expect(attrs).not_to have_key("raw_token")
      # And: no column value equals the raw_token by accident.
      expect(attrs.values).not_to include(issued.raw_token)
    end

    it "returns accept_url as an absolute URL with scheme + host (test env: http://example.com)" do
      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      expect(issued.accept_url).to eq("http://example.com/invites/#{finch_tenant.slug}/#{issued.raw_token}/accept")
    end

    it "accept_url is parseable as an absolute URI with a non-empty host" do
      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      uri = URI.parse(issued.accept_url)
      expect(uri.scheme).to match(/\Ahttps?\z/)
      expect(uri.host).not_to be_nil
      expect(uri.host).not_to be_empty
      expect(uri.path).to eq("/invites/#{finch_tenant.slug}/#{issued.raw_token}/accept")
    end

    it "raises ArgumentError when inviter.tenant_id != tenant.id" do
      foreign_tenant  = ActsAsTenant.without_tenant { create(:tenant) }
      foreign_inviter = ActsAsTenant.without_tenant { create(:account, tenant: foreign_tenant, role: :admin) }

      expect {
        described_class.create_invite(tenant: finch_tenant, inviter: foreign_inviter, email: email, role: role)
      }.to raise_error(ArgumentError, /tenant/i)
    end

    it "emits an audit log line with tenant, inviter, role, expires — and NO raw_token or email" do
      captured = []
      allow(Rails.logger).to receive(:info) { |msg| captured << msg.to_s }

      issued = described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)

      audit_line = captured.find { |m| m.include?("tenant=") }
      expect(audit_line).not_to be_nil, "expected an info log line tagged with tenant=, got: #{captured.inspect}"
      expect(audit_line).to include("inviter=")
      expect(audit_line).to include("role=")
      expect(audit_line).to include("expires=")

      # Assert across ALL captured info lines, not just the audit line — a
      # second log statement leaking raw_token or email would slip past a
      # check scoped only to the line tagged with `tenant=`.
      leaked_token = captured.find { |m| m.include?(issued.raw_token) }
      expect(leaked_token).to be_nil,
        "raw token leaked into an info log line: #{leaked_token.inspect}"

      leaked_email = captured.find { |m| m.include?(email) }
      expect(leaked_email).to be_nil,
        "invitee email leaked into an info log line: #{leaked_email.inspect}"
    end

    # C22 #52: pin email normalization contract (strip + downcase).
    it "persists invite.email stripped and downcased" do
      issued = described_class.create_invite(
        tenant: finch_tenant, inviter: inviter,
        email: "  ALICE@FINCH.LOCAL  ", role: role
      )
      expect(issued.invite.email).to eq("alice@finch.local")
    end

    # C22 #54: when Invite.create! raises RecordInvalid, the service must NOT
    # swallow the exception — it must propagate to the caller (controller's
    # rescue handler renders 422).
    it "propagates ActiveRecord::RecordInvalid from Invite.create!" do
      allow(Invite).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(Invite.new))

      expect {
        described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    # R2C1 #5: concurrent-submit race. Two requests for the same (tenant, email)
    # can both pass the validator (small race window) then race on INSERT — one
    # hits the partial unique index `index_invites_one_pending_per_email_per_tenant`
    # and raises ActiveRecord::RecordNotUnique. Without rescue this surfaces as
    # an unhandled 500. The service must convert it to ActiveRecord::RecordInvalid
    # so the controller's RecordInvalid rescue handles it identically to the
    # validator-driven path (uniform 422 contract for callers).
    it "converts ActiveRecord::RecordNotUnique from Invite.create! into ActiveRecord::RecordInvalid" do
      allow(Invite).to receive(:create!)
        .and_raise(ActiveRecord::RecordNotUnique.new("duplicate key on index_invites_one_pending_per_email_per_tenant"))

      expect {
        described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      }.to raise_error(ActiveRecord::RecordInvalid) do |err|
        # The wrapped error should carry an Invite-shaped record with an :email
        # error so the controller form re-render lights up the email field.
        expect(err.record).to be_a(Invite)
        expect(err.record.errors[:email].join(" ")).to match(/taken|already|pending/i)
      end
    end

    # R2C1 #5b: RecordNotUnique conversion must NOT mask other unique-violation
    # paths (e.g. token_digest collision — astronomically unlikely but real).
    # If the violation isn't on the pending-uniqueness index, re-raise so the
    # caller sees the underlying error rather than a misleading "email taken".
    #
    # Pinning this guards GREEN against the lazy implementation that rescues
    # all RecordNotUnique unconditionally.
    it "does NOT convert RecordNotUnique when the violation is unrelated to the pending-email index" do
      allow(Invite).to receive(:create!)
        .and_raise(ActiveRecord::RecordNotUnique.new("duplicate key value violates unique constraint \"index_invites_on_token_digest\""))

      expect {
        described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    # PR #145 (fix/invite-accept-url-absolute): when URL generation fails
    # (e.g. default_url_options is not configured → ArgumentError "Missing host
    # to link to!"), the Invite row must NOT be left in the DB as an orphan that
    # can never be accepted. The fix is to move URL generation before the INSERT.
    it "does not persist an Invite row when accept_invite_url raises" do
      # Stub the url_helpers module-level method so we don't fight Rails'
      # default_url_options threading in test env.
      allow(Rails.application.routes.url_helpers)
        .to receive(:accept_invite_url)
        .and_raise(ArgumentError, "Missing host to link to! ...")

      count_before = Invite.count
      expect {
        described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
      }.to raise_error(ArgumentError, /Missing host/)
      expect(Invite.count).to eq(count_before)
    end

    describe "RLS WITH CHECK" do
      # GUC pointed at tenant_b, but service is asked to create an invite for
      # tenant_a. The TenantGucSync concern is constrained by `scope_tenant_set?`
      # — when an in-process scope is set it defers to the scope-entry GUC.
      # We force the mismatch by manipulating the GUC directly after the scope
      # is established, then expect the INSERT to be rejected by PG.
      it "raises when app.tenant_id GUC points at a different tenant than the row" do
        other_tenant = ActsAsTenant.without_tenant { create(:tenant) }

        # Manually override the GUC to the other tenant. The Invite model's
        # scope_tenant_set? guard should make TenantGucSync defer, leaving
        # the mismatched GUC in place when the INSERT fires.
        Invite.connection.execute(
          "SELECT set_config('app.tenant_id', #{Invite.connection.quote(other_tenant.id.to_s)}, false)"
        )

        expect {
          described_class.create_invite(tenant: finch_tenant, inviter: inviter, email: email, role: role)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end
    end
  end
end
