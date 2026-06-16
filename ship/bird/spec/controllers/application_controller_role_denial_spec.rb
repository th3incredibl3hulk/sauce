# frozen_string_literal: true

# role_denial_spec.rb — pins the 403 routing for same-tenant role-denial path.
#
# cross_tenant_failure? discriminates denial type via policy class:
#   - Resource policies (NotePolicy, ProjectPolicy, ...) → always cross-tenant → 404
#   - Role-gated policies (AccountPolicy, TenantPolicy)   → within-tenant role deny → 403
#
# This spec exercises the role-denial (403) branch by wiring a real AccountPolicy
# deny inside an anonymous controller action. The signed-in actor is a :member
# (not :admin), so AccountPolicy#invite? returns false — same-tenant, role denial.
# The rescue_from ActionPolicy::Unauthorized block MUST route this to 403 (redirect
# with "You don't have permission to do that." flash), NOT to 404.
require "rails_helper"

RSpec.describe ApplicationController, type: :controller do
  include FinchTenantSetup

  let(:tenant)   { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:member)   do
    ActsAsTenant.with_tenant(tenant) do
      Account.create!(email: "role-deny-#{SecureRandom.hex(4)}@finch.local", status: :verified)
             .tap { |a| a.set_password("twelve-chars-min") }
             .tap(&:save!)
    end
  end

  # An anonymous controller that calls authorize! with AccountPolicy on a
  # same-tenant account record where invite? returns false for a :member.
  # We stub current_account via allow_any_instance_of and skip the rodauth
  # before_action — we are testing the authorize! rescue path, not auth.
  controller(described_class) do
    skip_before_action :require_browser_account, raise: false

    def index
      # Build a same-tenant target record — deny must come from role check, not
      # from ensure_tenant_match (which passes when tenant_ids match).
      target = Account.find_by(email: params[:target_email])
      authorize! target, to: :invite?, with: AccountPolicy
      render plain: "ok"
    end
  end

  before do
    routes.draw { get "index" => "anonymous#index" }
    allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
      .to receive(:current_account).and_return(member)
  end

  describe "when same-tenant role denial occurs (AccountPolicy#invite? for a member)" do
    let(:target) do
      ActsAsTenant.with_tenant(tenant) do
        Account.create!(email: "target-#{SecureRandom.hex(4)}@finch.local", status: :verified)
               .tap { |a| a.set_password("twelve-chars-min") }
               .tap(&:save!)
      end
    end

    before do
      get :index, params: { target_email: target.email }
    end

    it "responds with a redirect (not a 404 or 200)" do
      expect(response).to have_http_status(:redirect)
    end

    it "redirects to the projects path — NOT an enumeration-leaking 404 path" do
      # Controller specs use redirect_to matcher (not response.location string)
      expect(response).to redirect_to(projects_path)
    end

    it "sets the 'You don't have permission' flash — NOT the 'Not found.' flash" do
      expect(flash[:alert]).to eq("You don't have permission to do that.")
    end

    it "does not set a 'Not found.' flash (must not be confused with cross-tenant denial)" do
      expect(flash[:alert]).not_to eq("Not found.")
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Finding #7 — JSON 403 envelope
  #
  # render_forbidden has a format.json branch that must return
  # { "error": "forbidden" } with status 403. This group locks that branch
  # against a mutation that removes or rewrites the JSON response.
  # ──────────────────────────────────────────────────────────────────────────
  describe "when same-tenant role denial occurs under Accept: application/json" do
    let(:target) do
      ActsAsTenant.with_tenant(tenant) do
        Account.create!(email: "json-target-#{SecureRandom.hex(4)}@finch.local", status: :verified)
               .tap { |a| a.set_password("twelve-chars-min") }
               .tap(&:save!)
      end
    end

    before do
      request.headers["Accept"] = "application/json"
      get :index, params: { target_email: target.email }
    end

    it "responds with HTTP 403 Forbidden" do
      expect(response).to have_http_status(:forbidden)
    end

    it "returns Content-Type application/json" do
      expect(response.media_type).to eq("application/json")
    end

    it "returns exactly { \"error\": \"forbidden\" } in the body" do
      body = JSON.parse(response.body)
      expect(body).to eq("error" => "forbidden")
    end

    it "body contains no extra keys beyond 'error'" do
      body = JSON.parse(response.body)
      expect(body.keys).to eq([ "error" ])
    end

    it "does NOT redirect (JSON clients must receive a 403, not a 3xx)" do
      expect(response).not_to have_http_status(:redirect)
    end
  end
end
