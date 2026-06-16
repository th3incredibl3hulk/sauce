# frozen_string_literal: true

# McpServersController request spec — master/detail Turbo Frame UI.
#
# Routes asserted (declared during GREEN, scoped under projects):
#   GET   /projects/:project_id/mcp_servers/:id    -> mcp_servers#show
#   PATCH /projects/:project_id/mcp_servers/:id    -> mcp_servers#update
#
# The show action renders the right-pane edit form inside the
# turbo-frame#mcp-server-detail frame.
#
# The update action returns a Turbo Stream response that replaces TWO
# frames simultaneously on success (right pane + left summary row);
# on validation/upstream error it replaces ONLY the right pane.
require "rails_helper"

RSpec.describe "Projects::McpServers requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  before { sign_in }

  let(:project_id) { "5e2ef45a-0000-0000-0000-aaaaaaaa11ff" }
  let(:server_id)  { "explore" }
  let(:server) do
    {
      "server_id"   => server_id,
      "active"      => true,
      "description" => "Exploration server",
      "updated_at"  => "2026-01-01T00:00:00Z"
    }
  end
  let(:other_server) do
    {
      "server_id"   => "admin",
      "active"      => false,
      "description" => "Admin server",
      "updated_at"  => "2026-01-02T00:00:00Z"
    }
  end

  # ---------------------------------------------------------------------------
  # Helper to construct Brain MCP servers URLs for assertions
  # ---------------------------------------------------------------------------
  def brain_mcp_servers_url
    "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers"
  end

  def brain_mcp_server_url(sid)
    "#{brain_mcp_servers_url}/#{sid}"
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:project_id/mcp_servers/:id
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_servers/:id" do
    context "when the requested server exists in the Brain list" do
      before { stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ]) }

      it "responds with 200 OK" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders a turbo-frame with id 'mcp-server-detail' (frame-isolated content)" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-server-detail("|')/)
      end

      it "renders the edit form inside the detail frame pointing to project_mcp_server_path" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        # PATCH submission via Rails' _method=patch convention.
        expect(response.body).to include("/projects/#{project_id}/mcp_servers/#{server_id}")
        expect(response.body).to match(/name=("|')_method("|')[^>]+value=("|')patch("|')/i)
      end

      it "renders the description textarea pre-populated with the current server description" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        # Field name is server[description]; textarea value is between open/close tags.
        expect(response.body).to match(
          /name=("|')server\[description\]("|')[^>]*>\s*Exploration server\s*<\/textarea>/
        )
      end
    end

    context "when the requested server is NOT in the Brain list" do
      before { stub_brain_list_mcp_servers(project_id: project_id, returning: [ other_server ]) }

      it "responds with 404 Not Found AND has called Brain to list servers (proves the controller ran)" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        expect(response).to have_http_status(:not_found)
        # Force the test to fail when the route is unimplemented (the routing
        # layer 404s without ever calling Brain).
        expect(WebMock).to have_requested(:get, brain_mcp_servers_url)
      end
    end

    context "when Brain is unavailable on list_mcp_servers" do
      before { stub_brain_list_mcp_servers_unavailable(project_id: project_id) }

      it "responds with 503 Service Unavailable" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        expect(response).to have_http_status(:service_unavailable)
      end
    end

    # NotFound IS-A UpstreamError; the controller must rescue it BEFORE the
    # generic UpstreamError rescue or a project-level 404 collapses to 503.
    # Pinning this to 404 prevents an order-swap mutation in the rescue chain.
    context "when Brain returns 404 for the project itself" do
      before { stub_brain_list_mcp_servers_project_not_found(project_id: project_id) }

      it "responds with 404 Not Found (NOT 503) so a stale project link surfaces correctly" do
        get "/projects/#{project_id}/mcp_servers/#{server_id}"
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /projects/:project_id/mcp_servers/:id
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:project_id/mcp_servers/:id" do
    let(:turbo_stream_accept) { { "Accept" => "text/vnd.turbo-stream.html" } }
    let(:updated_server) do
      server.merge("description" => "Updated description", "updated_at" => "2026-01-02T03:04:05Z")
    end

    context "when Brain update succeeds" do
      before do
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        stub_brain_update_mcp_server_ok(project_id: project_id, server_id: server_id, returning: updated_server)
      end

      it "responds with 200 OK" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Updated description", active: "1" } },
              headers: turbo_stream_accept
        expect(response).to have_http_status(:ok)
      end

      it "responds with Content-Type text/vnd.turbo-stream.html" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Updated description", active: "1" } },
              headers: turbo_stream_accept
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end

      it "includes a turbo-stream replace targeting 'mcp-server-detail' (right pane)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Updated description", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to match(
          /<turbo-stream[^>]+action=("|')replace("|')[^>]+target=("|')mcp-server-detail("|')/
        )
      end

      it "includes a turbo-stream replace targeting 'mcp-server-{id}' (left summary row)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Updated description", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to match(
          /<turbo-stream[^>]+action=("|')replace("|')[^>]+target=("|')mcp-server-#{server_id}("|')/
        )
      end

      it "emits exactly TWO turbo-stream elements (right pane + left row)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Updated description", active: "1" } },
              headers: turbo_stream_accept
        count = response.body.scan(/<turbo-stream\b/).size
        expect(count).to eq(2)
      end

      # Locks the body of the outbound PATCH so that a mutation in
      # patch_active/patch_description (e.g. inverting the "1" check or
      # dropping the description) is caught at the controller seam, not just
      # at the BrainClient unit layer. Without this, the WebMock stub returns
      # 200 regardless of body and the controller-level mutation goes silent.
      it "forwards active=true and description from server[…] params to Brain" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Updated description", active: "1" } },
              headers: turbo_stream_accept
        expect(WebMock).to have_requested(:patch, brain_mcp_server_url(server_id))
          .with(body: { "active" => true, "description" => "Updated description" }.to_json)
          .once
      end

      it "forwards active=false when the active checkbox is unchecked (server[active] absent)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "Anything" } },
              headers: turbo_stream_accept
        expect(WebMock).to have_requested(:patch, brain_mcp_server_url(server_id))
          .with(body: { "active" => false, "description" => "Anything" }.to_json)
          .once
      end

      # Legacy top-level params (no `server[…]` namespace). The controller
      # comments document this as an explicit back-compat path; lock it so a
      # mutation that drops the `if params[:server].present?` guard or
      # otherwise breaks the fallback is caught here, not silently in prod.
      it "forwards top-level active=\"1\"/description when server[…] params are absent (legacy path)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { active: "1", description: "Legacy callsite" },
              headers: turbo_stream_accept
        expect(WebMock).to have_requested(:patch, brain_mcp_server_url(server_id))
          .with(body: { "active" => true, "description" => "Legacy callsite" }.to_json)
          .once
      end

      it "forwards active=false on the legacy path when active is absent" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { description: "Legacy callsite" },
              headers: turbo_stream_accept
        expect(WebMock).to have_requested(:patch, brain_mcp_server_url(server_id))
          .with(body: { "active" => false, "description" => "Legacy callsite" }.to_json)
          .once
      end
    end

    context "when Brain returns a validation error (422)" do
      before do
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        stub_brain_update_mcp_server_validation_error(project_id: project_id, server_id: server_id, message: "description too long")
      end

      it "responds with 422 Unprocessable Entity" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "responds with Content-Type text/vnd.turbo-stream.html" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end

      it "includes a turbo-stream replace targeting 'mcp-server-detail' (right pane only)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to match(
          /<turbo-stream[^>]+action=("|')replace("|')[^>]+target=("|')mcp-server-detail("|')/
        )
      end

      it "does NOT include a turbo-stream replace for the left summary row (but DOES include the right-pane one)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        # Positive prefix: test setup must have executed and produced the
        # right-pane stream (so the negative assertion doesn't pass vacuously
        # when the route is unimplemented).
        expect(response.body).to match(
          /<turbo-stream[^>]+target=("|')mcp-server-detail("|')/
        )
        expect(response.body).not_to match(
          /<turbo-stream[^>]+target=("|')mcp-server-#{server_id}("|')/
        )
      end

      it "emits exactly ONE turbo-stream element (right pane only)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        count = response.body.scan(/<turbo-stream\b/).size
        expect(count).to eq(1)
      end

      # Upstream error messages can leak implementation details; ensure the
      # controller renders a fixed, user-safe message instead. Spec verifies
      # the generic message appears and the raw upstream text does not.
      it "renders the generic BRAIN_REJECTED_MSG inside the right-pane stream (no raw upstream leak)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to include(Projects::McpServersController::BRAIN_REJECTED_MSG)
        expect(response.body).not_to include("description too long")
      end
    end

    context "when Brain is unreachable (upstream error)" do
      before do
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        stub_brain_update_mcp_server_unavailable(project_id: project_id, server_id: server_id)
      end

      it "responds with 503 Service Unavailable" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response).to have_http_status(:service_unavailable)
      end

      it "responds with Content-Type text/vnd.turbo-stream.html" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end

      it "includes a turbo-stream replace targeting 'mcp-server-detail' (right pane only)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to match(
          /<turbo-stream[^>]+target=("|')mcp-server-detail("|')/
        )
      end

      it "does NOT include a turbo-stream replace for the left summary row (but DOES include the right-pane one)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        # Positive prefix: test setup must have executed (route + handler)
        # before the negative assertion is meaningful.
        expect(response.body).to match(
          /<turbo-stream[^>]+target=("|')mcp-server-detail("|')/
        )
        expect(response.body).not_to match(
          /<turbo-stream[^>]+target=("|')mcp-server-#{server_id}("|')/
        )
      end

      it "emits exactly ONE turbo-stream element (right pane only)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        count = response.body.scan(/<turbo-stream\b/).size
        expect(count).to eq(1)
      end
    end

    # When Brain returns NotFound on PATCH, respond with a Turbo Stream error
    # (not a 303 redirect, which would navigate the frame itself to the full page).
    context "when Brain returns 404 NotFound on update (server was deleted upstream)" do
      before do
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        stub_brain_update_mcp_server_not_found(project_id: project_id, server_id: server_id)
      end

      it "does NOT respond with a 303 See Other redirect (would navigate the Turbo Frame)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response).not_to have_http_status(:see_other)
      end

      it "does NOT respond with any redirect 3xx status" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.status).not_to be_between(300, 399)
      end

      it "responds with Content-Type text/vnd.turbo-stream.html (frame-safe response)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end

      it "includes a turbo-stream replace targeting 'mcp-server-detail' (right pane only)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to match(
          /<turbo-stream[^>]+action=("|')replace("|')[^>]+target=("|')mcp-server-detail("|')/
        )
      end

      it "does NOT redirect the frame to the full project page (no project path in a Location header)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.headers["Location"].to_s).not_to include("/projects/#{project_id}")
      end

      # Mutation guard: NotFound IS-A UpstreamError, so swapping the rescue
      # order in the controller would collapse this branch to the 503 path
      # (BRAIN_UPDATE_FAILED_MSG). Asserting the BRAIN_GONE_MSG body distinguishes
      # the NotFound rescue from the generic UpstreamError rescue.
      it "renders the BRAIN_GONE_MSG (proves the NotFound rescue ran, not the generic UpstreamError rescue)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to include(Projects::McpServersController::BRAIN_GONE_MSG)
        expect(response.body).not_to include(Projects::McpServersController::BRAIN_UPDATE_FAILED_MSG)
      end
    end

    # Validate params[:id] against known server IDs before touching Brain.
    # Without this, the form loops: invalid ID → 422 from Brain → re-render with
    # invalid ID → form submission PATCHes the same invalid ID again.
    context "when params[:id] is not a known MCP server id (e.g. typo'd URL)" do
      let(:bad_id) { "invalid-id" }

      before do
        # No Brain stubs intentionally: an invalid id must be rejected by the
        # controller BEFORE calling Brain. If Brain is hit, WebMock raises and
        # the test fails — which is also a valid failure for this RED.
        WebMock.stub_request(:patch, brain_mcp_server_url(bad_id))
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  422,
                 body:    { "error" => { "code" => "invalid_request", "message" => "unknown server_id" } }.to_json,
                 headers: { "Content-Type" => "application/json" }
               )
      end

      it "does NOT respond with 422 (would put the user in an infinite re-render loop)" do
        patch "/projects/#{project_id}/mcp_servers/#{bad_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response).not_to have_http_status(:unprocessable_content)
      end

      it "does NOT re-render a form whose action points back to the same invalid id" do
        patch "/projects/#{project_id}/mcp_servers/#{bad_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).not_to match(
          %r{<form[^>]+action=("|')[^"']*/mcp_servers/#{Regexp.escape(bad_id)}("|')}
        )
      end
    end

    # params[:server] might arrive as a scalar string (e.g. ?server=foo) instead
    # of a hash. Without a type guard, subscript access raises TypeError and
    # surfaces as 500. Guard with .is_a?(ActionController::Parameters).
    context "when params[:server] arrives as a scalar (not a hash)" do
      before do
        # If the controller falls through to the legacy path it will call
        # Brain. Stub a generic OK so a graceful fallback is not blocked by a
        # missing WebMock stub. The point of this test is simply: do NOT 500.
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        stub_brain_update_mcp_server_ok(project_id: project_id, server_id: server_id, returning: server)
      end

      it "does NOT respond with 500 Internal Server Error (no TypeError leak)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}?server=foo",
              params:  { description: "Anything" },
              headers: turbo_stream_accept
        expect(response).not_to have_http_status(:internal_server_error)
      end

      it "responds with a client/success status (< 500), not a server error" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}?server=foo",
              params:  { description: "Anything" },
              headers: turbo_stream_accept
        expect(response.status).to be < 500
      end

      # Tightened mutation guard: the scalar `params[:server]` must be
      # rejected by `server_params_hash?` so the controller falls through to
      # the legacy top-level params path. We assert the outbound PATCH carries
      # the legacy values — this catches a mutation that swallows the scalar
      # silently (returning nil/false from both helpers and forwarding empty
      # values upstream) which a non-500 assertion alone would miss.
      it "falls through to the legacy params path and forwards the top-level description to Brain" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}?server=foo",
              params:  { description: "Anything" },
              headers: turbo_stream_accept
        expect(WebMock).to have_requested(:patch, brain_mcp_server_url(server_id))
          .with(body: { "active" => false, "description" => "Anything" }.to_json)
          .once
      end
    end

    context "when Brain returns a validation error with an implementation-detail message" do
      # Use only HTML-safe characters so the assertion isn't fooled by HTML
      # escaping of quotes/angle brackets — we want to detect even the
      # escaped form leaking through.
      let(:leaky_message) { "duplicate key value violates unique constraint mcp_servers_pkey SQLSTATE 23505" }

      before do
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        stub_brain_update_mcp_server_validation_error(project_id: project_id, server_id: server_id, message: leaky_message)
      end

      it "does NOT include the raw upstream Brain error message in the response body" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).not_to include(leaky_message)
      end

      it "does NOT leak the upstream Postgres SQLSTATE / constraint identifier" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).not_to match(/SQLSTATE/)
        expect(response.body).not_to include("mcp_servers_pkey")
      end

      it "renders the generic BRAIN_REJECTED_MSG instead" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "x" * 9999, active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to include(Projects::McpServersController::BRAIN_REJECTED_MSG)
      end
    end

    # ServerNotConfigured (IS-A ValidationError) must be rescued BEFORE the
    # generic ValidationError clause so the user gets a specific, actionable
    # message rather than the generic "check your input" rejection.
    context "when Brain returns not_configured (422) — server exists but was never activated" do
      before do
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
        # rubocop:disable RSpec/AnyInstance -- not_configured is raised pre-HTTP; no WebMock path exists for this code path
        allow_any_instance_of(BrainClient)
          .to receive(:update_mcp_server)
          .and_raise(BrainClient::ServerNotConfigured.new("server not configured", upstream_status: 422))
        # rubocop:enable RSpec/AnyInstance
      end

      it "responds with 422 Unprocessable Entity (not 503 Service Unavailable)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders the SERVER_NOT_CONFIGURED_MSG (not the generic BRAIN_REJECTED_MSG or BRAIN_UPDATE_FAILED_MSG)" do
        patch "/projects/#{project_id}/mcp_servers/#{server_id}",
              params:  { server: { description: "anything", active: "1" } },
              headers: turbo_stream_accept
        expect(response.body).to include(Projects::McpServersController::SERVER_NOT_CONFIGURED_MSG)
        expect(response.body).not_to include(Projects::McpServersController::BRAIN_UPDATE_FAILED_MSG)
      end
    end
  end

  # TenantRequired (< ArgumentError, NOT UpstreamError) must be rescued explicitly
  # so a misconfigured tenant doesn't escape rescue clauses and 500.
  describe "GET /projects/:project_id/mcp_servers/:id — BrainClient raises TenantRequired on list_mcp_servers" do
    before do
      # rubocop:disable RSpec/AnyInstance -- TenantRequired is raised pre-HTTP inside list_mcp_servers; no WebMock path exists; FinchTenantSetup must stay active
      allow_any_instance_of(BrainClient)
        .to receive(:list_mcp_servers)
        .and_raise(BrainClient::TenantRequired, "tenant_id is required for this method")
      # rubocop:enable RSpec/AnyInstance
    end

    it "does NOT respond with 500 Internal Server Error" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it "renders inside turbo-frame#mcp-server-detail (right pane swaps cleanly on tenant misconfig)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-server-detail("|')/)
    end

    it "responds with 503 Service Unavailable (same surface as the UpstreamError branch)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:service_unavailable)
    end
  end

  # TenantRequired must be rescued in #update as well so the exception doesn't
  # escape when patching an MCP server.
  describe "PATCH /projects/:project_id/mcp_servers/:id — BrainClient raises TenantRequired on patch_mcp_server" do
    let(:turbo_stream_accept) { { "Accept" => "text/vnd.turbo-stream.html" } }

    before do
      stub_brain_list_mcp_servers(project_id: project_id, returning: [ server ])
      # rubocop:disable RSpec/AnyInstance -- TenantRequired is raised pre-HTTP inside update_mcp_server; no WebMock path exists; FinchTenantSetup must stay active
      allow_any_instance_of(BrainClient)
        .to receive(:update_mcp_server)
        .and_raise(BrainClient::TenantRequired, "tenant_id is required for this method")
      # rubocop:enable RSpec/AnyInstance
    end

    it "does NOT respond with 500 Internal Server Error" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}",
            params:  { server: { description: "anything", active: "1" } },
            headers: turbo_stream_accept
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it "responds with 200 (turbo-stream error — NOT a redirect or 500)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}",
            params:  { server: { description: "anything", active: "1" } },
            headers: turbo_stream_accept
      expect(response).to have_http_status(:ok)
    end

    it "response body contains a turbo-stream element (frame-safe error surface, not a bare Rails error page)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}",
            params:  { server: { description: "anything", active: "1" } },
            headers: turbo_stream_accept
      expect(response.body).to match(/<turbo-stream\b/)
    end
  end

  # Guard params[:project_id] format BEFORE calling Brain so malformed IDs
  # are never forwarded upstream. Assert "no Brain call was made" to verify
  # the guard fires before the HTTP layer.
  describe "GET /projects/:project_id/mcp_servers/:id — malformed project_id (not a UUID)" do
    # Use a simple non-UUID that Rails routing WILL accept as a segment (no
    # special characters that Rails normalizes away) but that the UUID guard
    # must reject. This is the important case: the controller receives the
    # request, the guard must fire before calling Brain.
    let(:bad_project_id) { "not-a-uuid" }
    let(:bad_project_brain_url) { "http://127.0.0.1:8080/v1/projects/#{bad_project_id}/mcp-servers" }

    before do
      # Stub the bad-project-id URL so that IF the controller wrongly forwards
      # the request, WebMock returns something rather than raising an
      # "unexpected real HTTP" error — which would fail the test for the wrong
      # reason. The assertion "no Brain call was made" catches the forwarding.
      WebMock.stub_request(:get, bad_project_brain_url)
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  400,
               body:    { "error" => { "code" => "invalid_request", "message" => "project_id must be a UUID" } }.to_json,
               headers: { "Content-Type" => "application/json" }
             )
    end

    it "does NOT call Brain (the UUID guard must fire before any upstream call)" do
      get "/projects/#{bad_project_id}/mcp_servers/#{server_id}"
      expect(WebMock).not_to have_requested(:get, bad_project_brain_url)
    end

    it "responds with 404 Not Found (malformed project_id treated as 'project does not exist')" do
      get "/projects/#{bad_project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:not_found)
    end
  end

  # Mutation guard on the UUID regex anchors. "not-a-uuid" has no UUID-shaped
  # substring, so a regex without \A/\z would still reject it. These cases
  # embed a valid UUID inside junk so only an anchored regex rejects them.
  describe "GET /projects/:project_id/mcp_servers/:id — UUID-like project_id with trailing junk" do
    # Drops `\z` from UUID_RE → unanchored tail accepts this and the request
    # forwards to Brain. The "no Brain call" assertion locks down the \z anchor.
    let(:bad_project_id) { "#{project_id}-trailing-junk" }
    let(:bad_project_brain_url) { "http://127.0.0.1:8080/v1/projects/#{bad_project_id}/mcp-servers" }

    before do
      WebMock.stub_request(:get, bad_project_brain_url)
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  400,
               body:    { "error" => { "code" => "invalid_request", "message" => "project_id must be a UUID" } }.to_json,
               headers: { "Content-Type" => "application/json" }
             )
    end

    it "does NOT call Brain (the trailing-anchor \\z must reject this)" do
      get "/projects/#{bad_project_id}/mcp_servers/#{server_id}"
      expect(WebMock).not_to have_requested(:get, bad_project_brain_url)
    end

    it "responds with 404 Not Found" do
      get "/projects/#{bad_project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /projects/:project_id/mcp_servers/:id — UUID-like project_id with leading junk" do
    # Drops `\A` from UUID_RE → unanchored head accepts this.
    # The leading "z" is a non-\h character, so an anchored regex rejects it
    # at index 0; an unanchored regex finds the embedded UUID at index 1 and
    # matches. Avoiding "." is intentional — Rails treats it as a format
    # separator and the segment would never reach valid_uuid?.
    let(:bad_project_id) { "z#{project_id}" }
    let(:bad_project_brain_url) { "http://127.0.0.1:8080/v1/projects/#{bad_project_id}/mcp-servers" }

    before do
      WebMock.stub_request(:get, bad_project_brain_url)
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  400,
               body:    { "error" => { "code" => "invalid_request", "message" => "project_id must be a UUID" } }.to_json,
               headers: { "Content-Type" => "application/json" }
             )
    end

    it "does NOT call Brain (the leading-anchor \\A must reject this)" do
      get "/projects/#{bad_project_id}/mcp_servers/#{server_id}"
      expect(WebMock).not_to have_requested(:get, bad_project_brain_url)
    end

    it "responds with 404 Not Found" do
      get "/projects/#{bad_project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:not_found)
    end
  end

  # Positive counterbalance: valid UUID must still reach Brain so a
  # `valid_uuid?` mutation that always returns false doesn't pass silently.
  describe "GET /projects/:project_id/mcp_servers/:id — well-formed UUID project_id" do
    before { stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ]) }

    it "DOES call Brain (valid_uuid? returned true for a well-formed UUID)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(WebMock).to have_requested(:get, brain_mcp_servers_url).at_least_once
    end
  end

  # UpstreamError in #show must render inside turbo-frame#mcp-server-detail
  # (not plain text which would break the frame layout). Response should be 503
  # with the error surface framed and an alert role.
  describe "GET /projects/:project_id/mcp_servers/:id — Brain unavailable (UpstreamError) — frame-safe render" do
    before { stub_brain_list_mcp_servers_unavailable(project_id: project_id) }

    it "renders inside turbo-frame#mcp-server-detail (NOT plain text — frame must survive the 503)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-server-detail("|')/)
    end

    it "renders an alert role message inside the frame (proves unavailable: true was passed)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response.body).to match(/role=("|')alert("|')/)
    end
  end

  # ---------------------------------------------------------------------------
  # GET show — Brain echoes a mismatched X-Finch-Resolved-Tenant header
  # (sauce-pc5f HIGH-1).
  #
  # BrainClient::TenantMismatch < UpstreamError, so without an explicit rescue
  # clause it would fall through to ApplicationController#rescue_from and render
  # plain-text 503, breaking the turbo-frame#mcp-server-detail swap.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_servers/:id — Brain echoes mismatched X-Finch-Resolved-Tenant" do
    before do
      WebMock.stub_request(:get, brain_mcp_servers_url)
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    { "servers" => [ enrich_mcp_server_fixture(server), enrich_mcp_server_fixture(other_server) ] }.to_json,
               headers: {
                 "Content-Type"            => "application/json",
                 "X-Finch-Resolved-Tenant" => "00000000-0000-0000-0000-000000000099"
               }
             )
    end

    it "responds with 503 Service Unavailable (not plain-text via ApplicationController#rescue_from)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:service_unavailable)
    end

    it "renders inside turbo-frame#mcp-server-detail (frame must survive the tenant mismatch)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-server-detail("|')/)
    end

    it "logs the structured TenantMismatch ERROR line including project= and server=" do
      allow(Rails.logger).to receive(:error)
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(Rails.logger).to have_received(:error).with(
        a_string_matching(/\[BrainClient\] TenantMismatch.*account=.*tenant=.*project=.*server=/)
      )
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH update — Brain echoes a mismatched X-Finch-Resolved-Tenant header
  # (sauce-pc5f).
  #
  # The controller's local `rescue BrainClient::UpstreamError` currently
  # catches TenantMismatch (subclass MRO) and renders the generic
  # BRAIN_UPDATE_FAILED_MSG turbo_stream. After re-parent + explicit
  # `rescue BrainClient::TenantMismatch`, the action must:
  #   - keep a turbo_stream response shape (frame surface — NOT plain text
  #     from ApplicationController#rescue_from)
  #   - status :service_unavailable
  #   - emit the structured ERROR log line including project=<id>
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:project_id/mcp_servers/:id — Brain echoes mismatched X-Finch-Resolved-Tenant" do
    let(:turbo_stream_accept) { { "Accept" => "text/vnd.turbo-stream.html" } }

    before do
      stub_brain_list_mcp_servers(project_id: project_id, returning: [ server, other_server ])
      WebMock.stub_request(:patch, brain_mcp_server_url(server_id))
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    enrich_mcp_server_fixture(server).to_json,
               headers: {
                 "Content-Type"            => "application/json",
                 "X-Finch-Resolved-Tenant" => "00000000-0000-0000-0000-000000000099"
               }
             )
    end

    # The behavioral RED signal — TenantMismatch currently flows into the
    # local UpstreamError rescue (subclass MRO), which renders the right
    # response shape but emits no structured log. After explicit rescue via
    # BrainClient::Telemetry.log_tenant_mismatch, the structured line fires.
    # The response shape (503 + turbo_stream + mcp-server-detail target) is
    # already exercised by "Brain is unreachable (upstream error)" above —
    # don't duplicate it here; the log line is the only RED-failing assertion.
    it "logs the structured TenantMismatch ERROR line and renders a 503 turbo_stream targeting 'mcp-server-detail'" do
      allow(Rails.logger).to receive(:error)
      patch "/projects/#{project_id}/mcp_servers/#{server_id}",
            params:  { server: { description: "anything", active: "1" } },
            headers: turbo_stream_accept
      expect(Rails.logger).to have_received(:error).with(
        a_string_matching(/\[BrainClient\] TenantMismatch.*account=.*tenant=.*project=.*server=/)
      )
      # Pin response shape so a regression that falls through to
      # ApplicationController#rescue_from (plain-text 503) gets caught — the
      # structured-log assertion alone would still pass via rescue_from.
      expect(response).to have_http_status(:service_unavailable)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to match(
        /<turbo-stream[^>]+target=("|')mcp-server-detail("|')/
      )
    end
  end
end
