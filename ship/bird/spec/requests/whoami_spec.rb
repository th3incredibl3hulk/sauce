# frozen_string_literal: true

require "rails_helper"

# Protected endpoint /v1/whoami.
#
# Proves the validation half of the OAuth loop:
# rodauth.require_oauth_authorization("mcp") on the controller side
# rejects bogus/missing/scope-mismatched bearers and lets valid ones
# through. h6s.5 will replace this temporary endpoint with /mcp/* but
# the auth shape is identical and load-bearing for the demo.
#
# Anchors prereq #1: controllers MUST use rodauth.require_oauth_authorization,
# not a hand-rolled `WHERE token = ?` lookup (the column is bcrypt-hashed).
RSpec.describe "GET /v1/whoami (protected by require_oauth_authorization)", type: :request do
  let(:client_secret) { "secret-#{SecureRandom.hex(8)}" }

  # Rack::Attack throttle counters are cleared before each example by the
  # global before(:each) hook in rails_helper.rb — no per-spec around block needed.

  def issue_token(application:, scope:)
    post "/oauth/token",
         params: {
           grant_type:    "client_credentials",
           client_id:     application.client_id,
           client_secret: client_secret,
           scope:         scope
         },
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }

    raise "token issuance failed (#{response.status}): #{response.body}" unless response.status == 200
    JSON.parse(response.body).fetch("access_token")
  end

  context "with a valid bearer token carrying scope=mcp" do
    let!(:application) { create(:oauth_application, :all_scopes, client_secret: client_secret) }
    let(:bearer)       { issue_token(application: application, scope: "mcp") }

    before do
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
    end

    it "returns 200" do
      expect(response).to have_http_status(:ok)
    end

    it "returns Content-Type application/json" do
      expect(response.media_type).to eq("application/json")
    end

    it "returns the client_id of the issuing OAuth application" do
      body = JSON.parse(response.body)
      expect(body["client_id"]).to eq(application.client_id)
    end

    it "returns the scope bound to the token (mcp)" do
      body = JSON.parse(response.body)
      expect(body["scope"]).to eq("mcp")
    end
  end

  context "with two applications issuing tokens in the same DB" do
    # Identity-swap mutation guard: prove whoami returns the client_id of the
    # bearer's actual issuing application, not a different one (e.g. the most
    # recently created, or the first row). If the controller mutated to
    # `client_id: "stolen"` or to read the wrong record, this catches it.
    let(:secret_a) { "secret-a-#{SecureRandom.hex(8)}" }
    let(:secret_b) { "secret-b-#{SecureRandom.hex(8)}" }
    let!(:app_a)   { create(:oauth_application, :all_scopes, client_secret: secret_a) }
    let!(:app_b)   { create(:oauth_application, :all_scopes, client_secret: secret_b) }

    def issue(app, secret)
      post "/oauth/token",
           params: {
             grant_type:    "client_credentials",
             client_id:     app.client_id,
             client_secret: secret,
             scope:         "mcp"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded" }
      JSON.parse(response.body).fetch("access_token")
    end

    it "returns app_a's client_id when the bearer was issued to app_a" do
      bearer_a = issue(app_a, secret_a)
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer_a}" }
      body = JSON.parse(response.body)
      expect(body["client_id"]).to eq(app_a.client_id)
      expect(body["client_id"]).not_to eq(app_b.client_id)
    end

    it "returns app_b's client_id when the bearer was issued to app_b" do
      bearer_b = issue(app_b, secret_b)
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer_b}" }
      body = JSON.parse(response.body)
      expect(body["client_id"]).to eq(app_b.client_id)
      expect(body["client_id"]).not_to eq(app_a.client_id)
    end
  end

  context "with a valid bearer carrying scope=mcp admin (multi-scope satisfies require mcp)" do
    let!(:application) { create(:oauth_application, :all_scopes, client_secret: client_secret) }
    let(:bearer)       { issue_token(application: application, scope: "mcp admin") }

    it "returns 200 (mcp scope is satisfied by token granting mcp+admin)" do
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response).to have_http_status(:ok)
    end
  end

  context "with a valid bearer that lacks the mcp scope (admin only)" do
    let!(:application) { create(:oauth_application, :all_scopes, client_secret: client_secret) }
    let(:bearer)       { issue_token(application: application, scope: "admin") }

    before do
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
    end

    it "returns 401 Unauthorized" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns a JSON OAuth error body" do
      body = JSON.parse(response.body)
      expect(body).to have_key("error")
    end

    it "does NOT echo client_id (the request must not be processed)" do
      body = JSON.parse(response.body)
      expect(body).not_to have_key("client_id")
    end
  end

  context "with no Authorization header" do
    before do
      get "/v1/whoami"
    end

    it "returns 401 Unauthorized" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns a JSON OAuth error body" do
      body = JSON.parse(response.body)
      expect(body).to have_key("error")
    end

    it "does not return whoami payload" do
      body = JSON.parse(response.body)
      expect(body).not_to have_key("client_id")
    end
  end

  context "with a bogus bearer token (random string, never issued)" do
    before do
      get "/v1/whoami", headers: { "Authorization" => "Bearer BOGUS_INVALID_TOKEN_12345" }
    end

    it "returns 401 Unauthorized" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns a JSON OAuth error body" do
      body = JSON.parse(response.body)
      expect(body).to have_key("error")
    end

    it "does not return whoami payload" do
      body = JSON.parse(response.body)
      expect(body).not_to have_key("client_id")
    end
  end

  context "with a malformed Authorization header (Basic auth, not Bearer)" do
    before do
      get "/v1/whoami",
          headers: { "Authorization" => "Basic #{Base64.strict_encode64('user:pass')}" }
    end

    it "returns 401 Unauthorized (Bearer required)" do
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when guarding the spike Q3 regression (token in DB is bcrypt-hashed)" do
    let!(:application) { create(:oauth_application, :all_scopes, client_secret: client_secret) }

    it "validates by bearer (not by direct DB string match) — proves require_oauth_authorization is in use" do
      bearer = issue_token(application: application, scope: "mcp")

      # The bearer must NOT match any stored token row by raw equality.
      # rodauth-oauth hashes tokens — a direct DB string match must not succeed.
      grant = OauthGrant.find_by(token: bearer)
      expect(grant).to be_nil,
        "found a grant whose token column equals the bearer raw — rodauth-oauth must hash"

      # And the protected endpoint must still accept the bearer.
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response).to have_http_status(:ok)
    end
  end
end
