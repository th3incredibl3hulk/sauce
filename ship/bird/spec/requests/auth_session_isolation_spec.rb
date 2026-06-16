# frozen_string_literal: true

require "rails_helper"

# Auth-plane isolation: Bird has TWO authentication surfaces — the browser
# session (rodauth :browser config, cookie-backed) and the OAuth Bearer
# (rodauth :main + :oauth config, header-backed). They share an accounts
# table and a controller mount, but the protections must remain isolated:
#
#   - Browser-only routes (/projects, /change-password, /close-account)
#     are gated by ApplicationController's require_account, which reads the
#     rodauth session cookie. A Bearer token must NOT satisfy this guard
#     (covered elsewhere by auth_require_account_spec.rb's skip-list tests).
#
#   - Bearer-only routes (/v1/whoami, /mcp/*) are gated by the controller
#     calling rodauth.require_oauth_authorization. A browser session cookie
#     must NOT satisfy that guard — it is purely a header-based check.
#
# This file pins the second half of that contract. A regression where
# require_oauth_authorization quietly accepted a logged-in browser session
# would let a logged-in user bypass scope checks on /v1/* and /mcp/*.
RSpec.describe "Browser session cannot satisfy require_oauth_authorization", type: :request do
  include FinchTenantSetup

  let(:account_password) { "iso-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: account_password) }

  before do
    # Establish a real, logged-in browser session.
    post "/login", params: { login: account.email, password: account_password }
    # Guard: if login itself fails, every example below would pass vacuously
    # (the 401 on /v1/whoami would be from no session, not from auth-plane isolation).
    raise "setup failed: expected login to redirect to /projects, got #{response.status} #{response.location}" \
      unless response.status == 302 && response.location.to_s.include?("/projects")
  end

  describe "GET /v1/whoami with a browser session cookie but NO Authorization header" do
    it "returns 401 Unauthorized" do
      get "/v1/whoami"
      expect(response).to have_http_status(:unauthorized)
    end

    it "does NOT return 200 (the browser session must not satisfy Bearer auth)" do
      get "/v1/whoami"
      expect(response.status).not_to eq(200)
    end

    it "returns a JSON OAuth error body (same shape as the unauthenticated path)" do
      get "/v1/whoami"
      expect(response.media_type).to eq("application/json")
      body = JSON.parse(response.body)
      expect(body).to have_key("error")
    end

    it "does NOT echo a client_id in the body" do
      get "/v1/whoami"
      body = JSON.parse(response.body)
      expect(body).not_to have_key("client_id")
    end
  end
end
