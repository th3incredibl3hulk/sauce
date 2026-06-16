# frozen_string_literal: true

require "rails_helper"

# ADR-005: current_tenant is now sourced from the signed-in account's
# tenant association — NOT from ENV["FINCH_TENANT_SLUG"]. The fallback
# to ENV is removed; an unauthenticated request must yield a nil
# current_tenant rather than raising TenantNotConfigured.
#
# We exercise the contract via an anonymous controller subclassed from
# ApplicationController so we can hit `current_tenant` after a real
# request cycle (rodauth session is initialized by the rack stack).
RSpec.describe ApplicationController, type: :controller do
  include FinchTenantSetup

  controller(described_class) do
    # The global require_browser_account before_action in ApplicationController
    # would 302 to /login for the unauthenticated case. We need to be able
    # to inspect current_tenant in BOTH the authenticated and unauthenticated
    # cases without rodauth short-circuiting the request, so we skip the
    # before_action on this throwaway test controller and render a noop.
    skip_before_action :require_browser_account, raise: false

    def index
      render plain: "ok"
    end
  end

  before do
    routes.draw { get "index" => "anonymous#index" }
  end

  describe "#current_tenant" do
    context "when authenticated" do
      around do |example|
        original = ENV["FINCH_TENANT_SLUG"]
        example.run
      ensure
        ENV["FINCH_TENANT_SLUG"] = original
      end

      let(:tenant) { Tenant.find_by!(slug: "finch") }
      let(:account) do
        ActsAsTenant.with_tenant(tenant) do
          Account.create!(
            email: "ct-#{SecureRandom.hex(4)}@finch.local",
            status: :verified
          ).tap { |a| a.set_password("password-#{SecureRandom.hex(4)}") }.tap(&:save!)
        end
      end

      before do
        # Stub current_account to return the freshly created account.
        # ApplicationController's current_account is private, so we use
        # allow_any_instance_of here — the contract under test is that
        # current_tenant is derived FROM current_account.tenant.
        allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
          .to receive(:current_account).and_return(account)
        get :index
      end

      it "returns the account's tenant" do
        expect(controller.send(:current_tenant)).to eq(account.tenant)
      end

      it "returns a Tenant instance (not a slug or id)" do
        expect(controller.send(:current_tenant)).to be_a(Tenant)
      end

      it "returns the finch tenant when the account belongs to finch" do
        expect(controller.send(:current_tenant).slug).to eq("finch")
      end

      it "does NOT consult ENV['FINCH_TENANT_SLUG']" do
        # If current_tenant still consulted ENV, mutating ENV between requests
        # would change the answer. Pin the contract: the answer comes from
        # the account, period.
        ENV["FINCH_TENANT_SLUG"] = "definitely-not-finch"
        expect(controller.send(:current_tenant)).to eq(account.tenant)
        expect(controller.send(:current_tenant).slug).to eq("finch")
      end
    end

    context "when unauthenticated (current_account is nil)" do
      before do
        allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
          .to receive(:current_account).and_return(nil)
        get :index
      end

      it "returns nil rather than raising TenantNotConfigured" do
        expect { controller.send(:current_tenant) }.not_to raise_error
      end

      it "returns nil" do
        expect(controller.send(:current_tenant)).to be_nil
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # rescue_from ActsAsTenant::Errors::NoTenantSet renders 503.
  #
  # Pins the contract that when ActsAsTenant raises NoTenantSet anywhere
  # in the request cycle, ApplicationController renders NO_TENANT_MSG with
  # HTTP 503 instead of propagating the error as a 500.
  # ──────────────────────────────────────────────────────────────────────────
  describe "rescue_from ActsAsTenant::Errors::NoTenantSet" do
    controller(described_class) do
      skip_before_action :require_browser_account, raise: false

      def index
        raise ActsAsTenant::Errors::NoTenantSet
      end
    end

    before { routes.draw { get "index" => "anonymous#index" } }

    it "renders 503 with NO_TENANT_MSG" do
      get :index
      expect(response.status).to eq(503)
      expect(response.body).to include(ApplicationController::NO_TENANT_MSG)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Set_current_tenant before_action exercised end-to-end.
  #
  # The existing #current_tenant specs above check the helper return value
  # directly. They do NOT exercise the `before_action :set_current_tenant`
  # path — i.e. that during a real request lifecycle, the gem-level
  # `ActsAsTenant.current_tenant` global is actually populated. If that
  # before_action were silently removed, every scoped query in the request
  # would fail under require_tenant=true and tests upstream would catch it,
  # but no spec PINS the contract directly. These specs do.
  # ──────────────────────────────────────────────────────────────────────────
  describe "#set_current_tenant before_action" do
    include FinchTenantSetup

    let(:tenant) { Tenant.find_by!(slug: "finch") }
    let(:account) do
      ActsAsTenant.with_tenant(tenant) do
        Account.create!(
          email:  "sct-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("password-#{SecureRandom.hex(4)}") }.tap(&:save!)
      end
    end

    # Capture the gem-level current_tenant inside the controller action so
    # we can assert it was populated by the before_action — not just that
    # the helper would have returned the right value if asked.
    controller(described_class) do
      skip_before_action :require_browser_account, raise: false

      def index
        @captured = ActsAsTenant.current_tenant
        render plain: "ok"
      end
    end

    before do
      allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
        .to receive(:current_account).and_return(account)
      get :index
    end

    it "populates ActsAsTenant.current_tenant during the request" do
      expect(controller.instance_variable_get(:@captured)).not_to be_nil
    end

    it "sets ActsAsTenant.current_tenant to the account's tenant" do
      expect(controller.instance_variable_get(:@captured)).to eq(account.tenant)
    end

    it "sets ActsAsTenant.current_tenant to a Tenant instance (not slug or id)" do
      expect(controller.instance_variable_get(:@captured)).to be_a(Tenant)
    end

    it "sets ActsAsTenant.current_tenant to the finch tenant when account belongs to finch" do
      expect(controller.instance_variable_get(:@captured).slug).to eq("finch")
    end
  end
end
