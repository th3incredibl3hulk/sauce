# frozen_string_literal: true

require "rails_helper"

# RFC 7009 token revocation via POST /oauth/revoke.
#
# Enabled via :oauth_token_revocation in RodauthMain. Specs pin the
# rodauth-oauth v1.6.4 contract:
#
#   - Auth: client_id + client_secret as form params OR HTTP Basic auth.
#   - Missing token param → 400 invalid_request.
#   - Cross-client revocation (token belongs to a different app) → 400 invalid_request.
#   - Already-revoked token → 400 invalid_request (rodauth filters WHERE revoked_at IS NULL;
#     RFC 7009 §2.2 recommends 200 for already-invalid tokens but the gem does not
#     implement that idempotent path — spec intentionally pins the gem behavior).
#   - Success → 200 with { "revoked_at": "<timestamp>", "token": "..." }.
RSpec.describe "POST /oauth/revoke (RFC 7009 token revocation)", type: :request do
  let(:client_secret) { "revoke-secret-#{SecureRandom.hex(8)}" }
  let!(:application) do
    create(:oauth_application, :all_scopes, client_secret: client_secret)
  end

  # Issue a bearer token for the application under test.
  def issue_token(app: application, secret: client_secret, scope: "mcp")
    post "/oauth/token",
         params: {
           grant_type:    "client_credentials",
           client_id:     app.client_id,
           client_secret: secret,
           scope:         scope
         },
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }

    raise "token issuance failed (#{response.status}): #{response.body}" unless response.status == 200

    JSON.parse(response.body).fetch("access_token")
  end

  # POST /oauth/revoke with form-encoded client credentials (rodauth-oauth default).
  def post_revoke(token:, app: application, secret: client_secret)
    post "/oauth/revoke",
         params: {
           token:         token,
           client_id:     app.client_id,
           client_secret: secret
         },
         headers: { "Content-Type" => "application/x-www-form-urlencoded",
                    "Accept"       => "application/json" }
  end

  # ---------------------------------------------------------------------------
  # 1. Successful revocation of a valid, un-used access token
  # ---------------------------------------------------------------------------
  describe "revoking a valid access token (happy path)" do
    let(:bearer) { issue_token }

    before { post_revoke(token: bearer) }

    it "returns 200 OK" do
      expect(response.status).to eq(200)
    end

    it "returns Content-Type application/json" do
      expect(response.media_type).to eq("application/json")
    end

    it "returns a JSON body with a revoked_at timestamp" do
      body = JSON.parse(response.body)
      expect(body).to have_key("revoked_at")
      expect(body["revoked_at"]).not_to be_nil
    end

    it "returns a JSON body echoing the revoked token value" do
      body = JSON.parse(response.body)
      expect(body).to have_key("token")
    end

    it "sets revoked_at on the OauthGrant record in the database" do
      # Verify the revocation is persisted — not just a response artifact.
      grant = OauthGrant.order(:id).last
      expect(grant).not_to be_nil
      expect(grant.revoked_at).not_to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # 2. After revocation, using the token on a protected endpoint returns 401
  # ---------------------------------------------------------------------------
  describe "using a revoked token on GET /v1/whoami" do
    let(:bearer) { issue_token }

    before do
      # First revoke the token — raise a descriptive error if revocation fails
      # rather than silently proceeding with an unrevoked token.
      post_revoke(token: bearer)
      unless response.status == 200
        raise "revocation must succeed before testing the revoked bearer (got #{response.status})"
      end
    end

    it "returns 401 Unauthorized when the revoked bearer is presented" do
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response.status).to eq(401)
    end

    it "returns a JSON OAuth error body (not a whoami payload)" do
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      body = JSON.parse(response.body)
      expect(body).to have_key("error")
      expect(body).not_to have_key("client_id")
    end
  end

  # ---------------------------------------------------------------------------
  # 3. Revoking an already-revoked token — rodauth-oauth default behavior
  #
  # RFC 7009 §2.2 recommends 200 for already-invalid tokens, but rodauth-oauth
  # v1.6.4 filters revoked grants out via valid_oauth_grant_ds (WHERE revoked_at
  # IS NULL), so the second revocation returns 400 invalid_request.
  # This spec pins the actual gem behavior; if the implementation adds RFC-7009
  # §2.2 idempotency, this spec should be updated to expect 200.
  # ---------------------------------------------------------------------------
  describe "revoking an already-revoked token (rodauth-oauth default: 400)" do
    let(:bearer) { issue_token }

    before do
      post_revoke(token: bearer)
      unless response.status == 200
        raise "first revocation must succeed (got #{response.status})"
      end
    end

    it "returns 400 on the second revocation attempt (grant no longer visible)" do
      post_revoke(token: bearer)
      expect(response.status).to eq(400)
    end

    it "returns error=invalid_request on the second attempt" do
      post_revoke(token: bearer)
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_request")
    end
  end

  # ---------------------------------------------------------------------------
  # 4. Revoking a token that belongs to a different client returns 400
  #    (rodauth-oauth: grant lookup is scoped to the authenticating application)
  # ---------------------------------------------------------------------------
  describe "revoking a token belonging to a different client_id" do
    let(:secret_b) { "revoke-secret-b-#{SecureRandom.hex(8)}" }
    let!(:app_b) { create(:oauth_application, :all_scopes, client_secret: secret_b) }

    # Issue a token for app_b.
    let(:bearer_b) { issue_token(app: app_b, secret: secret_b) }

    before do
      # Authenticate as app_a but try to revoke a token that was issued to app_b.
      post_revoke(token: bearer_b, app: application, secret: client_secret)
    end

    it "returns 400 (cross-client revocation is rejected)" do
      expect(response.status).to eq(400)
    end

    it "returns error=invalid_request" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_request")
    end

    it "does NOT revoke the token — it is still usable on GET /v1/whoami" do
      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer_b}" }
      expect(response.status).to eq(200)
    end
  end

  # ---------------------------------------------------------------------------
  # 5. Missing token param returns 400 invalid_request
  # ---------------------------------------------------------------------------
  describe "POST /oauth/revoke without the token param" do
    before do
      post "/oauth/revoke",
           params: {
             client_id:     application.client_id,
             client_secret: client_secret
             # deliberately omit `token`
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded",
                      "Accept"       => "application/json" }
    end

    it "returns 400 Bad Request" do
      expect(response.status).to eq(400)
    end

    it "returns Content-Type application/json" do
      expect(response.media_type).to eq("application/json")
    end

    it "returns error=invalid_request" do
      body = JSON.parse(response.body)
      expect(body["error"]).to eq("invalid_request")
    end
  end

  # ---------------------------------------------------------------------------
  # 6. Revoke with HTTP Basic auth (RFC 6749 §2.3.1 credential path)
  # ---------------------------------------------------------------------------
  describe "POST /oauth/revoke with Authorization: Basic credentials" do
    # Send client credentials only as HTTP Basic auth header; omit form params.
    def post_revoke_basic(token:, app: application, secret: client_secret)
      credentials = Base64.strict_encode64("#{app.client_id}:#{secret}")
      post "/oauth/revoke",
           params: { token: token },
           headers: {
             "Content-Type"  => "application/x-www-form-urlencoded",
             "Accept"        => "application/json",
             "Authorization" => "Basic #{credentials}"
           }
    end

    let(:bearer) { issue_token }

    it "returns 200 when client credentials are supplied via Basic auth header" do
      post_revoke_basic(token: bearer)
      expect(response.status).to eq(200)
    end

    it "the token is unusable on GET /v1/whoami after Basic-auth revocation" do
      post_revoke_basic(token: bearer)
      unless response.status == 200
        raise "Basic-auth revocation must succeed before testing the revoked bearer (got #{response.status})"
      end

      get "/v1/whoami", headers: { "Authorization" => "Bearer #{bearer}" }
      expect(response.status).to eq(401)
    end
  end

  # ---------------------------------------------------------------------------
  # 7. Revoke with wrong client credentials returns an auth error (not 200/404)
  # ---------------------------------------------------------------------------
  describe "POST /oauth/revoke with wrong client credentials" do
    let(:bearer) { issue_token }

    before do
      post "/oauth/revoke",
           params: {
             token:         bearer,
             client_id:     application.client_id,
             client_secret: "#{client_secret}-WRONG"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded",
                      "Accept"       => "application/json" }
    end

    it "returns neither 200 nor 404 (expect 401 or 400)" do
      expect(response.status).not_to eq(200)
      expect(response.status).not_to eq(404)
    end
  end

  # ---------------------------------------------------------------------------
  # 8. Endpoint must exist — routes to /oauth/revoke (not 404)
  # ---------------------------------------------------------------------------
  describe "endpoint routing — /oauth/revoke must be mounted" do
    it "does not return 404 for POST /oauth/revoke" do
      # A request without valid credentials will still return some OAuth error,
      # but must NOT be a routing 404.
      post "/oauth/revoke",
           params: { client_id: application.client_id,
                     client_secret: client_secret,
                     token: "any-token" },
           headers: { "Content-Type" => "application/x-www-form-urlencoded",
                      "Accept"       => "application/json" }
      expect(response.status).not_to eq(404)
    end
  end
end
