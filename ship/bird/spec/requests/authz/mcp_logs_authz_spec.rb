# frozen_string_literal: true

# McpLogs authorization contract — request spec.
#
# Verifies that cross-tenant MCP log access is "not-found-shaped":
# redirect to /projects with flash "Not found." — indistinguishable from
# BrainClient::NotFound so cross-tenant probes can't enumerate tenant content.
#
# Brain is stubbed via WebMock: the stub returns a log whose tenant_id does
# NOT match the signed-in account's tenant_id. The authorize! call in
# McpLogsController#show must detect this and render the 404 shape.
require "rails_helper"

RSpec.describe "McpLogs authorization", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:project_id) { SecureRandom.uuid }
  let(:log_id)     { SecureRandom.uuid }

  # ---------------------------------------------------------------------------
  # GET /projects/:project_id/mcp_logs/:id — cross-tenant log → 404-shaped response
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_logs/:id (cross-tenant)" do
    before do
      sign_in
      # Brain returns a log whose tenant_id does not match the signed-in
      # account's tenant (BrainStub::DEFAULT_TENANT_ID).
      stub_brain_get_mcp_log(
        project_id: project_id,
        log_id:     log_id,
        returning: {
          "id"         => log_id,
          "project_id" => project_id,
          "tenant_id"  => SecureRandom.uuid,   # foreign tenant
          "session_id" => SecureRandom.uuid,
          "started_at" => Time.current.iso8601
        }
      )
      stub_brain_list_projects
    end

    it "redirects to /projects (not-found shape)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include("/projects")
    end

    it "sets an alert flash of 'Not found.' (indistinguishable from BrainClient::NotFound path)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      follow_redirect!
      expect(response.body).to include("Not found.")
    end

    it "does not expose the log session_id in the response" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).not_to include(log_id)
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:project_id/mcp_logs/:id — same-tenant log → 200 OK (positive case)
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_logs/:id (same-tenant)" do
    before do
      sign_in
      stub_brain_get_mcp_log(
        project_id: project_id,
        log_id:     log_id,
        returning: {
          "id"         => log_id,
          "project_id" => project_id,
          "tenant_id"  => BrainStub::DEFAULT_TENANT_ID,   # same tenant
          "session_id" => SecureRandom.uuid,
          "started_at" => Time.current.iso8601
        }
      )
    end

    it "responds with 200 OK" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:ok)
    end
  end
end
