# frozen_string_literal: true

require "rails_helper"

# Bird MCP gateway hardening specs.
#
# These specs define controller + proxy hardening behaviors. They currently
# FAIL — implementation lives in `McpProxyController` and `McpRackProxy`.
#
# Coverage map:
#   - MissingSecret rescue   → 503 + envelope
#   - Body size cap          → 502 if Brain emits more than 5_000_000 bytes
#   - 502 message sanitize   → no host:port / errno fragments leak
#   - Inbound header allowlist → smuggled HTTP_* headers stripped
#   - Brain security/transport response headers stripped
#   - No X-Forwarded-For appended upstream
#   - Array-valued response headers coerced to a string
#   - Malformed bearer raise → 401, no upstream call
#   - token_scopes splits on single space, not /\s+/
#
# insufficient_scope → 401 + WWW-Authenticate is asserted in
# mcp_proxy_spec.rb — it's a flip of an existing example, not a new addition.
#
# rubocop:disable RSpec/MultipleMemoizedHelpers
RSpec.describe "MCP proxy hardening (Track C)", type: :request do
  let(:project_id)    { "00000000-0000-0000-0000-000000000001" }
  let(:tenant_uuid)   { "00000000-0000-0000-0000-0000000000aa" }
  let(:shared_secret) { "test-shared-secret-#{SecureRandom.hex(8)}" }
  let(:jsonrpc_body)  { JSON.dump(jsonrpc: "2.0", id: 1, method: "tools/list", params: {}) }

  def upstream_url(server)
    "http://127.0.0.1:8080/mcp/#{server}/#{project_id}"
  end

  around do |example|
    prior = ENV["BIRD_BRAIN_SHARED_SECRET"]
    ENV["BIRD_BRAIN_SHARED_SECRET"] = shared_secret
    example.run
  ensure
    ENV["BIRD_BRAIN_SHARED_SECRET"] = prior
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # MissingSecret rescue → 503 + structured envelope
  # ─────────────────────────────────────────────────────────────────────────────
  describe "when BIRD_BRAIN_SHARED_SECRET is unset" do
    around do |example|
      prior_auth = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      prior_secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
      ENV.delete("BIRD_BRAIN_SHARED_SECRET")
      example.run
    ensure
      ENV["BIRD_BRAIN_SHARED_SECRET"] = prior_secret
      Rails.application.config.x.mcp_auth_required = prior_auth
    end

    before do
      WebMock.stub_request(:post, upstream_url("admin")) # safety net
      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
    end

    it "returns 503 Service Unavailable" do
      expect(response).to have_http_status(:service_unavailable)
    end

    it "renders the misconfigured-secret envelope" do
      body = JSON.parse(response.body)
      expect(body).to eq(
        "status" => "error",
        "reason" => "MCP gateway is misconfigured: shared secret not set"
      )
    end

    it "does not call Brain" do
      expect(WebMock).not_to have_requested(:post, upstream_url("admin"))
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Body size cap → 502 when Brain returns more than 5_000_000 bytes
  # ─────────────────────────────────────────────────────────────────────────────
  describe "response body size cap (MCP_MAX_RESPONSE_BYTES = 5_000_000)" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    context "when Brain's body is exactly at the cap (5_000_000 bytes)" do
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: "x" * 5_000_000,
                          headers: { "Content-Type" => "application/octet-stream" })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "passes through with 200 (boundary: at cap is allowed)" do
        expect(response).to have_http_status(:ok)
      end

      it "delivers the full 5_000_000 byte payload" do
        expect(response.body.bytesize).to eq(5_000_000)
      end
    end

    context "when Brain's body is one byte over the cap (5_000_001 bytes)" do
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: "x" * 5_000_001,
                          headers: { "Content-Type" => "application/octet-stream" })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "returns 502 Bad Gateway (boundary: just over cap is rejected)" do
        expect(response).to have_http_status(:bad_gateway)
      end

      it "renders the size-cap envelope with the 5_000_000 byte limit" do
        body = JSON.parse(response.body)
        expect(body["status"]).to eq("error")
        expect(body["reason"]).to match(/exceeded.*5_?000_?000.*bytes/i)
      end
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # 502 message sanitization (no host:port / errno fragments)
  # ─────────────────────────────────────────────────────────────────────────────
  describe "502 envelope does not leak backend internals" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    before do
      err = Errno::ECONNREFUSED.new("Connection refused - connect(2) for 127.0.0.1 port 8080")
      WebMock.stub_request(:post, upstream_url("admin")).to_raise(err)

      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
    end

    it "still returns 502" do
      expect(response).to have_http_status(:bad_gateway)
    end

    it "envelope.reason does NOT contain host, port, or errno fragments" do
      body = JSON.parse(response.body)
      expect(body["reason"]).not_to match(/127\.0\.0\.1|:8080|port 8080|getaddrinfo|connect\(2\)|ECONNREFUSED/)
    end

    it "envelope.reason is a generic upstream-unavailable phrase" do
      body = JSON.parse(response.body)
      expect(body["reason"]).to match(/brain unreachable|upstream unavailable/i)
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Inbound header allow-list (junk client headers do NOT reach Brain)
  # ─────────────────────────────────────────────────────────────────────────────
  describe "inbound header allowlist" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    before do
      WebMock.stub_request(:post, upstream_url("admin"))
             .to_return(status: 200,
                        body: "{}",
                        headers: { "Content-Type" => "application/json" })

      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: {
             "Content-Type"     => "application/json",
             "Accept"           => "application/json",
             "X-Finch-Tenant"   => tenant_uuid,
             "X-Custom-Smuggle" => "payload",
             "X-Forwarded-Host" => "evil.example.com",
             "Cookie"           => "session=leak"
           }
    end

    it "does NOT forward X-Custom-Smuggle to Brain" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with { |req| !req.headers.keys.map(&:downcase).include?("x-custom-smuggle") }
    end

    it "does NOT forward arbitrary X-Forwarded-Host to Brain" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with { |req| !req.headers.keys.map(&:downcase).include?("x-forwarded-host") }
    end

    it "does NOT forward Cookie to Brain" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with { |req| !req.headers.keys.map(&:downcase).include?("cookie") }
    end

    it "DOES forward whitelisted Content-Type" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with(headers: { "Content-Type" => "application/json" })
    end

    it "DOES forward whitelisted X-Finch-Tenant" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with(headers: { "X-Finch-Tenant" => tenant_uuid })
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Strip Brain's security/transport headers from the response
  # ─────────────────────────────────────────────────────────────────────────────
  describe "Brain security/transport headers do not clobber Bird/Rails defaults" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    before do
      WebMock.stub_request(:post, upstream_url("admin"))
             .to_return(status: 200,
                        body: "{}",
                        headers: {
                          "Content-Type"              => "application/json",
                          "X-Frame-Options"           => "DENY",
                          "Content-Security-Policy"   => "default-src 'none'",
                          "Strict-Transport-Security" => "max-age=0",
                          "X-Content-Type-Options"    => "noop",
                          "Referrer-Policy"           => "unsafe-url",
                          "Transfer-Encoding"         => "chunked",
                          "Content-Encoding"          => "gzip"
                        })

      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
    end

    it "does not echo Brain's X-Frame-Options" do
      # Rails default is SAMEORIGIN; if we let Brain's DENY through it would
      # clobber the default and lock the dashboard out of any iframe embedding.
      expect(response.headers["X-Frame-Options"]).not_to eq("DENY")
    end

    it "does not echo Brain's Content-Security-Policy" do
      expect(response.headers["Content-Security-Policy"]).to be_nil
    end

    it "does not echo Brain's Strict-Transport-Security" do
      expect(response.headers["Strict-Transport-Security"]).to be_nil
    end

    it "does not echo Brain's X-Content-Type-Options" do
      # Bird's own middleware sets nosniff; we don't want Brain overriding it.
      expect(response.headers["X-Content-Type-Options"]).not_to eq("noop")
    end

    it "does not echo Brain's Referrer-Policy" do
      expect(response.headers["Referrer-Policy"]).to be_nil
    end

    it "does not echo Brain's Transfer-Encoding (Rack manages this hop-by-hop)" do
      expect(response.headers["Transfer-Encoding"]).to be_nil
    end

    it "does not echo Brain's Content-Encoding" do
      expect(response.headers["Content-Encoding"]).to be_nil
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # No X-Forwarded-For appended on the upstream request
  # ─────────────────────────────────────────────────────────────────────────────
  describe "X-Forwarded-For is not appended on the upstream call" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    before do
      WebMock.stub_request(:post, upstream_url("admin"))
             .to_return(status: 200,
                        body: "{}",
                        headers: { "Content-Type" => "application/json" })

      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
    end

    it "the upstream request has no X-Forwarded-For header" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with { |req| !req.headers.keys.map(&:downcase).include?("x-forwarded-for") }
    end

    # Inverse guard: ensures we're not nuking ALL headers (a mutation that
    # stripped every HTTP_* unconditionally would still pass the XFF check
    # above, but must fail this one).
    it "still forwards Content-Type to Brain" do
      expect(WebMock).to have_requested(:post, upstream_url("admin"))
        .with(headers: { "Content-Type" => "application/json" })
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Coerce array-valued response headers (Rack 3 supports arrays)
  # ─────────────────────────────────────────────────────────────────────────────
  describe "Rack 3 array-valued response headers" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    before do
      # WebMock's :headers hash accepts arrays for repeated values; the
      # underlying Net::HTTP response surfaces them as a single comma-joined
      # string by default. To exercise the array branch directly we drop into
      # a triplet stub via `to_rack`-style headers: simplest path is to stub
      # the `Net::HTTP#request` chain so the rack triplet contains an array.
      WebMock.stub_request(:post, upstream_url("admin"))
             .to_return(status: 200,
                        body: "{}",
                        headers: {
                          "Content-Type" => "application/json",
                          "X-Brain-Hint" => %w[a b]
                        })

      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
    end

    it "still returns 200 (no crash on array header)" do
      expect(response).to have_http_status(:ok)
    end

    it "coerces X-Brain-Hint to a comma-joined string (information preservation)" do
      # Contract is information-preserving join, NOT drop. A mutation that
      # silently omitted unknown response headers would pass a `.or be_nil`
      # version of this assertion — so we narrow to the exact join.
      expect(response.headers["X-Brain-Hint"]).to eq("a, b")
    end

    it "X-Brain-Hint is never an Array on the wire" do
      expect(response.headers["X-Brain-Hint"]).not_to be_a(Array)
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Malformed bearer → 401 (rodauth.authorization_token raise rescued)
  # ─────────────────────────────────────────────────────────────────────────────
  describe "malformed bearer token in auth-enabled mode" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = true
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    # Simulate rodauth.authorization_token raising — this models an
    # internal-rodauth crash on a bizarre token shape (e.g. malformed JWT
    # claims, rodauth-oauth bug, or DB-layer failure inside the lookup).
    # Without an explicit rescue in McpProxyController, this propagates as
    # 500. The contract: any raise from rodauth.authorization_token must be
    # rescued and surfaced as 401 with no upstream call.
    before do
      # instance_double against the configured rodauth subclass — strict
      # verification confirms `authorization_token` is a real method on the
      # class (provided by rodauth-oauth's OauthBase), not a phantom we'd
      # have to stub into the production Rodauth namespace.
      bogus_rodauth = instance_double(RodauthMain)
      allow(bogus_rodauth).to receive(:authorization_token).and_raise(
        StandardError, "rodauth-oauth: malformed token internals"
      )
      allow_any_instance_of(McpProxyController).to receive(:rodauth).and_return(bogus_rodauth) # rubocop:disable RSpec/AnyInstance

      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: {
             "Content-Type"   => "application/json",
             "Authorization"  => "Bearer not.a.real.jwt.value.with.dots",
             "X-Finch-Tenant" => tenant_uuid
           }
    end

    it "returns 401 Unauthorized (does NOT 500)" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "sets WWW-Authenticate: Bearer error=invalid_token (RFC 6750 §3)" do
      # Mutation guard: a bare 401 with no WWW-Authenticate would let the
      # 'returns 401' test pass while violating the RFC 6750 contract.
      expect(response.headers["WWW-Authenticate"]).to eq(%(Bearer error="invalid_token"))
    end

    it "renders the invalid_token envelope" do
      # Mutation guard: an empty body would also satisfy 'no leak'. Pin shape.
      body = JSON.parse(response.body)
      expect(body).to eq("error" => "invalid_token")
    end

    it "envelope.reason does not leak the internal exception message" do
      body = JSON.parse(response.body) rescue {}
      expect(body.to_s).not_to include("rodauth-oauth: malformed token internals")
    end

    it "did not forward the request to Brain" do
      expect(WebMock).not_to have_requested(:post, upstream_url("admin"))
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # D3 — Client-supplied X-Finch-Principal is overridden, not appended.
  # Trust-exploit: a client could try to forge their identity by sending
  # X-Finch-Principal: admin@evilcorp on the inbound. The controller must
  # overwrite this header (rewrite_env sets HTTP_X_FINCH_PRINCIPAL) before
  # the upstream call. We assert the captured upstream request shows the
  # server-determined principal, NOT the forged value.
  # ─────────────────────────────────────────────────────────────────────────────
  describe "D3: client-supplied X-Finch-Principal is overridden, not appended" do
    context "with auth disabled" do
      around do |example|
        prior = Rails.application.config.x.mcp_auth_required
        Rails.application.config.x.mcp_auth_required = false
        example.run
      ensure
        Rails.application.config.x.mcp_auth_required = prior
      end

      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: "{}",
                          headers: { "Content-Type" => "application/json" })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"      => "application/json",
               "X-Finch-Tenant"    => tenant_uuid,
               "X-Finch-Principal" => "admin@evilcorp"
             }
      end

      it "the upstream sees X-Finch-Principal: anonymous (server-set), not the forged value" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "X-Finch-Principal" => "anonymous" })
      end

      it "the upstream does NOT see the forged 'admin@evilcorp' principal" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with { |req|
            (req.headers["X-Finch-Principal"] || req.headers["x-finch-principal"]).to_s != "admin@evilcorp"
          }
      end
    end

    context "with auth enabled and a valid token" do
      let(:plain_secret) { "secret-#{SecureRandom.hex(8)}" }
      let!(:application) { create(:oauth_application, :all_scopes, client_secret: plain_secret) }

      around do |example|
        prior = Rails.application.config.x.mcp_auth_required
        Rails.application.config.x.mcp_auth_required = true
        example.run
      ensure
        Rails.application.config.x.mcp_auth_required = prior
      end

      def issue_token(scope:)
        post "/oauth/token",
             params: {
               grant_type:    "client_credentials",
               client_id:     application.client_id,
               client_secret: plain_secret,
               scope:         scope
             },
             headers: { "Content-Type" => "application/x-www-form-urlencoded" }
        JSON.parse(response.body).fetch("access_token")
      end

      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: "{}",
                          headers: { "Content-Type" => "application/json" })

        bearer = issue_token(scope: "admin")
        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"      => "application/json",
               "Authorization"     => "Bearer #{bearer}",
               "X-Finch-Tenant"    => tenant_uuid,
               "X-Finch-Principal" => "admin@evilcorp"
             }
      end

      it "the upstream sees X-Finch-Principal == OAuth client_id, not the forged value" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "X-Finch-Principal" => application.client_id })
      end

      it "the upstream does NOT see the forged 'admin@evilcorp' principal" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with { |req|
            (req.headers["X-Finch-Principal"] || req.headers["x-finch-principal"]).to_s != "admin@evilcorp"
          }
      end
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # D5 — Inbound Authorization: Bearer <shared_secret> in auth-enabled mode.
  # The shared secret is NOT a valid OAuth token. If the controller ever
  # accidentally pass-through-honored a bearer that matched the upstream
  # secret (i.e., a logic bug that recognizes the secret as a credential),
  # this would be a privilege-escalation backdoor. We pin: shared secret
  # used as a user bearer must be rejected as invalid_token (401).
  # ─────────────────────────────────────────────────────────────────────────────
  describe "D5: inbound Authorization equals BIRD_BRAIN_SHARED_SECRET (auth-enabled)" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = true
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    before do
      post "/mcp/admin/#{project_id}",
           params: jsonrpc_body,
           headers: {
             "Content-Type"   => "application/json",
             "Authorization"  => "Bearer #{shared_secret}",
             "X-Finch-Tenant" => tenant_uuid
           }
    end

    it "returns 401 Unauthorized — shared secret is not a valid OAuth credential" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "did not forward the request to Brain" do
      expect(WebMock).not_to have_requested(:post, upstream_url("admin"))
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # token_scopes splits on a single space (rodauth alignment)
  # ─────────────────────────────────────────────────────────────────────────────
  describe "token_scopes splits on single space, not /\\s+/" do
    let(:controller) { McpProxyController.new }

    it "splits 'admin explore' into ['admin', 'explore']" do
      payload = { scopes: "admin explore" }
      allow(controller).to receive(:rodauth).and_return(double(oauth_grants_scopes_column: :scopes))
      result = controller.send(:token_scopes, payload)
      expect(result).to eq(%w[admin explore])
    end

    it "treats 'admin\\tnotes' (tab) as a single opaque scope (rodauth alignment)" do
      payload = { scopes: "admin\tnotes" }
      allow(controller).to receive(:rodauth).and_return(double(oauth_grants_scopes_column: :scopes))
      result = controller.send(:token_scopes, payload)
      # rodauth-oauth's oauth_scope_separator default is a single space; the
      # tab-containing string is one opaque scope, NOT two scopes.
      expect(result).to eq([ "admin\tnotes" ])
    end

    it "treats double-space as producing an empty middle element (single-space split semantics)" do
      payload = { scopes: "admin  explore" }
      allow(controller).to receive(:rodauth).and_return(double(oauth_grants_scopes_column: :scopes))
      result = controller.send(:token_scopes, payload)
      # split(/ /) on a single literal space preserves the empty token between
      # the two spaces: ["admin", "", "explore"]. This is intentional — it
      # diverges from String#split(" ") (which collapses runs) but faithfully
      # reflects rodauth-oauth's oauth_scope_separator contract (one literal
      # space). The tab-behaviour above is the key mutation guard; this pins
      # the exact split shape so a future refactor to split(" ") is visible.
      expect(result).to eq([ "admin", "", "explore" ])
    end
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers
