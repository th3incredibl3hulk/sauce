require "rails_helper"
require "json"

# Live integration smoke for the MCP gateway. Gated by BIRD_INTEGRATION=1.
#
# This is an in-process Rails request spec — it runs Bird's controller stack
# directly and expects a real Brain reachable at FINCH_BRAIN_ADDR (default
# 127.0.0.1:8080). It does NOT work against `make finch-up` (Brain is loopback
# inside the appliance container with no port mapping). Use `make dev` instead
# so a host-process Brain is reachable on 127.0.0.1:8080:
#
#   cd ship && make dev               # in one terminal
#   cd ship/bird && \
#     BIRD_INTEGRATION=1 BIRD_BRAIN_SHARED_SECRET=<your-secret> \
#     bundle exec rspec spec/integration/mcp_proxy_smoke_spec.rb
#
# To smoke-test the appliance shape (`make finch-up`) instead, curl the
# externally-published Bird port directly — see the PR description.
#
# Why this exists alongside the WebMock unit specs: the WebMock specs prove
# the proxy's request shaping in isolation. This one proves the stateless
# streamable-HTTP POST path works end-to-end through actual mcp-go.
RSpec.describe "POST /mcp/admin/:project_id (live Brain)", :integration, type: :request do
  around do |example|
    WebMock.disable_net_connect!(allow_localhost: true)
    example.run
  ensure
    WebMock.disable_net_connect!(allow_localhost: false)
  end

  before do
    skip "set BIRD_INTEGRATION=1 to run live integration smoke" unless ENV["BIRD_INTEGRATION"] == "1"
  end

  let(:tenant)     { ENV.fetch("FINCH_TEST_TENANT", "00000000-0000-0000-0000-0000000000aa") }
  let(:project_id) { "smoke-#{SecureRandom.hex(4)}" }

  # JSON-RPC initialize is the cheapest valid MCP call: it never touches
  # tenant data and returns a deterministic capabilities payload.
  let(:initialize_payload) do
    {
      jsonrpc: "2.0",
      id:      1,
      method:  "initialize",
      params:  {
        protocolVersion: "2025-03-26",
        capabilities:    {},
        clientInfo:      { name: "bird-smoke", version: "0.0.1" }
      }
    }.to_json
  end

  it "round-trips a JSON-RPC initialize through Bird → Brain and back" do
    post "/mcp/admin/#{project_id}",
         params:  initialize_payload,
         headers: {
           "Content-Type"   => "application/json",
           "Accept"         => "application/json, text/event-stream",
           "X-Finch-Tenant" => tenant
         }

    expect(response).to have_http_status(:ok),
      "Bird→Brain smoke failed: status=#{response.status} body=#{response.body[0..500]}"
    expect(response.body).to include("jsonrpc"),
      "expected MCP JSON-RPC envelope in response, got: #{response.body[0..500]}"
  end
end
