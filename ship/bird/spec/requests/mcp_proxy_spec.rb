# frozen_string_literal: true

require "rails_helper"

# Bird MCP gateway request specs.
#
# These specs define the contract for `McpProxyController`, which proxies
# `POST /mcp/admin/:project_id` and `POST /mcp/explore/:project_id` to Brain's
# loopback MCP endpoints (`http://127.0.0.1:8080/mcp/{admin,explore}/<pid>`).
#
# Fake Brain wiring:
#   We use WebMock to stub the upstream call. WebMock captures the outbound
#   request envelope (method, path, headers, body) so we can assert that Bird:
#     - forwarded the body verbatim
#     - stripped the inbound Authorization header and substituted the shared secret
#     - injected X-Finch-Principal
#     - forwarded the inbound X-Finch-Tenant header
#
# Auth-flag toggle:
#   Two modes, controlled by `Rails.application.config.x.mcp_auth_required`.
#     - false (default): controller forwards unconditionally; principal = "anonymous".
#     - true:  controller calls `rodauth.require_oauth_authorization(scope)` first.
#   We toggle via `around` blocks so each example sees an isolated config and ENV.
#
# Tenant header:
#   Brain's RequireTenant middleware reads `X-Finch-Tenant` (a parseable UUID).
#   Bird forwards whatever the inbound MCP client sent; it does not mint or default
#   tenant UUIDs in v1.
#
# rubocop-rspec: this is a contract spec for a multi-shape gateway (two servers,
# two auth modes, multiple response shapes). The MultipleMemoizedHelpers cap is
# tuned for unit specs; here, splitting into smaller files would obscure the
# auth-on/off symmetry without reducing genuine memoized state.
# rubocop:disable RSpec/MultipleMemoizedHelpers
RSpec.describe "MCP proxy (POST /mcp/{admin,explore}/:project_id)", type: :request do
  let(:project_id)    { "00000000-0000-0000-0000-000000000001" }
  let(:tenant_uuid)   { "00000000-0000-0000-0000-0000000000aa" }
  let(:shared_secret) { "test-shared-secret-#{SecureRandom.hex(8)}" }
  let(:jsonrpc_body)  { JSON.dump(jsonrpc: "2.0", id: 1, method: "tools/list", params: {}) }

  def upstream_url(server)
    "http://127.0.0.1:8080/mcp/#{server}/#{project_id}"
  end

  def brain_json_body
    JSON.dump(jsonrpc: "2.0", id: 1, result: { tools: [] })
  end

  def sse_response_body
    "event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"chunk\":1}}\n\n" \
    "event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"chunk\":2}}\n\n"
  end

  def issue_token(application:, plain_secret:, scope:)
    post "/oauth/token",
         params: {
           grant_type:    "client_credentials",
           client_id:     application.client_id,
           client_secret: plain_secret,
           scope:         scope
         },
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }

    raise "token issuance failed (#{response.status}): #{response.body}" unless response.status == 200
    JSON.parse(response.body).fetch("access_token")
  end

  around do |example|
    prior = ENV["BIRD_BRAIN_SHARED_SECRET"]
    ENV["BIRD_BRAIN_SHARED_SECRET"] = shared_secret
    example.run
  ensure
    ENV["BIRD_BRAIN_SHARED_SECRET"] = prior
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Auth-disabled mode (default)
  # ─────────────────────────────────────────────────────────────────────────────
  context "with mcp_auth_required = false (auth disabled)" do
    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = false
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    describe "POST /mcp/admin/:project_id (happy path)" do
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: brain_json_body,
                          headers: { "Content-Type" => "application/json" })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "Authorization"  => "Bearer should-be-stripped",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns Brain's status code (200)" do
        expect(response).to have_http_status(:ok)
      end

      it "returns Brain's response body verbatim" do
        expect(response.body).to eq(brain_json_body)
      end

      it "forwards the request body verbatim to Brain" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(body: jsonrpc_body)
      end

      it "strips the inbound Authorization and substitutes Bearer <BIRD_BRAIN_SHARED_SECRET>" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "Authorization" => "Bearer #{shared_secret}" })
      end

      it "injects X-Finch-Principal: anonymous when auth is disabled" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "X-Finch-Principal" => "anonymous" })
      end

      it "forwards the inbound X-Finch-Tenant header to Brain" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "X-Finch-Tenant" => tenant_uuid })
      end
    end

    describe "POST /mcp/admin/:project_id with SSE (text/event-stream) response" do
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: sse_response_body,
                          headers: { "Content-Type" => "text/event-stream" })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns 200" do
        expect(response).to have_http_status(:ok)
      end

      it "preserves Content-Type: text/event-stream" do
        expect(response.media_type).to eq("text/event-stream")
      end

      it "surfaces the SSE body bytes (event boundaries preserved)" do
        expect(response.body).to eq(sse_response_body)
      end

      it "carries both SSE events in the body" do
        expect(response.body.scan(/^event: message$/).size).to eq(2)
      end
    end

    describe "POST /mcp/admin/:project_id when Brain returns 5xx" do
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 503,
                          body: "brain unavailable",
                          headers: { "Content-Type" => "text/plain" })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "surfaces the upstream 5xx status (no error mapping)" do
        expect(response).to have_http_status(503)
      end

      it "surfaces the upstream body" do
        expect(response.body).to eq("brain unavailable")
      end
    end

    describe "POST /mcp/admin/:project_id when Brain is unreachable (connection refused)" do
      before do
        WebMock.stub_request(:post, upstream_url("admin")).to_raise(Errno::ECONNREFUSED)

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "returns 502 Bad Gateway" do
        expect(response).to have_http_status(:bad_gateway)
      end

      # Mutation guard: the 502 envelope is part of the MCP gateway contract.
      # If render drops :status or :reason, MCP clients lose actionable signal.
      it "returns a JSON error envelope with status and reason" do
        body = JSON.parse(response.body)
        expect(body).to include("status" => "error")
        expect(body["reason"]).to match(/brain unreachable/)
      end
    end

    # Coverage of NETWORK_FAILURES beyond ECONNREFUSED.
    # Each entry in McpRackProxy::NETWORK_FAILURES must funnel into the same
    # 502 + sanitized envelope. Iterating proves no single failure class has
    # been silently dropped from the rescue list.
    [ Net::ReadTimeout, Errno::EHOSTUNREACH, SocketError ].each do |failure_class|
      describe "POST /mcp/admin/:project_id when Brain raises #{failure_class}" do
        before do
          WebMock.stub_request(:post, upstream_url("admin")).to_raise(failure_class)

          post "/mcp/admin/#{project_id}",
               params: jsonrpc_body,
               headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
        end

        it "returns 502 Bad Gateway" do
          expect(response).to have_http_status(:bad_gateway)
        end

        it "renders the sanitized brain-unreachable envelope" do
          body = JSON.parse(response.body)
          expect(body).to include("status" => "error", "reason" => "brain unreachable")
        end

        it "envelope.reason does not leak host, port, or errno fragments" do
          body = JSON.parse(response.body)
          expect(body["reason"]).not_to match(/127\.0\.0\.1|:8080|port 8080|getaddrinfo/)
        end
      end
    end

    describe "POST /mcp/admin/:project_id?evil=1&cmd=dropdb (query string is blanked)" do
      # The proxy intentionally drops query params (rewrite_env sets
      # QUERY_STRING = ""). MCP streamable HTTP doesn't use query params on
      # the transport endpoint; forwarding them would expand Bird's trust
      # surface for no benefit. Capture the upstream request and assert the
      # captured URI has no query.
      let(:captured) { [] }

      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: brain_json_body,
                          headers: { "Content-Type" => "application/json" })

        WebMock.after_request do |req, _res|
          captured << req if req.uri.path == "/mcp/admin/#{project_id}"
        end

        post "/mcp/admin/#{project_id}?evil=1&cmd=dropdb",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      after { WebMock.reset_callbacks }

      it "captured an upstream request to Brain" do
        expect(captured.size).to eq(1)
      end

      it "the upstream request URI has an empty query string" do
        expect(captured.first.uri.query.to_s).to eq("")
      end

      it "the upstream request URI does not contain the evil/cmd params" do
        expect(captured.first.uri.to_s).not_to match(/evil=1|cmd=dropdb/)
      end
    end

    describe "POST /mcp/admin/:project_id strips disallowed response headers from Brain" do
      # Mutation guard: defense-in-depth header allowlist. If McpRackProxy
      # stops stripping Set-Cookie/Server/X-Powered-By, this regression
      # surfaces immediately.
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: "{}",
                          headers: {
                            "Content-Type" => "application/json",
                            "Set-Cookie"   => "leak=1; Path=/",
                            "Server"       => "fingerprint/1.0",
                            "X-Powered-By" => "Brain"
                          })

        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "does not echo Set-Cookie to the MCP client" do
        expect(response.headers["Set-Cookie"]).to be_nil
      end

      it "does not echo Server to the MCP client" do
        expect(response.headers["Server"]).to be_nil
      end

      it "does not echo X-Powered-By to the MCP client" do
        expect(response.headers["X-Powered-By"]).to be_nil
      end
    end

    describe "POST /mcp/explore/:project_id (symmetric coverage)" do
      # Mutation guard: prior coverage skewed toward /admin. If a regression
      # makes /explore forward the inbound Authorization or set the wrong
      # principal, /admin specs would not catch it.
      before do
        WebMock.stub_request(:post, upstream_url("explore"))
               .to_return(status: 200,
                          body: brain_json_body,
                          headers: { "Content-Type" => "application/json" })

        post "/mcp/explore/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "Authorization"  => "Bearer should-be-stripped",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns 200" do
        expect(response).to have_http_status(:ok)
      end

      it "substitutes the shared secret on the upstream call" do
        expect(WebMock).to have_requested(:post, upstream_url("explore"))
          .with(headers: { "Authorization" => "Bearer #{shared_secret}" })
      end

      it "injects X-Finch-Principal: anonymous" do
        expect(WebMock).to have_requested(:post, upstream_url("explore"))
          .with(headers: { "X-Finch-Principal" => "anonymous" })
      end
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Auth-enabled mode
  # ─────────────────────────────────────────────────────────────────────────────
  context "with mcp_auth_required = true (auth enabled)" do
    let(:plain_secret) { "secret-#{SecureRandom.hex(8)}" }
    let!(:application) { create(:oauth_application, :all_scopes, client_secret: plain_secret) }

    around do |example|
      prior = Rails.application.config.x.mcp_auth_required
      Rails.application.config.x.mcp_auth_required = true
      example.run
    ensure
      Rails.application.config.x.mcp_auth_required = prior
    end

    describe "POST /mcp/admin/:project_id without a bearer token" do
      before do
        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "returns 401 Unauthorized" do
        expect(response).to have_http_status(:unauthorized)
      end

      it "did not forward the request to Brain" do
        expect(WebMock).not_to have_requested(:post, upstream_url("admin"))
      end
    end

    describe "POST /mcp/admin/:project_id with an explore-scope token (wrong scope)" do
      # RFC 6750 §3.1: an OAuth-protected resource that receives a token with
      # insufficient scope MUST respond 401 + WWW-Authenticate: Bearer
      # error="insufficient_scope", scope="<required>". This was previously a
      # 403 with a Bird-shaped envelope; the current behavior aligns with the
      # spec so MCP clients with off-the-shelf OAuth handlers behave correctly.
      before do
        bearer = issue_token(application: application, plain_secret: plain_secret, scope: "explore")
        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "Authorization"  => "Bearer #{bearer}",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns 401 Unauthorized per RFC 6750 §3.1 (insufficient_scope)" do
        expect(response).to have_http_status(:unauthorized)
      end

      it "sets WWW-Authenticate: Bearer error=\"insufficient_scope\", scope=\"admin\"" do
        header = response.headers["WWW-Authenticate"].to_s
        expect(header).to match(/\ABearer\b/)
        expect(header).to include('error="insufficient_scope"')
        expect(header).to include('scope="admin"')
      end

      it "returns a JSON envelope identifying the insufficient_scope error and required scope" do
        body = JSON.parse(response.body)
        expect(body["error"]).to eq("insufficient_scope")
        expect(body["scope"]).to eq("admin")
      end

      it "did not forward the request to Brain" do
        expect(WebMock).not_to have_requested(:post, upstream_url("admin"))
      end
    end

    # /mcp/explore auth-on suite (mirror of /mcp/admin auth-on).
    describe "POST /mcp/explore/:project_id without a bearer token" do
      before do
        post "/mcp/explore/#{project_id}",
             params: jsonrpc_body,
             headers: { "Content-Type" => "application/json", "X-Finch-Tenant" => tenant_uuid }
      end

      it "returns 401 Unauthorized" do
        expect(response).to have_http_status(:unauthorized)
      end

      it "did not forward the request to Brain" do
        expect(WebMock).not_to have_requested(:post, upstream_url("explore"))
      end
    end

    describe "POST /mcp/explore/:project_id with an admin-scope token (wrong scope)" do
      # Inverse of the existing /admin wrong-scope spec: explore endpoint with
      # admin-scope token must surface insufficient_scope, scope="explore".
      before do
        bearer = issue_token(application: application, plain_secret: plain_secret, scope: "admin")
        post "/mcp/explore/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "Authorization"  => "Bearer #{bearer}",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns 401 Unauthorized per RFC 6750 §3.1 (insufficient_scope)" do
        expect(response).to have_http_status(:unauthorized)
      end

      it "sets WWW-Authenticate: Bearer error=\"insufficient_scope\", scope=\"explore\"" do
        header = response.headers["WWW-Authenticate"].to_s
        expect(header).to match(/\ABearer\b/)
        expect(header).to include('error="insufficient_scope"')
        expect(header).to include('scope="explore"')
      end

      it "returns a JSON envelope identifying insufficient_scope and required scope=\"explore\"" do
        body = JSON.parse(response.body)
        expect(body["error"]).to eq("insufficient_scope")
        expect(body["scope"]).to eq("explore")
      end

      it "did not forward the request to Brain" do
        expect(WebMock).not_to have_requested(:post, upstream_url("explore"))
      end
    end

    describe "POST /mcp/explore/:project_id with a valid explore-scope token" do
      before do
        WebMock.stub_request(:post, upstream_url("explore"))
               .to_return(status: 200,
                          body: brain_json_body,
                          headers: { "Content-Type" => "application/json" })

        bearer = issue_token(application: application, plain_secret: plain_secret, scope: "explore")
        post "/mcp/explore/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "Authorization"  => "Bearer #{bearer}",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns 200 (forwarded)" do
        expect(response).to have_http_status(:ok)
      end

      it "forwards Brain's body verbatim" do
        expect(response.body).to eq(brain_json_body)
      end

      it "sets X-Finch-Principal to the OAuth application client_id" do
        expect(WebMock).to have_requested(:post, upstream_url("explore"))
          .with(headers: { "X-Finch-Principal" => application.client_id })
      end
    end

    describe "POST /mcp/admin/:project_id with a valid admin-scope token" do
      before do
        WebMock.stub_request(:post, upstream_url("admin"))
               .to_return(status: 200,
                          body: brain_json_body,
                          headers: { "Content-Type" => "application/json" })

        bearer = issue_token(application: application, plain_secret: plain_secret, scope: "admin")
        post "/mcp/admin/#{project_id}",
             params: jsonrpc_body,
             headers: {
               "Content-Type"   => "application/json",
               "Authorization"  => "Bearer #{bearer}",
               "X-Finch-Tenant" => tenant_uuid
             }
      end

      it "returns 200 (forwarded)" do
        expect(response).to have_http_status(:ok)
      end

      it "swaps the inbound bearer for Bearer <BIRD_BRAIN_SHARED_SECRET> on the upstream call" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "Authorization" => "Bearer #{shared_secret}" })
      end

      it "sets X-Finch-Principal to the OAuth application client_id" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "X-Finch-Principal" => application.client_id })
      end

      it "forwards the inbound X-Finch-Tenant header to Brain" do
        expect(WebMock).to have_requested(:post, upstream_url("admin"))
          .with(headers: { "X-Finch-Tenant" => tenant_uuid })
      end
    end
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers
