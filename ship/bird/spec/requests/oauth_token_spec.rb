require "rails_helper"

# rodauth-oauth client_credentials grant via Bird.
#
# Contract anchored to docs/spike-reports/20260425-h6s13-mcp-stack.md prereqs:
#   #2 token endpoint MUST be /oauth/token (rodauth prefix "/oauth")
#   #3 scopes are the canonical Bird three: mcp, admin, explore
#   #4 issued bearer is opaque to the client; DB stores bcrypt hash
RSpec.describe "POST /oauth/token (client_credentials grant)", type: :request do
  let(:client_secret) { "secret-#{SecureRandom.hex(8)}" }
  let!(:application) do
    create(:oauth_application, :all_scopes, client_secret: client_secret)
  end

  def post_token(params)
    post "/oauth/token",
         params: params,
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }
  end

  describe "endpoint placement (spike prereq #2: prefix /oauth)" do
    it "responds at /oauth/token (not at /token)" do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp"
      )

      # Either success or a structured OAuth error — never a 404.
      expect(response.status).not_to eq(404),
        "rodauth must be configured with prefix \"/oauth\" so /oauth/token resolves"
    end

    it "does NOT serve the token endpoint at /token (must be under /oauth prefix)" do
      post "/token",
           params: {
             grant_type:    "client_credentials",
             client_id:     application.client_id,
             client_secret: client_secret,
             scope:         "mcp"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded" }

      expect(response.status).to eq(404)

      # And /oauth/token MUST exist — proves this is not a vacuous pass from a
      # totally-unconfigured rodauth: the contrast distinguishes
      # "prefix /oauth correctly applied" from "rodauth not mounted at all".
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp"
      )
      expect(response.status).not_to eq(404)
    end
  end

  describe "successful client_credentials issuance" do
    before do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp"
      )
    end

    it "returns 200" do
      expect(response).to have_http_status(:ok)
    end

    it "returns Content-Type application/json" do
      expect(response.media_type).to eq("application/json")
    end

    it "returns a non-empty access_token string in the JSON body" do
      body = JSON.parse(response.body)
      expect(body["access_token"]).to be_a(String)
      expect(body["access_token"]).not_to be_empty
    end

    it "returns token_type=bearer" do
      body = JSON.parse(response.body)
      expect(body["token_type"]).to eq("bearer")
    end

    it "returns a positive integer expires_in" do
      body = JSON.parse(response.body)
      expect(body["expires_in"]).to be_a(Integer)
      expect(body["expires_in"]).to be > 0
    end

    it "returns expires_in within a sane bearer-token TTL window (5min..24h)" do
      # Pins the configured 1h TTL inside a defensible range. Catches
      # regressions to absurdly short (e.g. 1 second) or absurdly long
      # (e.g. 999_999_999) values that the >0 check would silently pass.
      # The window is intentionally wide so legitimate ops tuning between
      # 5 minutes and 24 hours stays green without spec churn.
      body = JSON.parse(response.body)
      expect(body["expires_in"]).to be_between(300, 86_400)
    end

    it "returns expires_in matching the configured 1h TTL exactly" do
      # Tighter pin to the architecture decision: 1-hour access tokens.
      # If h6s introduces refresh tokens or shorter access TTLs, update
      # this spec deliberately rather than relying on the wider window.
      body = JSON.parse(response.body)
      expect(body["expires_in"]).to eq(3600)
    end

    it "echoes the granted scope=mcp" do
      body = JSON.parse(response.body)
      expect(body["scope"]).to eq("mcp")
    end
  end

  describe "failure: invalid client_secret" do
    before do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: "WRONG-#{client_secret}",
        scope:         "mcp"
      )
    end

    it "returns 401 Unauthorized" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "responds with Content-Type application/json on auth failure (only_json?)" do
      # Pins the only_json? true configuration: error bodies must be JSON
      # even though the request didn't send Accept: application/json.
      # Mutating only_json? to false would let rodauth fall back to a
      # redirect/HTML response, which this assertion catches directly.
      expect(response.media_type).to eq("application/json")
    end

    it "returns a JSON OAuth error body with error=invalid_client" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_client")
    end

    it "does not return an access_token in the failure body" do
      body = JSON.parse(response.body)
      expect(body).not_to have_key("access_token")
    end
  end

  describe "failure: unknown grant_type" do
    before do
      post_token(
        grant_type:    "magic_beans",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp"
      )
    end

    it "returns 400 Bad Request" do
      expect(response).to have_http_status(:bad_request)
    end

    it "returns OAuth error=unsupported_grant_type" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("unsupported_grant_type")
    end
  end

  describe "failure: scope outside the application's allowed scopes" do
    let!(:application) do
      # admin-only client trying to ask for mcp scope.
      create(:oauth_application, :admin_only, client_secret: client_secret)
    end

    before do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp"
      )
    end

    it "returns 400 Bad Request" do
      expect(response).to have_http_status(:bad_request)
    end

    it "returns OAuth error=invalid_scope" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_scope")
    end
  end

  describe "failure: undefined Bird scope is rejected even when client lists all scopes" do
    # Anchors prereq #3: only mcp/admin/explore are valid scopes server-wide.
    before do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "godmode"
      )
    end

    it "returns 400 Bad Request" do
      expect(response).to have_http_status(:bad_request)
    end

    it "returns OAuth error=invalid_scope" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_scope")
    end
  end

  describe "failure: missing client_id" do
    before do
      post_token(
        grant_type:    "client_credentials",
        client_secret: client_secret,
        scope:         "mcp"
      )
    end

    it "returns 400 Bad Request (invalid_request — not a 404 from a missing route)" do
      expect(response).to have_http_status(:bad_request)
    end

    it "returns OAuth error=invalid_request (per RFC 6749 §5.2)" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_request")
    end

    it "does not return an access_token" do
      body = JSON.parse(response.body)
      expect(body).not_to have_key("access_token")
    end
  end

  describe "security invariant: stored token is bcrypt-hashed (spike prereq #4 / Q3 finding)" do
    it "stores a hashed token in oauth_grants.token, not the bearer the client received" do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp"
      )

      body = JSON.parse(response.body)
      issued_bearer = body.fetch("access_token")

      grant = OauthGrant.order(:id).last
      expect(grant).not_to be_nil
      expect(grant.token).not_to be_nil
      expect(grant.token).not_to eq(issued_bearer),
        "rodauth-oauth must store tokens hashed; equality with the bearer indicates plaintext storage regression"
    end
  end

  describe "scope grants for multi-scope client" do
    it "issues a token bound to multiple scopes when requested (mcp+admin)" do
      post_token(
        grant_type:    "client_credentials",
        client_id:     application.client_id,
        client_secret: client_secret,
        scope:         "mcp admin"
      )

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      returned_scopes = body["scope"].to_s.split(/[\s,]+/)
      expect(returned_scopes).to include("mcp", "admin")
    end
  end
end
