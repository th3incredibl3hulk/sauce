# frozen_string_literal: true

# Auth guard — Projects::McpServers must require an authenticated account.
# The ApplicationController-level require_account before_action 302's anon
# requests to /login. These specs deliberately do NOT call `sign_in`.
require "rails_helper"

RSpec.describe "Projects::McpServers requests — unauthenticated", type: :request do
  include FinchTenantSetup

  let(:project_id) { "5e2ef45a-0000-0000-0000-aaaaaaaa11ff" }
  let(:server_id)  { "explore" }

  describe "GET /projects/:project_id/mcp_servers/:id without sign_in" do
    it "redirects to /login (302)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to include("/login")
    end
  end

  describe "PATCH /projects/:project_id/mcp_servers/:id without sign_in" do
    it "redirects to /login (302)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}",
            params:  { server: { description: "anything", active: true } },
            headers: { "Accept" => "text/vnd.turbo-stream.html" }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to include("/login")
    end
  end
end
