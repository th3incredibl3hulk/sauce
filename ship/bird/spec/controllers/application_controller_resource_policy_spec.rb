# frozen_string_literal: true

# resource_policy_spec.rb — locks the 404 routing for resource-policy denials.
#
# cross_tenant_failure? checks whether the policy class that raised
# ActionPolicy::Unauthorized is a member of RESOURCE_POLICIES. When it is,
# the denial is treated as cross-tenant → render_resource_not_found (404 redirect).
#
# Finding #9: A mutation that makes cross_tenant_failure? always return false
# would route every resource-policy denial to render_forbidden (403) instead.
# This spec catches that mutation by wiring a NotePolicy denial (NotePolicy is
# in RESOURCE_POLICIES) and asserting the "Not found." flash, NOT the
# "You don't have permission" flash.
#
# NotePolicy inherits ensure_tenant_match from ApplicationPolicy as a pre_check.
# We trigger the deny! by setting the record's tenant_id to a different UUID
# from the actor's tenant_id. ensure_tenant_match fires, calls deny!, and
# ActionPolicy::Unauthorized is raised with e.policy == NotePolicy.
#
# We also lock the JSON branch of render_resource_not_found: with Accept:
# application/json the response must be { "error": "not_found" } at 404.
require "rails_helper"

RSpec.describe ApplicationController, type: :controller do
  include FinchTenantSetup

  let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
  let(:member) do
    ActsAsTenant.with_tenant(tenant) do
      Account.create!(
        email: "resource-deny-#{SecureRandom.hex(4)}@finch.local",
        status: :verified
      ).tap { |a| a.set_password("twelve-chars-min") }.tap(&:save!)
    end
  end

  # Anonymous controller that calls authorize! with NotePolicy on a record whose
  # tenant_id doesn't match the actor. ensure_tenant_match fires and denies,
  # which raises ActionPolicy::Unauthorized with e.policy == NotePolicy.
  # NotePolicy is in RESOURCE_POLICIES → cross_tenant_failure? must return true →
  # rescue routes to render_resource_not_found (404 redirect + "Not found." flash).
  controller(described_class) do
    skip_before_action :require_browser_account, raise: false

    def index
      # Build a record whose tenant_id differs from the current actor's.
      # ApplicationPolicy#ensure_tenant_match will call deny! because
      # record.tenant_id != account.tenant_id.
      record = Struct.new(:tenant_id).new(params[:different_tenant_id])
      authorize! record, to: :show?, with: NotePolicy
      render plain: "ok"
    end
  end

  before do
    routes.draw { get "index" => "anonymous#index" }
    allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
      .to receive(:current_account).and_return(member)
  end

  # ──────────────────────────────────────────────────────────────────────────
  # HTML path — resource-policy denial routes to render_resource_not_found
  # ──────────────────────────────────────────────────────────────────────────
  describe "when a resource-policy (NotePolicy) deny fires under HTML Accept" do
    before do
      get :index, params: { different_tenant_id: SecureRandom.uuid }
    end

    it "responds with a redirect (not 200 or 500)" do
      expect(response).to have_http_status(:redirect)
    end

    it "redirects to projects_path — same destination as render_resource_not_found" do
      expect(response).to redirect_to(projects_path)
    end

    it "sets the 'Not found.' flash — NOT the 'You don't have permission' flash" do
      expect(flash[:alert]).to eq("Not found."),
        "Expected render_resource_not_found flash ('Not found.') but got: #{flash[:alert].inspect}. " \
        "NotePolicy is in RESOURCE_POLICIES; cross_tenant_failure? must return true for it."
    end

    it "does NOT set the 'You don't have permission to do that.' flash" do
      expect(flash[:alert]).not_to eq("You don't have permission to do that."),
        "Resource-policy denial routed to render_forbidden instead of render_resource_not_found — " \
        "cross_tenant_failure? returned false for NotePolicy."
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # JSON path — render_resource_not_found returns { "error": "not_found" } 404
  # ──────────────────────────────────────────────────────────────────────────
  describe "when a resource-policy (NotePolicy) deny fires under Accept: application/json" do
    before do
      request.headers["Accept"] = "application/json"
      get :index, params: { different_tenant_id: SecureRandom.uuid }
    end

    it "responds with HTTP 404 Not Found" do
      expect(response).to have_http_status(:not_found)
    end

    it "returns Content-Type application/json" do
      expect(response.media_type).to eq("application/json")
    end

    it "returns exactly { \"error\": \"not_found\" } in the body" do
      body = JSON.parse(response.body)
      expect(body).to eq("error" => "not_found")
    end

    it "body contains no extra keys beyond 'error'" do
      body = JSON.parse(response.body)
      expect(body.keys).to eq([ "error" ])
    end

    it "does NOT return HTTP 403 (resource denial must not be confused with role denial)" do
      expect(response).not_to have_http_status(:forbidden)
    end
  end
end
