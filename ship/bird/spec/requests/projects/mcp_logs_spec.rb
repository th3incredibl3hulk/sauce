# frozen_string_literal: true

# MCP Log detail request spec.
#
# Routes asserted:
#   GET /projects/:project_id/mcp_logs/:id  -> Projects::McpLogsController#show
#
# The action calls BrainClient#get_mcp_log and renders
# Tabs::McpLogDetailFrameComponent (a turbo_frame#mcp-log-detail wrapper
# around the detail body). The right pane in ProjectShowView targets that
# frame via data-turbo-frame, so the response is frame-isolated by Turbo.
require "rails_helper"

RSpec.describe "Project MCP log detail requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  before { sign_in }

  let(:project_id) { "5e2ef45a-0000-0000-0000-000000000011" }
  let(:log_id)     { "11111111-2222-3333-4444-555555555555" }

  let(:log_detail) do
    {
      "id"          => log_id,
      "project_id"  => project_id,
      "server_id"   => "explore",
      "tool_name"   => "search_assets",
      "principal"   => nil,
      "duration_ms" => 142,
      "input"       => { "query" => "test" },
      "output"      => { "results" => [] },
      "output_size" => 1024,
      "has_error"   => false,
      "error"       => nil,
      "created_at"  => "2026-01-01T12:00:00Z"
    }
  end

  describe "GET /projects/:project_id/mcp_logs/:id — Brain returns the log" do
    before { stub_brain_get_mcp_log(project_id: project_id, log_id: log_id, returning: log_detail) }

    it "responds with 200 OK" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:ok)
    end

    it "wraps the detail in a turbo-frame with id=\"mcp-log-detail\"" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-log-detail("|')/)
    end

    it "renders the tool_name in the response body" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to include("search_assets")
    end

    it "renders the server_id in the response body" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to include("explore")
    end

    it "renders the created_at timestamp in the response body" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      # Either ISO-8601 or a humanized form — assert on a substring that any
      # reasonable formatter must preserve (the year + day, since 2026-01-01
      # serializes as "1 Jan 2026" or "2026-01-01" or similar).
      expect(response.body).to match(/2026/)
    end

    it "renders the input JSON inside a <pre> element" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      # The input hash {"query" => "test"} must appear inside a <pre>...</pre>
      # block. We assert a <pre> exists AND its inner text contains "query".
      expect(response.body).to match(%r{<pre[^>]*>[\s\S]*?query[\s\S]*?</pre>}m)
    end

    it "renders the input JSON with the query value 'test'" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(%r{<pre[^>]*>[\s\S]*?test[\s\S]*?</pre>}m)
    end

    it "renders the output JSON inside a <pre> element when output is present" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      # output: {"results" => []} — assert <pre> contains "results".
      expect(response.body).to match(%r{<pre[^>]*>[\s\S]*?results[\s\S]*?</pre>}m)
    end

    it "issues exactly one GET to Brain's /v1/projects/:pid/mcp-logs/:id endpoint" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(WebMock).to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}"
      ).once
    end
  end

  describe "GET /projects/:project_id/mcp_logs/:id — output is nil (omitted from response)" do
    let(:log_no_output) { log_detail.merge("output" => nil) }

    before { stub_brain_get_mcp_log(project_id: project_id, log_id: log_id, returning: log_no_output) }

    it "responds with 200 OK" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:ok)
    end

    it "still renders the input <pre> block" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(%r{<pre[^>]*>[\s\S]*?query[\s\S]*?</pre>}m)
    end

    it "does NOT render an empty output <pre> (only the input pre is present)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      # When output is nil the detail view must omit the output block entirely
      # — exactly one <pre> (the input) should appear in the response body.
      pre_count = response.body.scan(/<pre[\s>]/).size
      expect(pre_count).to eq(1)
    end
  end

  describe "GET /projects/:project_id/mcp_logs/:id — has_error is true" do
    let(:errored_log) do
      log_detail.merge(
        "has_error" => true,
        "error"     => "tool execution failed: timeout",
        "output"    => nil
      )
    end

    before { stub_brain_get_mcp_log(project_id: project_id, log_id: log_id, returning: errored_log) }

    it "responds with 200 OK" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:ok)
    end

    it "renders the error string in the response body" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to include("tool execution failed: timeout")
    end
  end

  describe "GET /projects/:project_id/mcp_logs/:id — Brain returns 404 not_found" do
    before { stub_brain_get_mcp_log_not_found(project_id: project_id, log_id: log_id) }

    it "responds with 404 Not Found AFTER calling Brain (not a routing miss)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:not_found)
      # If the route or action is missing entirely, no Brain call happens —
      # require both the status AND the upstream call to lock the contract
      # to "controller ran, rescued NotFound, rendered 404".
      expect(WebMock).to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}"
      ).at_least_once
    end

    it "issues exactly one GET to Brain's /v1/projects/:pid/mcp-logs/:id endpoint (proves the action ran, not a routing 404)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(WebMock).to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}"
      ).once
    end

    it "still renders inside turbo-frame#mcp-log-detail (so the right pane swaps cleanly)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-log-detail("|')/)
    end
  end

  describe "GET /projects/:project_id/mcp_logs/:id — Brain unavailable (UpstreamError)" do
    before { stub_brain_get_mcp_log_unavailable(project_id: project_id, log_id: log_id) }

    it "responds with 503 Service Unavailable" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:service_unavailable)
    end

    it "still renders inside turbo-frame#mcp-log-detail (so the right pane swaps cleanly)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-log-detail("|')/)
    end

    it "renders an alert role message (so the user sees the failure inline)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(/role="alert"/)
    end
  end

  # ---------------------------------------------------------------------------
  # Rescue-path coverage for Projects::McpLogsController
  #
  # The controller rescues several BrainClient error subclasses with specific
  # ordering to ensure correct HTTP status and user-facing responses.
  # The contracts asserted below verify the expected behavior for each error type.
  # ---------------------------------------------------------------------------

  describe "GET /projects/:project_id/mcp_logs — Brain returns 404 (project not found)" do
    before { stub_brain_list_mcp_logs_project_not_found(project_id: project_id) }

    it "responds with 404 Not Found (NOT 503) so a stale project link surfaces correctly" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response).to have_http_status(:not_found)
    end

    it "is not the generic 503 UpstreamError response" do
      get "/projects/#{project_id}/mcp_logs"
      # Explicit negative assertion locks the rescue ordering: a controller
      # that drops the NotFound rescue (or places it AFTER UpstreamError)
      # falls through to 503 and silently passes a status-only test.
      expect(response).not_to have_http_status(:service_unavailable)
    end

    it "still proves the controller ran (one Brain call observed)" do
      get "/projects/#{project_id}/mcp_logs"
      # Without this, an unimplemented route 404s vacuously and the status
      # assertion above would pass for the wrong reason.
      expect(WebMock).to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs"
      ).at_least_once
    end
  end

  # TenantRequired (< ArgumentError, NOT UpstreamError) is not rescued by the
  # default rescue chain, so the controller can 500 when the tenant is misconfigured.
  # Test forces the error via instance stubbing because FinchTenantSetup normally
  # provides a valid tenant and bypassing it would break other test infrastructure.
  describe "GET /projects/:project_id/mcp_logs — BrainClient raises TenantRequired" do
    before do
      # rubocop:disable RSpec/AnyInstance -- TenantRequired is raised pre-HTTP; no WebMock path; FinchTenantSetup must stay active
      allow_any_instance_of(BrainClient)
        .to receive(:list_mcp_logs)
        .and_raise(BrainClient::TenantRequired, "tenant_id is required for this method")
      # rubocop:enable RSpec/AnyInstance
    end

    it "does NOT respond with 500 Internal Server Error" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it "renders inside turbo-frame#mcp-logs (so the tab swaps cleanly even on tenant misconfig)" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-logs("|')/)
    end

    it "renders the unavailable frame state (so the user sees a non-500 surface)" do
      get "/projects/#{project_id}/mcp_logs"
      # The unavailable frame is the controller's existing UpstreamError
      # branch; matching its 503 service_unavailable status pins
      # TenantRequired to that same handler. Anything else (200, 500) means
      # TenantRequired wasn't rescued or was mishandled.
      expect(response).to have_http_status(:service_unavailable)
    end

    # Mutation guard: catches `unavailable: true` → `unavailable: false` in
    # the index rescue chain. Without this, the rescue handler could silently
    # render the empty-state frame at 503 and the status-only test still passes.
    it "renders an alert role message (proves unavailable: true was passed to the frame)" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response.body).to match(/role="alert"/)
    end
  end

  # UpstreamError on #index — the helper was already defined for this branch,
  # but only the TenantRequired path exercised it. Locking the UpstreamError
  # behavior directly means a refactor that collapses the rescue chain (e.g.
  # drops the unified `rescue TenantRequired, UpstreamError` clause) gets
  # caught here too, not just via the TenantRequired test.
  describe "GET /projects/:project_id/mcp_logs — Brain unavailable (UpstreamError)" do
    before { stub_brain_list_mcp_logs_unavailable(project_id: project_id) }

    it "responds with 503 Service Unavailable" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response).to have_http_status(:service_unavailable)
    end

    it "still renders inside turbo-frame#mcp-logs (so the tab swaps cleanly)" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-logs("|')/)
    end

    it "renders an alert role message (proves unavailable: true was passed to the frame)" do
      get "/projects/#{project_id}/mcp_logs"
      expect(response.body).to match(/role="alert"/)
    end
  end

  describe "GET /projects/:project_id/mcp_logs/:id — BrainClient raises TenantRequired" do
    before do
      # rubocop:disable RSpec/AnyInstance -- TenantRequired is raised pre-HTTP; no WebMock path; FinchTenantSetup must stay active
      allow_any_instance_of(BrainClient)
        .to receive(:get_mcp_log)
        .and_raise(BrainClient::TenantRequired, "tenant_id is required for this method")
      # rubocop:enable RSpec/AnyInstance
    end

    it "does NOT respond with 500 Internal Server Error" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it "renders inside turbo-frame#mcp-log-detail (right pane swaps cleanly)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-log-detail("|')/)
    end

    it "renders the unavailable detail frame state (503 — same surface as the UpstreamError branch)" do
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(response).to have_http_status(:service_unavailable)
    end
  end

  # When Brain returns a 400 ValidationError (e.g. non-UUID log_id), the
  # controller should surface as 404 (the resource does not exist if malformed),
  # not as 503 (unavailable). The right pane shows the not-found frame, not
  # the "Brain is down" frame. Test pins to :not_found to lock the rescue order.
  describe "GET /projects/:project_id/mcp_logs/:id — Brain returns 400 ValidationError (non-UUID log_id)" do
    let(:bad_log_id) { "not-a-uuid" }

    before { stub_brain_get_mcp_log_invalid_request(project_id: project_id, log_id: bad_log_id) }

    it "does NOT respond with 500 Internal Server Error" do
      get "/projects/#{project_id}/mcp_logs/#{bad_log_id}"
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it "responds with 404 Not Found (treating malformed id as 'log does not exist')" do
      get "/projects/#{project_id}/mcp_logs/#{bad_log_id}"
      expect(response).to have_http_status(:not_found)
    end

    it "is NOT the 503 UpstreamError response (would mean ValidationError fell through to the generic rescue)" do
      get "/projects/#{project_id}/mcp_logs/#{bad_log_id}"
      expect(response).not_to have_http_status(:service_unavailable)
    end

    it "still renders inside turbo-frame#mcp-log-detail (right pane swaps cleanly)" do
      get "/projects/#{project_id}/mcp_logs/#{bad_log_id}"
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-log-detail("|')/)
    end

    it "proves the controller ran (one Brain call observed before rescue)" do
      get "/projects/#{project_id}/mcp_logs/#{bad_log_id}"
      expect(WebMock).to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{bad_log_id}"
      ).at_least_once
    end
  end

  # Controller must validate project_id format BEFORE making Brain calls.
  # The strongest signal of the guard firing is "no Brain call was made".
  describe "GET /projects/:project_id/mcp_logs — malformed project_id (not a UUID)" do
    let(:bad_project_id) { "not-a-uuid" }

    before do
      # Stub Brain anyway so that IF the controller wrongly forwards the
      # request, WebMock doesn't blow up on an unstubbed call (which would
      # fail the test for the wrong reason — we want the assertion to be
      # "no Brain call was made", not "WebMock raised").
      WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{bad_project_id}/mcp-logs")
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  400,
               body:    { "error" => { "code" => "invalid_request", "message" => "project_id must be a UUID" } }.to_json,
               headers: json_response_headers
             )
    end

    it "does NOT call Brain (the guard fires before any upstream call)" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(WebMock).not_to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{bad_project_id}/mcp-logs"
      )
    end

    it "does NOT respond with 500 Internal Server Error" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(response).not_to have_http_status(:internal_server_error)
    end

    it "responds with 404 Not Found (malformed project_id treated as 'project does not exist')" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(response).to have_http_status(:not_found)
    end
  end

  # Mutation guards on the UUID regex (UUID_RE = /\A...\z/). The "not-a-uuid"
  # case above doesn't exercise the anchors — a regex without \A or \z would
  # still reject "not-a-uuid" because no UUID-like substring exists in it.
  # The cases below carry a *valid* UUID inside a payload that has trailing
  # or leading junk, so only an anchored regex rejects them.
  describe "GET /projects/:project_id/mcp_logs — UUID-like project_id with trailing junk" do
    # Drops `\z` from UUID_RE → unanchored tail accepts this and the request
    # forwards to Brain. The "no Brain call" assertion locks down the anchor.
    let(:bad_project_id) { "5e2ef45a-0000-0000-0000-000000000011-trailing-junk" }

    it "does NOT call Brain (the trailing-anchor \\z must reject this)" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(WebMock).not_to have_requested(:get, %r{/v1/projects/.*})
    end

    it "responds with 404 Not Found" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /projects/:project_id/mcp_logs — UUID-like project_id with leading junk" do
    # Drops `\A` from UUID_RE → unanchored head accepts this.
    # The leading "z" is a non-\h character, so an anchored regex rejects it
    # at index 0; an unanchored regex finds the embedded UUID at index 1 and
    # matches. Avoiding "." in the segment is intentional — Rails treats it
    # as a format separator and the segment would never reach valid_uuid?.
    let(:bad_project_id) { "z5e2ef45a-0000-0000-0000-000000000011" }

    it "does NOT call Brain (the leading-anchor \\A must reject this)" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(WebMock).not_to have_requested(:get, %r{/v1/projects/.*})
    end

    it "responds with 404 Not Found" do
      get "/projects/#{bad_project_id}/mcp_logs"
      expect(response).to have_http_status(:not_found)
    end
  end

  # Positive case for valid_uuid? — counterbalances the bad-uuid tests so a
  # `valid_uuid?` mutation that always returns false doesn't go undetected.
  # (The happy-path #index already exercises a valid UUID, but explicitly
  # asserting "Brain WAS called for a valid UUID" pins the truth-table both
  # ways: false-for-bad AND true-for-good.)
  describe "GET /projects/:project_id/mcp_logs — well-formed UUID project_id" do
    before do
      WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs")
             .with(headers: brain_tenant_headers)
             .to_return(status: 200, body: { "logs" => [] }.to_json, headers: json_response_headers)
    end

    it "DOES call Brain (valid_uuid? returned true)" do
      get "/projects/#{project_id}/mcp_logs"
      expect(WebMock).to have_requested(
        :get,
        "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs"
      ).at_least_once
    end
  end

  # ---------------------------------------------------------------------------
  # sauce-pc5f — Brain echoes a mismatched X-Finch-Resolved-Tenant header on
  # the #index call. After re-parent + explicit rescue, the action must keep
  # a turbo-frame-safe response (NOT plain text from rescue_from), status
  # :service_unavailable, and emit a structured ERROR log including project=.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_logs — Brain echoes mismatched X-Finch-Resolved-Tenant on #index" do
    before do
      WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs")
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    { "logs" => [] }.to_json,
               headers: {
                 "Content-Type"            => "application/json",
                 "X-Finch-Resolved-Tenant" => "00000000-0000-0000-0000-000000000099"
               }
             )
    end

    # The behavioral RED signal — TenantMismatch flows into the local
    # UpstreamError rescue today (subclass MRO), which renders the right
    # 503-unavailable frame but emits no structured log. After explicit
    # rescue + BrainClient::Telemetry.log_tenant_mismatch, the structured
    # line fires. Response shape is already pinned by the
    # "Brain unavailable (UpstreamError)" describe above.
    it "logs the structured TenantMismatch ERROR line and renders a 503 turbo-frame#mcp-logs" do
      allow(Rails.logger).to receive(:error)
      get "/projects/#{project_id}/mcp_logs"
      expect(Rails.logger).to have_received(:error).with(
        a_string_matching(/\[BrainClient\] TenantMismatch.*account=.*tenant=.*project=/)
      )
      # Pin response shape so a regression that falls through to
      # ApplicationController#rescue_from (plain-text 503) gets caught — the
      # structured-log assertion alone would still pass via rescue_from.
      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-logs("|')/)
    end
  end

  # ---------------------------------------------------------------------------
  # sauce-pc5f — Same scenario on the #show action.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_logs/:id — Brain echoes mismatched X-Finch-Resolved-Tenant on #show" do
    before do
      WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}")
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    log_detail.merge("tenant_id" => BrainStub::DEFAULT_TENANT_ID).to_json,
               headers: {
                 "Content-Type"            => "application/json",
                 "X-Finch-Resolved-Tenant" => "00000000-0000-0000-0000-000000000099"
               }
             )
    end

    it "logs the structured TenantMismatch ERROR line and renders a 503 turbo-frame#mcp-log-detail" do
      allow(Rails.logger).to receive(:error)
      get "/projects/#{project_id}/mcp_logs/#{log_id}"
      expect(Rails.logger).to have_received(:error).with(
        a_string_matching(/\[BrainClient\] TenantMismatch.*account=.*tenant=.*project=.*log_id=/)
      )
      # Pin response shape so a regression that falls through to
      # ApplicationController#rescue_from (plain-text 503) gets caught — the
      # structured-log assertion alone would still pass via rescue_from.
      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).to match(/<turbo-frame[^>]+id=("|')mcp-log-detail("|')/)
    end
  end
end
