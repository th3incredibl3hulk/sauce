# frozen_string_literal: true

# Auth guard — Projects::McpLogs must require an authenticated account.
# The ApplicationController-level require_account before_action 302's anon
# requests to /login. These specs deliberately do NOT call `sign_in`.
require "rails_helper"

RSpec.describe "Project MCP log requests — unauthenticated", type: :request do
  include FinchTenantSetup

  let(:project_id) { "5e2ef45a-0000-0000-0000-000000000011" }
  let(:log_id)     { "11111111-2222-3333-4444-555555555555" }

  describe "GET /projects/:project_id/mcp_logs without sign_in" do
    it "redirects to /login (302)" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to include("/login")
    end
  end

  describe "GET /projects/:project_id/mcp_logs/:id without sign_in" do
    it "redirects to /login (302)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to include("/login")
    end
  end
end
