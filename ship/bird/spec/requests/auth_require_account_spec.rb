# frozen_string_literal: true

require "rails_helper"

# ApplicationController has a global require_account before_action, with
# explicit skips on HealthzController, WhoamiController, McpProxyController,
# and RodauthController. Tests the shape of that contract:
#   - protected browser routes 302 to /login when anon
#   - skipped controllers keep their own auth, don't 302 to /login
#   - / redirects to /projects → which bounces to /login when anon
RSpec.describe "Browser require_account global guard", type: :request do
  include FinchTenantSetup

  describe "GET /projects (protected) — anonymous" do
    before { stub_request(:get, %r{/v1/projects}).to_return(status: 200, body: { "projects" => [] }.to_json, headers: { "Content-Type" => "application/json" }) }

    it "redirects to /login" do
      get "/projects"
      expect(response).to have_http_status(:found)
      expect(response.location).to include("/login")
    end

    it "stashes a return-to so post-login the user lands back at /projects" do
      get "/projects"
      expect(response.location).to include("/login")

      # rodauth stores the original path in session (login_return_to_requested_location? true).
      # Assert the contract at the point it matters: successful login redirects to /projects,
      # not just to the default login_redirect.
      tenant = Tenant.find_by!(slug: "finch")
      account = ActsAsTenant.without_tenant do
        Account.find_or_create_by!(email: "operator@finch.local") do |a|
          a.tenant = tenant
        end
      end
      account.update_columns(status: Account.statuses[:verified])
      account.set_password("operator-password-change-me")
      account.save!

      post "/login", params: { login: "operator@finch.local", password: "operator-password-change-me",
                               authenticity_token: "ignored", _method: nil }
      # Follow the login redirect; it should land at /projects not /login's default
      expect(response.location.to_s).to include("/projects")
    end
  end

  describe "GET / — anonymous" do
    it "redirects (eventually) to /login" do
      # First hop: / -> /projects (root redirect)
      get "/"
      expect(response).to have_http_status(:found)
      # Second hop: /projects -> /login (require_account)
      first_location = response.location
      expect(first_location).to include("/projects").or include("/login")

      if first_location.include?("/projects")
        # Follow second redirect
        get first_location.sub(/\Ahttps?:\/\/[^\/]+/, "")
        expect(response.location).to include("/login")
      end
    end
  end

  describe "GET /healthz — skip_before_action verified" do
    before do
      WebMock.stub_request(:get, "http://127.0.0.1:8080/healthz")
             .to_return(status: 200, body: { "status" => "ok" }.to_json, headers: { "Content-Type" => "application/json" })
    end

    it "does NOT redirect to /login" do
      get "/healthz"
      expect(response.status).not_to eq(302)
    end

    it "returns 200 OK (proxied from Brain)" do
      get "/healthz"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /v1/whoami with a valid Bearer — skip_before_action verified" do
    let(:client_secret) { "ws-#{SecureRandom.hex(8)}" }
    let!(:application)  { create(:oauth_application, :all_scopes, client_secret: client_secret) }

    def issue_token
      post "/oauth/token",
           params: {
             grant_type: "client_credentials", client_id: application.client_id,
             client_secret: client_secret, scope: "mcp"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded" }
      JSON.parse(response.body).fetch("access_token")
    end

    it "does NOT redirect to /login (Bearer-protected, not browser-session)" do
      bearer = issue_token
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response.status).not_to eq(302)
    end

    it "returns 200" do
      bearer = issue_token
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /mcp/admin/:project_id with a valid Bearer — skip_before_action verified" do
    let(:client_secret) { "mcp-#{SecureRandom.hex(8)}" }
    let!(:application)  { create(:oauth_application, :all_scopes, client_secret: client_secret) }
    let(:project_id)    { "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" }

    def issue_token
      post "/oauth/token",
           params: {
             grant_type: "client_credentials", client_id: application.client_id,
             client_secret: client_secret, scope: "admin"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded" }
      JSON.parse(response.body).fetch("access_token")
    end

    before do
      # Stub Brain so the proxy doesn't try real network. Whatever Brain
      # returns is fine — we only care that the response is NOT a 302 to /login.
      stub_request(:post, %r{/mcp/admin/#{project_id}}).to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })
    end

    it "does NOT redirect to /login" do
      bearer = issue_token
      post "/mcp/admin/#{project_id}", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response.status).not_to eq(302)
    end
  end
end
