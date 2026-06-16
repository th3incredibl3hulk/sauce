# frozen_string_literal: true

require "rack/proxy"
require "net/http"
require "socket"

# McpRackProxy — Rack::Proxy subclass that forwards Bird's `/mcp/{server}/:project_id`
# requests to Brain's matching endpoint on loopback (default 127.0.0.1:8080).
#
# Why we don't just pass through Authorization: Brain trusts exactly one caller
# (Bird) via BIRD_BRAIN_SHARED_SECRET. The inbound bearer token (an end-user
# OAuth grant) means nothing to Brain — we strip it and substitute the shared
# secret. The principal we authenticated is forwarded separately as
# X-Finch-Principal so Brain can audit "which Bird user did this."
#
# We use streaming: false so the upstream call goes through Net::HTTP#request
# (which WebMock intercepts) rather than rack-proxy's HttpStreamingResponse
# wrapper. The proxy buffers Brain's full response before forwarding.
#
# On SSE: MCP 2025-03 streamable HTTP allows the server to encode its POST
# response as either application/json (single JSON-RPC reply) or
# text/event-stream (multiple JSON-RPC messages, e.g. progress notifications
# during a long tool call). mcp-go in stateless mode picks the cheapest
# shape — for Brain's current synchronous tool surface that's always JSON.
# Buffering is therefore correct today but would block incremental SSE
# delivery if Brain ever emits progress events mid-call. Switch to
# streaming: true (and rework the WebMock specs) at that point.
class McpRackProxy < Rack::Proxy
  # Local error type. We deliberately do NOT raise BrainClient::MissingSecret —
  # the proxy path doesn't go through BrainClient and shouldn't couple to it.
  class MissingSecret < StandardError; end

  # Inbound `HTTP_*` request headers we allow to reach Brain. Anything else
  # (cookies, X-Forwarded-*, smuggled X-Custom-* keys) is stripped to keep
  # Brain's trust surface narrow. Note: Rack stores Content-Type and
  # Content-Length under CONTENT_TYPE / CONTENT_LENGTH (no HTTP_ prefix), so
  # they survive this filter naturally.
  #
  # MCP protocol headers (2025-03 streamable-HTTP spec):
  #   HTTP_MCP_PROTOCOL_VERSION — client advertises spec version (e.g. "2025-03-26")
  #   HTTP_MCP_SESSION_ID       — mcp-go reads this to resume stateful sessions
  # Both are harmless under WithStateLess(true) but required for future stateful
  # clients; stripping them would break session resumption silently.
  ALLOWED_REQUEST_HEADERS = %w[
    HTTP_AUTHORIZATION
    HTTP_ACCEPT
    HTTP_CONTENT_TYPE
    HTTP_X_FINCH_TENANT
    HTTP_X_FINCH_PRINCIPAL
    HTTP_MCP_PROTOCOL_VERSION
    HTTP_MCP_SESSION_ID
  ].freeze

  # Response headers we never echo back to MCP clients regardless of what
  # Brain emits. Defense-in-depth: Bird/Rails set its own security headers
  # (X-Frame-Options, X-Content-Type-Options, etc.) and a misconfigured
  # upstream shouldn't be able to clobber them or leak cookies through the
  # gateway. Transfer-Encoding/Content-Encoding are hop-by-hop and managed
  # by Rack on this hop — passing Brain's would corrupt the response.
  STRIPPED_RESPONSE_HEADERS = %w[
    set-cookie server x-powered-by
    x-frame-options content-security-policy strict-transport-security
    x-content-type-options referrer-policy
    transfer-encoding content-encoding
  ].freeze

  # Network-layer failures we map to 502 in the controller. Unlike
  # BrainClient::NETWORK_FAILURES, we deliberately exclude Net::HTTPBadResponse:
  # that's a malformed-response error from a reachable upstream, semantically a
  # 502 already via the response branch — bucketing it under "network failure"
  # would mask a real protocol bug.
  NETWORK_FAILURES = [
    Errno::ECONNREFUSED,
    Errno::EHOSTUNREACH,
    Errno::ENETUNREACH,
    Errno::ECONNRESET,
    Net::ReadTimeout,
    Net::OpenTimeout,
    SocketError,
    EOFError,
    IOError
    # Intentionally NOT including Net::HTTPBadResponse: that's a malformed-
    # response error from a reachable upstream, semantically a 502 already
    # via the response branch — bucketing it under "network failure" would
    # mask a real protocol bug.
  ].freeze

  # IMPORTANT: do NOT cache McpRackProxy instances as class constants
  # (e.g. `ADMIN_PROXY = McpRackProxy.new(...)`) — @server, @project_id, and
  # @principal are per-request state. A cached instance would leak the first
  # caller's project_id/principal across all subsequent requests. Always
  # instantiate per request inside the controller.
  def initialize(server:, project_id:, principal:)
    @server     = server
    @project_id = project_id
    @principal  = principal
    super(backend: backend_url, streaming: false)
  end

  def rewrite_env(env)
    env["HTTP_AUTHORIZATION"]      = "Bearer #{shared_secret}"
    env["HTTP_X_FINCH_PRINCIPAL"]  = @principal
    env["PATH_INFO"]               = "/mcp/#{@server}/#{@project_id}"
    env["REQUEST_URI"]             = env["PATH_INFO"]
    # Drop any inbound query string. MCP streamable HTTP (2025-03) doesn't
    # use query params on the transport endpoint — they're not part of the
    # JSON-RPC envelope. Forwarding them would expand Bird's trust surface
    # for no benefit. Reconsider only if a future MCP transport spec uses
    # them meaningfully.
    env["QUERY_STRING"]            = ""

    # Strip every HTTP_* key not in the allowlist. Order matters: the four
    # controller-managed keys above are in ALLOWED_REQUEST_HEADERS so they
    # survive this filter. This also kills HTTP_X_FORWARDED_FOR/HOST/PROTO
    # before Rack::Proxy's extract_http_request_headers reads them.
    env.keys.each do |key|
      next unless key.start_with?("HTTP_")

      env.delete(key) unless ALLOWED_REQUEST_HEADERS.include?(key)
    end

    env
  end

  def rewrite_response(triplet)
    status, headers, body = triplet
    headers = headers.reject { |name, _| STRIPPED_RESPONSE_HEADERS.include?(name.to_s.downcase) }
    # Rack 3 permits array-valued response headers; rack-proxy's
    # normalize_headers joins arrays with "\n" before we see them. Coerce
    # both shapes to a comma-joined string to preserve information safely
    # and avoid leaking newlines onto the wire (which Rack 3 forbids).
    headers = headers.transform_values do |v|
      next v.join(", ") if v.is_a?(Array)
      next v.gsub("\n", ", ") if v.is_a?(String) && v.include?("\n")

      v
    end
    [ status, headers, body ]
  end

  # Override rack-proxy's class method to avoid appending REMOTE_ADDR to
  # X-Forwarded-For. Bird's MCP gateway is the trust boundary: we don't want
  # to leak the inbound client IP into an X-Forwarded-For chain on the
  # upstream call. The C5 allowlist already drops any inbound
  # HTTP_X_FORWARDED_FOR; this prevents re-introducing one.
  def self.extract_http_request_headers(env)
    headers = env.reject do |k, v|
      !(/^HTTP_[A-Z0-9_\.]+$/ === k) || v.nil?
    end.map do |k, v|
      [ reconstruct_header_name(k), v ]
    end.then { |pairs| build_header_hash(pairs) }

    headers
  end

  private

  def backend_url
    addr = ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080")
    "http://#{addr}"
  end

  def shared_secret
    secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
    raise MissingSecret, "BIRD_BRAIN_SHARED_SECRET is unset" if secret.nil? || secret.empty?

    secret
  end
end
