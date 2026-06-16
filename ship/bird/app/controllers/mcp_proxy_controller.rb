# frozen_string_literal: true

# McpProxyController — pass-through gateway from Bird to Brain's MCP endpoints.
#
# Two actions, one per server: #admin and #explore. Both delegate to the same
# private #proxy method which:
#   1. Optionally enforces an OAuth scope check (when mcp_auth_required = true)
#   2. Constructs a McpRackProxy and forwards the rack env to Brain
#   3. Surfaces Brain's status, headers, and body verbatim
#
# Connection refused is mapped to 502 — Brain is down or unreachable. Any
# other upstream status (including 5xx) is forwarded as-is so MCP clients see
# the real Brain error envelope.
class McpProxyController < ApplicationController
  # OAuth scope is the gate for MCP machine endpoints — no action_policy needed.
  skip_verify_authorized

  # Machine endpoint guarded by OAuth Bearer, not browser session.
  skip_before_action :require_browser_account

  # MCP endpoints are machine-to-machine; tenant context comes from the OAuth
  # application, not from a browser session cookie. Skip the session-based
  # tenant setter so that rodauth double-stubs in specs don't need to stub
  # both authorization_token AND logged_in_account.
  skip_before_action :set_current_tenant

  # Disable CSRF — this is a JSON API endpoint hit by MCP clients, not browsers.
  skip_forgery_protection

  # Mirror BrainClient::MAX_RESPONSE_BYTES so the synchronous client and the
  # streaming gateway behave identically under abuse: a Brain response above
  # 5 MB is treated as a 502 rather than ballooning Bird's memory.
  MAX_RESPONSE_BYTES = 5_000_000

  # Internal sentinel: raised when the upstream body exceeds MAX_RESPONSE_BYTES.
  # Caught locally in #render_proxy_response and surfaced as a 502 envelope.
  class BodyTooLarge < StandardError; end

  def admin
    proxy(server: "admin", scope: "admin")
  end

  def explore
    proxy(server: "explore", scope: "explore")
  end

  private

  def proxy(server:, scope:)
    project_id = params.require(:project_id)

    if Rails.application.config.x.mcp_auth_required
      authorized_proxy(server: server, scope: scope, project_id: project_id)
    else
      forward(server: server, project_id: project_id, principal: "anonymous")
    end
  end

  def authorized_proxy(server:, scope:, project_id:)
    # We split rodauth's combined "missing-or-insufficient" 401 into two
    # outcomes: no/invalid token → 401 (rodauth's default), valid token with
    # the wrong scope → 401 + WWW-Authenticate per RFC 6750 §3.1. MCP clients
    # with stock OAuth handlers need the standard insufficient_scope shape to
    # behave correctly.
    #
    # Wrap authorization_token: any raise from rodauth-oauth (malformed JWT,
    # internal lookup error) collapses to "no valid token" — a 401, not a 500.
    # Rescuing StandardError is intentionally broad; a more specific class
    # would silently re-leak future rodauth-oauth error types.
    raised = false
    token_payload = begin
      rodauth.authorization_token
    rescue StandardError
      raised = true
      nil
    end

    # Distinguish "no token presented" (let rodauth surface its standard 401)
    # from "rodauth raised on a malformed token" (synthesize a 401 ourselves
    # without leaking the internal exception message). Calling
    # require_oauth_authorization in the raise path would re-traverse the
    # broken token and could surface internals.
    if raised
      response.headers["WWW-Authenticate"] = %(Bearer error="invalid_token")
      render json: { error: "invalid_token" }, status: :unauthorized
      return
    end
    return rodauth_response { rodauth.require_oauth_authorization(scope) } if token_payload.nil?

    unless token_scopes(token_payload).include?(scope)
      response.headers["WWW-Authenticate"] = %(Bearer error="insufficient_scope", scope="#{scope}")
      render json: { error: "insufficient_scope", scope: scope }, status: :unauthorized
      return
    end

    # current_oauth_application can raise on a DB blip or a deleted row. Treat
    # any failure as an invalid token rather than surfacing a 500 — the caller
    # holds a valid-looking token for an application that no longer exists.
    app = begin
      rodauth.current_oauth_application
    rescue StandardError
      nil
    end
    if app.nil? || app[:client_id].nil?
      response.headers["WWW-Authenticate"] = %(Bearer error="invalid_token")
      render json: { error: "invalid_token" }, status: :unauthorized
      return
    end

    forward(server: server, project_id: project_id, principal: app[:client_id])
  end

  # Rodauth's grants table column name for scopes is configurable
  # (`oauth_grants_scopes_column`). Read via that accessor so a future column
  # rename in rodauth_main stays a single source of truth. The grant payload
  # comes back symbol-keyed under the configured column.
  #
  # Split on a single literal space to match rodauth-oauth's
  # oauth_scope_separator default. A `/\s+/` split would treat embedded tabs
  # as scope boundaries, diverging from how rodauth itself parsed the same
  # string when issuing the token.
  def token_scopes(token_payload)
    column = rodauth.oauth_grants_scopes_column
    scopes_value = token_payload[column] || token_payload[column.to_s]
    # Split on a literal single space (regex form) — NOT String#split(" ")
    # which is the special-case that also collapses tabs/newlines. Tabs in
    # a scope string are part of an opaque scope value per rodauth-oauth's
    # default oauth_scope_separator (single space).
    scopes_value.to_s.split(/ /)
  end

  def forward(server:, project_id:, principal:)
    proxy = McpRackProxy.new(server: server, project_id: project_id, principal: principal)
    # Shallow dup is sufficient: rewrite_env only writes top-level string keys
    # (HTTP_*, PATH_INFO, etc.). We don't mutate any nested values that the
    # original request still references.
    status, headers, body = proxy.call(request.env.dup)
    render_proxy_response(status, headers, body)
  rescue McpRackProxy::MissingSecret
    render json: { status: "error", reason: "MCP gateway is misconfigured: shared secret not set" },
           status: :service_unavailable
  rescue *McpRackProxy::NETWORK_FAILURES => e
    # Log the original errno/host:port server-side for ops; surface only a
    # generic phrase to MCP clients so backend topology and runtime errnos
    # don't leak into client-visible envelopes.
    Rails.logger&.warn("[mcp_proxy] brain unreachable: #{e.class.name}: #{e.message}")
    render json: { status: "error", reason: "brain unreachable" }, status: :bad_gateway
  end

  # Error-envelope ownership boundary:
  #   - Bird-owned errors (502 unreachable, 401 unauthorized, 503 misconfigured)
  #     use { status: "error", reason: "..." } or
  #     { error: "...", scope: ... } — Bird's idiomatic shape.
  #   - Brain-pass-through errors (any 4xx/5xx with a JSON body) keep
  #     Brain's canonical envelope { error: "...", code: "..." } verbatim.
  # This intentionally leaves two shapes on the wire. Clients that want a
  # unified error handler should branch on origin (Bird vs Brain) using
  # the response Content-Type or absence of the `code` key.
  def render_proxy_response(status, headers, body)
    # MCP responses are JSON-RPC payloads consumed programmatically — Rails'
    # default Referrer-Policy header isn't meaningful here, and echoing
    # Brain's value would let upstream config bleed into a non-browser
    # transport. Clear it so the spec's "no Referrer-Policy on the wire"
    # contract holds regardless of Rails default headers.
    response.headers.delete("Referrer-Policy")

    # Cheap pre-check: if Brain declares a Content-Length that already exceeds
    # the cap, reject without reading the body at all. This fires before any
    # allocation when the upstream cooperates and sends the header.
    declared_length = (headers["Content-Length"] || headers["content-length"]).to_i
    if declared_length > MAX_RESPONSE_BYTES
      body.close if body.respond_to?(:close)
      return render_too_large
    end

    # Post-hoc cap: with streaming: false, Net::HTTP buffers Brain's full
    # response before body.each runs, so this check fires after the allocation,
    # not during it. Making it pre-allocation-safe would require streaming: true
    # and a per-chunk budget — a larger architectural change deferred until Brain
    # emits progress events mid-call. Keep as defense-in-depth backstop for
    # cases where Content-Length is absent or understated.
    payload = String.new(encoding: Encoding::BINARY)
    begin
      body.each do |chunk|
        payload << chunk.to_s.b
        # Cap is inclusive: 5_000_000 bytes exactly is allowed; one byte over
        # is a 502. Streaming guard so a giant Brain response can't OOM Bird.
        raise BodyTooLarge if payload.bytesize > MAX_RESPONSE_BYTES
      end
    ensure
      body.close if body.respond_to?(:close)
    end

    content_type = headers["Content-Type"] || headers["content-type"] || "application/octet-stream"

    headers.each do |name, value|
      next if name.casecmp("content-type").zero?
      next if name.casecmp("content-length").zero?

      response.headers[name] = value
    end

    render body: payload, status: status.to_i, content_type: content_type
  rescue BodyTooLarge
    render_too_large
  end

  def render_too_large
    render json: { status: "error", reason: "brain response exceeded #{MAX_RESPONSE_BYTES} bytes" },
           status: :bad_gateway
  end

  def render_unauthorized(error_code)
    response.headers["WWW-Authenticate"] = %(Bearer error="#{error_code}")
    render json: { error: error_code }, status: :unauthorized
  end
end
