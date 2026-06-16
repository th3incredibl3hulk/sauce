# frozen_string_literal: true

module Projects
  class McpLogsController < ApplicationController
    UUID_RE = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/.freeze

    def index
      authorize! BrainResource::McpLog, to: :index?, with: McpLogPolicy
      return render_index_not_found unless valid_uuid?(params[:project_id])

      logs = brain_client.list_mcp_logs(params[:project_id]).fetch("logs", [])
      render Tabs::McpLogsFrameComponent.new(
        project_id:  params[:project_id],
        logs:        logs,
        unavailable: false
      )
    rescue BrainClient::NotFound
      # NotFound IS-A UpstreamError — must be rescued first so a stale project
      # link surfaces as 404, not 503. Mirrors McpServersController#show.
      render_index_not_found
    rescue BrainClient::TenantMismatch => e
      BrainClient::Telemetry.log_tenant_mismatch(
        error: e,
        account: current_account&.id,
        tenant: current_account&.tenant_id,
        project: params[:project_id]
      )
      render_index_unavailable
    rescue BrainClient::TenantRequired, BrainClient::UpstreamError
      # TenantRequired (< ArgumentError, NOT < UpstreamError) would otherwise
      # escape this rescue chain and 500 the controller. Same UX as the
      # generic UpstreamError branch — render the unavailable frame at 503.
      render_index_unavailable
    end

    def show
      authorize! BrainResource::McpLog, to: :show?, with: McpLogPolicy
      log = brain_client.get_mcp_log(params[:project_id], params[:id])
      authorize! BrainResource::McpLog.new(id: params[:id], tenant_id: log["tenant_id"], project_id: params[:project_id]), to: :show?
      render Tabs::McpLogDetailFrameComponent.new(
        project_id:  params[:project_id],
        log:         log,
        unavailable: false
      )
    rescue BrainClient::NotFound, BrainClient::ValidationError
      # NotFound: the log doesn't exist.
      # ValidationError: Brain rejected the log_id shape (e.g. non-UUID) —
      # treat as "log does not exist" rather than "Brain is down". Both
      # IS-A UpstreamError, so they MUST precede the UpstreamError rescue.
      #
      # The 404 status keeps Turbo from marking the left-row link visited,
      # and the empty detail frame swaps the right pane back to blank. If a
      # missing-log message becomes desirable, add a `not_found:` flag to
      # McpLogDetailFrameComponent and render an alert here.
      render_detail_not_found
    rescue BrainClient::TenantMismatch => e
      BrainClient::Telemetry.log_tenant_mismatch(
        error: e,
        account: current_account&.id,
        tenant: current_account&.tenant_id,
        project: params[:project_id],
        log_id: params[:id]
      )
      render_detail_unavailable
    rescue BrainClient::TenantRequired, BrainClient::UpstreamError
      # TenantRequired (< ArgumentError) is not a subclass of UpstreamError;
      # listing it explicitly prevents a 500. Same surface as the generic
      # UpstreamError branch: unavailable detail frame at 503.
      render_detail_unavailable
    end

    private

    def valid_uuid?(value)
      value.to_s.match?(UUID_RE)
    end

    # Index — 404 with an unavailable frame so Turbo can swap the body cleanly
    # even when the project_id is malformed or genuinely missing. Uses
    # unavailable: true so the user sees an error state rather than the
    # misleading "No calls yet" empty-data message.
    def render_index_not_found
      render Tabs::McpLogsFrameComponent.new(
        project_id:  params[:project_id],
        logs:        [],
        unavailable: true
      ), status: :not_found
    end

    # Index — 503 unavailable frame for both TenantRequired and UpstreamError.
    def render_index_unavailable
      render Tabs::McpLogsFrameComponent.new(
        project_id:  params[:project_id],
        logs:        [],
        unavailable: true
      ), status: :service_unavailable
    end

    # Show — 404 detail frame for both NotFound and ValidationError. The
    # frame is rendered with `unavailable: false` because the resource is
    # absent, not the upstream — UX-wise these are different surfaces.
    def render_detail_not_found
      render Tabs::McpLogDetailFrameComponent.new(
        project_id:  params[:project_id],
        log:         nil,
        unavailable: false
      ), status: :not_found
    end

    # Show — 503 unavailable detail frame for both TenantRequired and UpstreamError.
    def render_detail_unavailable
      render Tabs::McpLogDetailFrameComponent.new(
        project_id:  params[:project_id],
        log:         nil,
        unavailable: true
      ), status: :service_unavailable
    end

    def brain_client
      @brain_client ||= BrainClient.new(tenant_id: current_tenant_id)
    end
  end
end
