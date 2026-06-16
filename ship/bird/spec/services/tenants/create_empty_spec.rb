# frozen_string_literal: true

require "rails_helper"

# Tenants::CreateEmpty service spec.
#
# Public API:
#   Tenants::CreateEmpty.new(name:, slug:, admin_email:, issued_by_label: nil).call
#
# Returns:
#   Tenants::CreateEmpty::Result (Data.define(:tenant, :invite, :raw_token, :accept_url))
#
# Atomicity guarantee (tested below):
#   - Slug collision → no Invite orphan.
#   - URL helper failure → no Tenant orphan, no Invite orphan.
#   - Invite.create! failure → no Tenant orphan.
#
# All examples run inside ActsAsTenant.without_tenant — the service manages
# its own tenant GUC alignment via TenantGucSync (Invite.create! carries its
# own tenant_id; TenantGucSync fires before_save to set app.tenant_id in
# Postgres without requiring an explicit with_tenant wrapper).
RSpec.describe "Tenants::CreateEmpty", type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:name)        { "Acme Inc #{SecureRandom.hex(4)}" }
  let(:slug)        { "acme-#{SecureRandom.hex(4)}" }
  let(:admin_email) { "admin-#{SecureRandom.hex(4)}@acme.test" }

  # Stub accept_signup_url on url_helpers so the route need not exist yet
  # (Phase 2.D). This keeps specs focused on the service contract, not the
  # routing layer.
  #
  # `accept_signup_url` does not exist until Phase 2.D adds the route.
  # Stubbing directly on the live url_helpers module fails with "does not
  # implement" under partial-double verification. Instead we replace
  # `Rails.application.routes.url_helpers` with a stub double for the
  # duration of each example. The double forwards any other url_helper call
  # to the real module via `as_null_object` chaining is not needed because
  # the service only calls `accept_signup_url`.
  let(:expected_accept_url) { "http://example.com/signup/#{slug}/TOKEN" }

  def stub_accept_signup_url(tenant_slug: slug, returns: nil)
    # rubocop:disable RSpec/VerifiedDoubles
    # Plain double required: accept_signup_url does not exist until Phase 2.D
    # adds the route. instance_double would fail "does not implement" here.
    fake_helpers = double("url_helpers")
    # rubocop:enable RSpec/VerifiedDoubles
    allow(fake_helpers).to receive(:accept_signup_url)
      .and_return(returns || "http://example.com/signup/#{tenant_slug}/RAWTOKEN")
    allow(Rails.application.routes).to receive(:url_helpers).and_return(fake_helpers)
  end

  def call(**overrides)
    params = { name: name, slug: slug, admin_email: admin_email }
    Tenants::CreateEmpty.new(**params.merge(overrides)).call
  end

  # Prime Zeitwerk autoloading of Invite (and its Account/RodauthApp chain)
  # before any example executes. In non-eager-load environments (local dev/test
  # without CI=true), lazy autoloading of Invite inside a transaction triggers
  # a double-require of rodauth-rails/feature.rb and leaves
  # Rodauth::Rails::Feature::Base undefined. Referencing Invite here ensures
  # the class is loaded in the normal (non-transaction, non-url_helpers-stubbed)
  # context before any example stubs Rails.application.routes.
  before { Invite }

  around do |example|
    ActsAsTenant.without_tenant { example.run }
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Happy path
  # ────────────────────────────────────────────────────────────────────────────
  describe "happy path" do
    subject(:result) do
      stub_accept_signup_url
      call
    end

    it "returns a Result that responds to :tenant, :invite, :raw_token, :accept_url" do
      expect(result).to respond_to(:tenant, :invite, :raw_token, :accept_url)
    end

    it "returns result.tenant as a persisted Tenant with correct name and slug" do
      expect(result.tenant).to be_a(Tenant)
      expect(result.tenant).to be_persisted
      expect(result.tenant.name).to eq(name)
      expect(result.tenant.slug).to eq(slug)
    end

    it "creates exactly one Tenant row" do
      expect { result }.to change { Tenant.where(slug: slug).count }.from(0).to(1)
    end

    it "returns result.invite as a persisted Invite" do
      expect(result.invite).to be_a(Invite)
      expect(result.invite).to be_persisted
    end

    it "invite has email matching admin_email" do
      expect(result.invite.email).to eq(admin_email)
    end

    it "invite has seed_admin: true" do
      expect(result.invite.seed_admin).to be(true)
    end

    it "invite has invited_by: nil (operator has no Account yet)" do
      expect(result.invite.invited_by).to be_nil
    end

    it "invite has role: 'admin'" do
      expect(result.invite.role).to eq("admin")
    end

    it "invite has expires_at approximately 7 days from now" do
      freeze_time do
        stub_accept_signup_url
        result2 = call
        expect(result2.invite.expires_at).to eq(7.days.from_now)
      end
    end

    it "invite.token_digest equals SHA256(raw_token)" do
      expect(result.invite.token_digest).to eq(Digest::SHA256.hexdigest(result.raw_token))
    end

    it "creates exactly one Invite row for admin_email" do
      # Invite is created inside ActsAsTenant.with_tenant(tenant) in production
      # (acts_as_tenant require_tenant guard would otherwise raise NoTenantSet
      # in the rake context). Read-back must therefore run with that tenant
      # in scope so the RLS GUC matches.
      result_value = result
      ActsAsTenant.with_tenant(result_value.tenant) do
        expect(Invite.where(email: admin_email).count).to eq(1)
      end
    end

    it "returns a non-nil accept_url" do
      expect(result.accept_url).not_to be_nil
      expect(result.accept_url).not_to be_empty
    end

    it "accept_url matches the value returned by accept_signup_url helper" do
      stub_accept_signup_url(tenant_slug: slug, returns: "http://example.com/signup/#{slug}/RAWTOKEN")
      r = call
      expect(r.accept_url).to eq("http://example.com/signup/#{slug}/RAWTOKEN")
    end

    it "returns result.raw_token as a non-empty string" do
      expect(result.raw_token).to be_a(String)
      expect(result.raw_token).not_to be_empty
    end

    it "invite.tenant_id equals result.tenant.id (RLS auto-stamp)" do
      expect(result.invite.tenant_id).to eq(result.tenant.id)
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Token shape
  # ────────────────────────────────────────────────────────────────────────────
  describe "token shape" do
    subject(:result) do
      stub_accept_signup_url
      call
    end

    it "raw_token is 43 characters (SecureRandom.urlsafe_base64(32) length)" do
      expect(result.raw_token.length).to eq(43)
    end

    it "raw_token contains only URL-safe base64 characters" do
      expect(result.raw_token).to match(/\A[A-Za-z0-9_\-]+\z/)
    end

    it "invite.token_digest is a 64-char hex string (SHA256 output)" do
      expect(result.invite.token_digest).to match(/\A[a-f0-9]{64}\z/)
    end

    it "invite.token_digest equals Digest::SHA256.hexdigest(raw_token) — exact match" do
      expect(result.invite.token_digest).to eq(Digest::SHA256.hexdigest(result.raw_token))
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Audit log line
  # ────────────────────────────────────────────────────────────────────────────
  describe "audit log line" do
    it "calls Rails.logger.info with a [signup_link] issued line" do
      stub_accept_signup_url
      captured = []
      allow(Rails.logger).to receive(:info) { |msg| captured << msg.to_s }

      call

      audit_line = captured.find { |m| m.include?("[signup_link] issued") }
      expect(audit_line).not_to be_nil, "expected a log line containing '[signup_link] issued', got: #{captured.inspect}"
    end

    it "log line matches the structured format pattern" do
      stub_accept_signup_url
      captured = []
      allow(Rails.logger).to receive(:info) { |msg| captured << msg.to_s }

      call

      audit_line = captured.find { |m| m.include?("[signup_link] issued") }
      expect(audit_line).to match(/\[signup_link\] issued tenant=.+slug=.+email=.+invite=.+digest_prefix=[a-f0-9]{8}/)
    end

    it "log line contains the correct slug" do
      stub_accept_signup_url
      captured = []
      allow(Rails.logger).to receive(:info) { |msg| captured << msg.to_s }

      call

      audit_line = captured.find { |m| m.include?("[signup_link] issued") }
      expect(audit_line).to include("slug=#{slug}")
    end

    it "log line contains the correct email" do
      stub_accept_signup_url
      captured = []
      allow(Rails.logger).to receive(:info) { |msg| captured << msg.to_s }

      call

      audit_line = captured.find { |m| m.include?("[signup_link] issued") }
      expect(audit_line).to include("email=#{admin_email}")
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Slug collision — transaction atomicity
  # ────────────────────────────────────────────────────────────────────────────
  describe "slug collision — Tenant with same slug already exists" do
    let!(:existing_tenant) { Tenant.create!(name: "Existing Co", slug: slug) }

    it "raises ActiveRecord::RecordInvalid (Rails uniqueness validation catches the collision)" do
      stub_accept_signup_url
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not create a second Tenant row (count unchanged after RecordInvalid)" do
      stub_accept_signup_url
      before_count = Tenant.where(slug: slug).count
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
      expect(Tenant.where(slug: slug).count).to eq(before_count)
    end

    it "does not create an Invite row (transaction rolled back after RecordInvalid)" do
      stub_accept_signup_url
      before_count = Invite.unscoped.where(email: admin_email).count
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
      expect(Invite.unscoped.where(email: admin_email).count).to eq(before_count)
    end

    it "leaves the pre-existing tenant row untouched (name unchanged after RecordInvalid)" do
      stub_accept_signup_url
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
      expect(existing_tenant.reload.name).to eq("Existing Co")
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Cross-tenant email collision — admin_email already exists in another tenant
  # ────────────────────────────────────────────────────────────────────────────
  describe "cross-tenant email collision — admin_email already exists in another tenant" do
    let(:other_tenant) { Tenant.create!(name: "Other Co", slug: "other-#{SecureRandom.hex(4)}") }

    # Seed an Account in another tenant with the same email — its mere presence
    # is what creates the global-uniqueness collision; the value is never read.
    before do
      conn = ActiveRecord::Base.connection
      conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(other_tenant.id.to_s)}, false)")
      acct = Account.new(email: admin_email, role: :admin, status: :verified)
      acct.set_password("twelve-chars!!")
      ActsAsTenant.with_tenant(other_tenant) { acct.save! }
    end

    it "raises ActiveRecord::RecordInvalid" do
      stub_accept_signup_url
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not create a new Tenant row (transaction rolled back before Tenant.create!)" do
      stub_accept_signup_url
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
      expect(Tenant.where(slug: slug).count).to eq(0)
    end

    it "error message identifies the offending email" do
      stub_accept_signup_url
      expect { call }.to raise_error(ActiveRecord::RecordInvalid, /#{Regexp.escape(admin_email)}/)
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # URL helper failure — orphan-row guard (sauce-odip pattern)
  # ────────────────────────────────────────────────────────────────────────────
  describe "URL helper failure before Invite insert" do
    before do
      # Replace url_helpers with a double that raises on accept_signup_url.
      # Uses the same double-replacement approach as stub_accept_signup_url.
      # rubocop:disable RSpec/VerifiedDoubles
      # Plain double required: accept_signup_url does not exist until Phase 2.D.
      raising_helpers = double("url_helpers_raising")
      # rubocop:enable RSpec/VerifiedDoubles
      allow(raising_helpers).to receive(:accept_signup_url)
        .and_raise(ActionController::UrlGenerationError, "No route matches signup url params")
      allow(Rails.application.routes).to receive(:url_helpers).and_return(raising_helpers)
    end

    it "raises (propagates the URL generation error)" do
      expect { call }.to raise_error(ActionController::UrlGenerationError)
    end

    it "does not leave a Tenant row behind (zero new Tenant rows after UrlGenerationError)" do
      before_count = Tenant.where(slug: slug).count
      expect { call }.to raise_error(ActionController::UrlGenerationError)
      expect(Tenant.where(slug: slug).count).to eq(before_count)
    end

    it "does not leave an Invite row behind (zero new Invite rows after UrlGenerationError)" do
      before_count = Invite.unscoped.where(email: admin_email).count
      expect { call }.to raise_error(ActionController::UrlGenerationError)
      expect(Invite.unscoped.where(email: admin_email).count).to eq(before_count)
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Invite.create! failure — orphan Tenant guard
  # ────────────────────────────────────────────────────────────────────────────
  describe "Invite.create! raises — transaction rolls back the Tenant insert" do
    before do
      stub_accept_signup_url
      allow(Invite).to receive(:create!)
        .and_raise(ActiveRecord::RecordInvalid.new(Invite.new))
    end

    it "raises ActiveRecord::RecordInvalid (propagated from Invite.create!)" do
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not leave an orphan Tenant row behind (transaction rolled back after RecordInvalid)" do
      before_count = Tenant.where(slug: slug).count
      expect { call }.to raise_error(ActiveRecord::RecordInvalid)
      expect(Tenant.where(slug: slug).count).to eq(before_count)
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Real URL helper — exercises accept_signup_url without stubbing (H3)
  # ────────────────────────────────────────────────────────────────────────────
  describe "accept_url via real url_helpers (no stub)" do
    it "accept_url contains the normalized slug and the raw_token" do
      result = call
      expect(result.accept_url).to include(result.tenant.slug)
      expect(result.accept_url).to include(result.raw_token)
    end

    it "accept_url matches the expected URL shape" do
      result = call
      normalized_slug = slug.strip.downcase
      expect(result.accept_url).to match(
        %r{\Ahttp://.+/signup/#{Regexp.escape(normalized_slug)}/#{Regexp.escape(result.raw_token)}\z}
      )
    end

    it "invokes accept_signup_url with the correct kwargs" do
      helpers = Rails.application.routes.url_helpers
      allow(helpers).to receive(:accept_signup_url).and_call_original
      call
      expect(helpers).to have_received(:accept_signup_url)
        .with(tenant_slug: slug.strip.downcase, token: kind_of(String))
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Slug normalization
  # ────────────────────────────────────────────────────────────────────────────
  describe "slug normalization" do
    it "strips whitespace and downcases the slug before persisting" do
      stub_accept_signup_url(tenant_slug: "acme")
      result = call(slug: "  ACME  ")
      expect(result.tenant.slug).to eq("acme")
    end

    it "stores the downcased-stripped slug on the returned Tenant" do
      padded = "  MyCompany-#{SecureRandom.hex(2)}  "
      normalized = padded.strip.downcase
      stub_accept_signup_url(tenant_slug: normalized)
      result = call(slug: padded)
      expect(result.tenant.slug).to eq(normalized)
    end
  end

  # ────────────────────────────────────────────────────────────────────────────
  # Email normalization
  # ────────────────────────────────────────────────────────────────────────────
  describe "email normalization" do
    it "strips whitespace and downcases the email before persisting on the Invite" do
      stub_accept_signup_url
      result = call(admin_email: "  ADMIN@ACME.TEST  ")
      expect(result.invite.email).to eq("admin@acme.test")
    end

    it "stores the normalized email on the returned invite" do
      stub_accept_signup_url
      mixed = "  Boss-#{SecureRandom.hex(2)}@ACME.TEST  "
      result = call(admin_email: mixed)
      expect(result.invite.email).to eq(mixed.strip.downcase)
    end
  end
end
