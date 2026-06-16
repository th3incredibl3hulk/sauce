# frozen_string_literal: true

module Projects
  class McpServersController < ApplicationController
    BRAIN_UPDATE_FAILED_MSG  = "Could not update MCP server — Brain is currently unavailable. Try again."
    BRAIN_REJECTED_MSG       = "Update rejected: please check your input and try again."
    BRAIN_GONE_MSG           = "This MCP server no longer exists."
    UNKNOWN_SERVER_MSG       = "Unknown MCP server."
    BRAIN_UNAVAILABLE_MSG    = "MCP server configuration is currently unavailable. Try again."
    SERVER_NOT_CONFIGURED_MSG = "Activate this server before setting a description."

    UUID_RE = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/.freeze

    # Server ids the Phase-0 demo recognises. Kept local (rather than reading
    # from Demo::BrainPsql::SERVER_IDS) so this controller does NOT depend on
    # the demo-bootstrap module, which is loaded only in development/demo
    # environments. The two lists must stay in sync — see
    # app/services/demo/brain_psql.rb.
    KNOWN_SERVER_IDS = %w[explore admin].freeze

    def show
      authorize! BrainResource::McpServer, to: :show?, with: McpServerPolicy
      return render_not_found unless valid_uuid?(params[:project_id])

      # Single-server-fetch pattern: Brain only exposes GET /v1/projects/:pid/mcp-servers
      # (the full list), not a per-id GET. We list-and-find here rather than minting a
      # placeholder hash so the view always renders against real Brain state. Phase-0
      # lists are bounded (2 servers) so the round-trip is acceptable; revisit if the
      # set grows.
      servers = brain_client.list_mcp_servers(params[:project_id]).fetch("servers", [])
      server  = servers.find { |s| (s["server_id"] || s[:server_id]).to_s == params[:id].to_s }
      return render_not_found if server.nil?

      authorize! BrainResource::McpServer.new(id: params[:id], tenant_id: server["tenant_id"], project_id: params[:project_id]), to: :show?

      render Tabs::McpServerDetailFrameComponent.new(
        project_id: params[:project_id],
        server:     server
      )
    rescue BrainClient::NotFound
      # Brain says the project itself is gone (distinct from the in-list miss above).
      # Surface as 404 rather than letting the generic UpstreamError rescue collapse it
      # to 503 — NotFound IS-A UpstreamError so order matters.
      render_not_found
    rescue BrainClient::TenantMismatch => e
      # TenantMismatch < UpstreamError — must be rescued before the generic UpstreamError
      # clause or the structured telemetry call is skipped. Mirror #update's pattern.
      BrainClient::Telemetry.log_tenant_mismatch(
        error:   e,
        account: current_account&.id,
        tenant:  current_account&.tenant_id,
        project: params[:project_id],
        server:  params[:id]
      )
      render_show_unavailable
    rescue BrainClient::TenantRequired, BrainClient::UpstreamError
      # TenantRequired < ArgumentError (NOT < UpstreamError) — would escape all rescue
      # clauses without an explicit clause → unhandled 500. Grouped here because both
      # render the same frame-safe 503 surface as each other.
      render_show_unavailable
    end

    def update
      # Reject unknown server ids BEFORE calling Brain so we don't trap the user in a
      # 422-loop where the form action keeps pointing at the bad id. Respond with a
      # frame-safe turbo-stream that replaces the right pane with a static error
      # (no form, no bad-id action).
      unless KNOWN_SERVER_IDS.include?(params[:id].to_s)
        # Class-level authorize satisfies verify_authorized when returning early.
        authorize! BrainResource::McpServer, to: :update?, with: McpServerPolicy
        render turbo_stream: turbo_stream.replace(
          "mcp-server-detail",
          Tabs::McpServerUnavailableComponent.new(message: UNKNOWN_SERVER_MSG)
        ), status: :not_found
        return
      end

      # Pre-fetch: list servers to get tenant_id before mutating, mirroring
      # the show action's lookup pattern so cross-tenant updates are blocked
      # before any write reaches Brain.
      servers  = brain_client.list_mcp_servers(params[:project_id]).fetch("servers", [])
      existing = servers.find { |s| (s["server_id"] || s[:server_id]).to_s == params[:id].to_s }
      return render_not_found if existing.nil?

      authorize! BrainResource::McpServer.new(id: params[:id], tenant_id: existing["tenant_id"], project_id: params[:project_id]), to: :update?

      active      = patch_active
      description = patch_description

      server = brain_client.update_mcp_server(
        project_id:  params[:project_id],
        server_id:   params[:id],
        active:      active,
        description: description
      )
      render turbo_stream: [
        turbo_stream.replace(
          "mcp-server-detail",
          Tabs::McpServerDetailFrameComponent.new(project_id: params[:project_id], server: server)
        ),
        turbo_stream.replace(
          "mcp-server-#{params[:id]}",
          Tabs::McpServerRowComponent.new(project_id: params[:project_id], server: server)
        )
      ]
    rescue BrainClient::ServerNotConfigured
      # Brain says the server row exists but has never been activated by the
      # tenant — this is a deliberate product state, not a transient error.
      # Render 422 with a user-actionable message distinct from the generic
      # validation error. Must come BEFORE the ValidationError rescue because
      # ServerNotConfigured IS-A ValidationError.
      render turbo_stream: turbo_stream.replace(
        "mcp-server-detail",
        Tabs::McpServerDetailFrameComponent.new(
          project_id: params[:project_id],
          server:     pending_server_hash,
          error:      SERVER_NOT_CONFIGURED_MSG
        )
      ), status: :unprocessable_content
    rescue BrainClient::ValidationError
      # Do not forward the upstream message — it can leak Postgres constraint
      # names / SQLSTATE / internal field names. Use the fixed user-facing
      # BRAIN_REJECTED_MSG instead.
      render turbo_stream: turbo_stream.replace(
        "mcp-server-detail",
        Tabs::McpServerDetailFrameComponent.new(
          project_id: params[:project_id],
          server:     pending_server_hash,
          error:      BRAIN_REJECTED_MSG
        )
      ), status: :unprocessable_content
    rescue BrainClient::NotFound
      # Inside a Turbo Frame submission a 303 redirect would navigate the FRAME,
      # not the top window — producing broken nested layout. We respond with a
      # turbo-stream replacement of the right pane to keep the frame intact.
      render turbo_stream: turbo_stream.replace(
        "mcp-server-detail",
        Tabs::McpServerUnavailableComponent.new(message: BRAIN_GONE_MSG)
      )
    rescue BrainClient::TenantRequired
      # TenantRequired < ArgumentError (NOT < UpstreamError) — must be rescued
      # explicitly before UpstreamError or it escapes to a 500. Respond with a
      # frame-safe turbo-stream so Turbo processes the stream without error —
      # the frame content conveys the error state. Responds at 200 (same as the
      # NotFound rescue) so Turbo processes the stream.
      render turbo_stream: turbo_stream.replace(
        "mcp-server-detail",
        Tabs::McpServerUnavailableComponent.new(message: BRAIN_UPDATE_FAILED_MSG)
      )
    rescue BrainClient::TenantMismatch => e
      BrainClient::Telemetry.log_tenant_mismatch(
        error: e,
        account: current_account&.id,
        tenant: current_account&.tenant_id,
        project: params[:project_id],
        server: params[:id]
      )
      render_mcp_server_unavailable_frame
    rescue BrainClient::UpstreamError
      render_mcp_server_unavailable_frame
    end

    private

    def valid_uuid?(value)
      value.to_s.match?(UUID_RE)
    end

    def render_not_found
      render plain: "Not Found", status: :not_found
    end

    def render_show_unavailable
      render Tabs::McpServerUnavailableComponent.new(
        message: BRAIN_UNAVAILABLE_MSG
      ), status: :service_unavailable
    end

    def render_mcp_server_unavailable_frame
      render turbo_stream: turbo_stream.replace(
        "mcp-server-detail",
        Tabs::McpServerDetailFrameComponent.new(
          project_id: params[:project_id],
          server:     pending_server_hash,
          error:      BRAIN_UPDATE_FAILED_MSG
        )
      ), status: :service_unavailable
    end

    # Accept both the new `server[active]` namespace and the legacy `active`
    # top-level param so old callers/tests continue to work.
    #
    # Guard `params[:server].is_a?(ActionController::Parameters)` before
    # subscript access. If `params[:server]` arrives as a SCALAR (e.g. via
    # `?server=foo` query string), `[:active]` would raise TypeError ("no
    # implicit conversion of Symbol into Integer") and surface as a 500.
    #
    # Last-write-wins: patch_active and patch_description ALWAYS forward the
    # value the user just submitted, with no diff against the server's current
    # state and no `If-Match` / `updated_at` precondition. If two operators
    # edit the same server concurrently the last PATCH wins silently — this is
    # the accepted Phase-0 behavior. Revisit when MCP server config gains real
    # multi-operator workflows (optimistic locking via updated_at, or
    # If-Match against an etag from Brain).
    def patch_active
      return params[:server][:active] == "1" if server_params_hash?
      params[:active] == "1"
    end

    def patch_description
      return params[:server][:description].presence if server_params_hash?
      params[:description].presence
    end

    def server_params_hash?
      params[:server].is_a?(ActionController::Parameters)
    end

    # Reconstruct a server hash from submitted params so the right pane can
    # be re-rendered with the user's typed values preserved after an error.
    def pending_server_hash
      {
        "server_id"   => params[:id],
        "active"      => patch_active,
        "description" => patch_description,
        "updated_at"  => nil
      }
    end

    def brain_client
      @brain_client ||= BrainClient.new(tenant_id: current_tenant_id)
    end
  end
end
