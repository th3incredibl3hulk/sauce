# frozen_string_literal: true

require "net/http"
require "json"
require "uri"
require "cgi"
require "active_support/core_ext/hash/keys"

# BrainClient — minimal HTTP wrapper for Bird → Brain calls.
#
# Adds Authorization: Bearer <BIRD_BRAIN_SHARED_SECRET> and X-Finch-Tenant
# to every request and points at FINCH_BRAIN_ADDR. Brain trusts exactly one
# caller (Bird) via this shared secret; see architecture §6.3 and ADR-002 §4.
#
# Usage:
#   client = BrainClient.new(tenant_id: "550e8400-e29b-41d4-a716-446655440000")
#   result = client.healthz  # => { "status" => "ok", ... }
class BrainClient
  class MissingSecret < StandardError; end

  # Raised when a call to Brain fails. `upstream_status` carries the HTTP
  # status code when Brain answered with a non-2xx response, or nil when the
  # network layer itself failed (connection refused, timeouts).
  class UpstreamError < StandardError
    attr_reader :upstream_status

    def initialize(message, upstream_status: nil)
      super(message)
      @upstream_status = upstream_status
    end
  end

  class NotFound < UpstreamError; end

  # ValidationError is the canonical name; InvalidRequest is kept as an alias
  # because the Brain OpenAPI doc and some downstream callers still use it.
  class ValidationError < UpstreamError; end
  InvalidRequest = ValidationError

  # Raised when Brain returns `"code":"not_configured"` — the target server
  # exists in the catalogue but has never been activated/configured by the
  # tenant. IS-A ValidationError so existing `rescue ValidationError` clauses
  # still catch it, but callers can rescue it independently for a specific UX.
  class ServerNotConfigured < ValidationError; end

  class Unauthorized < UpstreamError; end
  class Conflict < UpstreamError; end
  class PayloadTooLarge < UpstreamError; end
  class ServerError < UpstreamError; end
  # VersionConflict (HTTP 412) is a distinct exception from Conflict (HTTP 409):
  # the client sent a mismatched If-Match ETag. It is NOT a subclass of Conflict
  # so callers can rescue them independently.
  class VersionConflict < UpstreamError; end

  # Brain error envelope `code` → typed exception. Codes not listed fall
  # through to generic UpstreamError. Keep this in sync with Brain's
  # internal/httpapi/errors.go.
  ERROR_CODE_TO_CLASS = {
    "not_found"         => NotFound,
    "invalid_request"   => ValidationError,
    "not_configured"    => ServerNotConfigured,
    "unauthorized"      => Unauthorized,
    "conflict"          => Conflict,
    "version_conflict"  => VersionConflict,
    "payload_too_large" => PayloadTooLarge,
    "internal"          => ServerError
  }.freeze
  private_constant :ERROR_CODE_TO_CLASS

  # Raised before any network call when a protected method is called without
  # a tenant_id.
  class TenantRequired < ArgumentError; end

  # Raised when Brain's X-Finch-Resolved-Tenant echo header is missing or does
  # not match the @tenant_id the client sent. Defense-in-depth against tenant-
  # routing bugs in Brain — see ADR-002 §4. Raised before the response body
  # is parsed, so callers cannot observe data belonging to the wrong tenant.
  class TenantMismatch < StandardError
    attr_reader :upstream_status
    def initialize(msg, upstream_status: nil)
      super(msg)
      @upstream_status = upstream_status
    end
  end

  HTTP_TIMEOUT_SECONDS  = 5
  DISTILL_TIMEOUT_SECONDS = 120
  BATCH_DISTILL_TIMEOUT_SECONDS = 300
  SEARCH_MAX_LIMIT      = 200
  MAX_RESPONSE_BYTES    = 5_000_000
  FORBIDDEN_EXTRA_HEADERS = %w[Authorization X-Finch-Tenant Content-Type].map(&:downcase).freeze
  NETWORK_FAILURES = [
    Errno::ECONNREFUSED,
    Net::ReadTimeout,
    Net::OpenTimeout,
    SocketError,
    Errno::EHOSTUNREACH,
    Errno::ENETUNREACH,
    Errno::ECONNRESET,
    EOFError,
    IOError,
    Net::HTTPBadResponse
  ].freeze
  private_constant :HTTP_TIMEOUT_SECONDS, :DISTILL_TIMEOUT_SECONDS, :BATCH_DISTILL_TIMEOUT_SECONDS, :MAX_RESPONSE_BYTES, :NETWORK_FAILURES, :FORBIDDEN_EXTRA_HEADERS

  # Read the shared secret and Brain address from ENV (populated by direnv in
  # dev; injected by the orchestrator in production). Never read from Rails
  # credentials or a .env file — see ADR-002 §5.
  #
  # tenant_id: required UUID forwarded as X-Finch-Tenant on every protected
  # request. Brain enforces its presence; callers must supply it.
  def initialize(tenant_id: nil)
    @secret = ENV["BIRD_BRAIN_SHARED_SECRET"]
    raise MissingSecret, "BIRD_BRAIN_SHARED_SECRET is unset — run 'direnv allow' inside ship/, or check that mise + direnv hooks are loaded in your shell" if @secret.nil? || @secret.empty?

    @tenant_id = tenant_id

    addr = ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080")
    @uri = URI.parse("http://#{addr}")
  end

  def healthz
    get("/healthz")
  end

  # ---------------------------------------------------------------------------
  # Projects
  # ---------------------------------------------------------------------------

  def list_projects
    require_tenant!
    get("/v1/projects")
  end

  def create_project(name:, description: nil, use_case: nil)
    require_tenant!
    body = { "name" => name }
    body["description"] = description unless description.nil?
    body["use_case"] = use_case unless use_case.nil?
    post("/v1/projects", body)
  end

  def get_project(id)
    require_tenant!
    get("/v1/projects/#{encode_segment(id)}")
  end

  def delete_project(id)
    require_tenant!
    delete("/v1/projects/#{encode_segment(id)}")
  end

  def update_project(id, name: nil, description: nil, use_case: nil)
    raise ArgumentError, "update_project requires at least one of name:, description:, or use_case:" if name.nil? && description.nil? && use_case.nil?
    require_tenant!
    body = {}
    body["name"] = name unless name.nil?
    body["description"] = description unless description.nil?
    body["use_case"] = use_case unless use_case.nil?
    patch("/v1/projects/#{encode_segment(id)}", body)
  end

  # ---------------------------------------------------------------------------
  # Notes
  # ---------------------------------------------------------------------------

  # :reek:FeatureEnvy — `params` is a local accumulator, hash-shaped by design.
  # :reek:UnusedParameters — `alias` is consumed via binding.local_variable_get below.
  def list_notes(project_id, type: nil, alias: nil, limit: nil)
    require_tenant!
    # `alias` is a Ruby keyword, so the local can't be referenced by name —
    # binding.local_variable_get is the standard escape hatch.
    alias_filter = binding.local_variable_get(:alias)
    params = {}
    params["type"]  = type         unless type.nil?
    params["alias"] = alias_filter unless alias_filter.nil?
    params["limit"] = limit        unless limit.nil?
    path = "/v1/projects/#{encode_segment(project_id)}/notes"
    path += "?#{URI.encode_www_form(params)}" unless params.empty?
    get(path)
  end

  # author_type and author_id are forwarded as-is to Brain when set; nil → key
  # omitted from payload. Brain's column defaults (ce:HumanAuthor / NULL) apply on the server side.
  def create_note(project_id, title:, body: nil, frontmatter: nil, type: nil, aliases: nil, author_type: nil, author_id: nil, **extra)
    raise ArgumentError, "unknown keys: #{extra.keys.join(', ')}" if extra.any?
    require_tenant!
    payload = { "title" => title }
    payload["body"]        = body        unless body.nil?
    payload["frontmatter"] = frontmatter.deep_stringify_keys unless frontmatter.nil?
    payload["type"]        = type        unless type.nil?
    payload["aliases"]     = aliases     unless aliases.nil?
    # Callers passing author_id should derive it from authenticated session; Brain treats it as opaque.
    payload["author_type"] = author_type unless author_type.nil?
    payload["author_id"]   = author_id   unless author_id.nil?
    post("/v1/projects/#{encode_segment(project_id)}/notes", payload)
  end

  def get_note(id)
    require_tenant!
    get("/v1/notes/#{encode_segment(id)}")
  end

  def replace_note(id, title:, body:, frontmatter: nil, type: nil, aliases: nil, if_match: nil, **extra)
    raise ArgumentError, "unknown keys: #{extra.keys.join(', ')}" if extra.any?
    require_tenant!
    payload = { "title" => title, "body" => body }
    payload["frontmatter"] = frontmatter.deep_stringify_keys unless frontmatter.nil?
    payload["type"]        = type                            unless type.nil?
    payload["aliases"]     = aliases                         unless aliases.nil?
    headers = if_match ? { "If-Match" => if_match } : {}
    put("/v1/notes/#{encode_segment(id)}", payload, extra_headers: headers)
  end

  def delete_note(id)
    require_tenant!
    delete("/v1/notes/#{encode_segment(id)}")
  end

  # ---------------------------------------------------------------------------
  # Links
  # ---------------------------------------------------------------------------

  def create_link(note_id, to_note:)
    require_tenant!
    post("/v1/notes/#{encode_segment(note_id)}/links", { "to_note" => to_note })
  end

  # ---------------------------------------------------------------------------
  # References
  # ---------------------------------------------------------------------------

  def list_references(note_id)
    require_tenant!
    get("/v1/notes/#{encode_segment(note_id)}/references")
  end

  # ---------------------------------------------------------------------------
  # Search
  # ---------------------------------------------------------------------------

  def search(project_id, q:, limit: nil)
    require_tenant!
    if limit && limit > SEARCH_MAX_LIMIT
      raise ArgumentError, "limit #{limit} exceeds SEARCH_MAX_LIMIT (#{SEARCH_MAX_LIMIT})"
    end
    params = { "q" => q }
    params["limit"] = limit unless limit.nil?
    path = "/v1/projects/#{encode_segment(project_id)}/search?#{URI.encode_www_form(params)}"
    get(path)
  end

  # Sentinel for "caller did not pass this kwarg" — distinct from nil (which
  # may be a valid payload value for nullable fields like description).
  FIELD_NOT_SET = Object.new.freeze
  private_constant :FIELD_NOT_SET

  # ---------------------------------------------------------------------------
  # MCP Servers
  # ---------------------------------------------------------------------------

  def list_edges(project_id)
    require_tenant!
    get("/v1/projects/#{encode_segment(project_id)}/edges")
  end

  def list_mcp_servers(project_id)
    require_tenant!
    get("/v1/projects/#{encode_segment(project_id)}/mcp-servers")
  end

  # Partially updates a single MCP server config row. Only the kwargs that
  # are explicitly passed are included in the PATCH body — absent means
  # "don't touch this field". description: nil means "clear description".
  def update_mcp_server(project_id:, server_id:, active: FIELD_NOT_SET, description: FIELD_NOT_SET)
    require_tenant!
    payload = {}
    payload["active"]      = active      unless active.equal?(FIELD_NOT_SET)
    payload["description"] = description unless description.equal?(FIELD_NOT_SET)
    patch(
      "/v1/projects/#{encode_segment(project_id)}/mcp-servers/#{encode_segment(server_id)}",
      payload
    )
  end

  # ---------------------------------------------------------------------------
  # MCP Logs
  # ---------------------------------------------------------------------------

  # Returns the full MCPCallLogDetail hash for a single log entry.
  # Raises BrainClient::NotFound when the log id is missing or belongs to a
  # different project / tenant (Brain returns 404 in both cases).
  def get_mcp_log(project_id, log_id)
    require_tenant!
    get("/v1/projects/#{encode_segment(project_id)}/mcp-logs/#{encode_segment(log_id)}")
  end

  # Returns the Brain response hash directly: { "logs" => [...], "next_cursor" => uuid|nil }.
  # limit: nil uses Brain's default (50). before: nil fetches from the most recent.
  def list_mcp_logs(project_id, limit: nil, before: nil)
    require_tenant!
    params = {}
    params["limit"]  = limit  unless limit.nil?
    params["before"] = before unless before.nil?
    path = "/v1/projects/#{encode_segment(project_id)}/mcp-logs"
    path += "?#{URI.encode_www_form(params)}" unless params.empty?
    get(path)
  end

  # ---------------------------------------------------------------------------
  # Distill (overlay extraction)
  # ---------------------------------------------------------------------------

  def distill_note(project_id, note_id, ontology: nil)
    require_tenant!
    path = "/v1/projects/#{encode_segment(project_id)}/notes/#{encode_segment(note_id)}/distill"
    path += "?ontology=#{encode_segment(ontology)}" if ontology
    post(path, nil, timeout: DISTILL_TIMEOUT_SECONDS)
  end

  def distill_batch(project_id, note_ids, ontology: nil)
    require_tenant!
    path = "/v1/projects/#{encode_segment(project_id)}/distill-batch"
    path += "?ontology=#{encode_segment(ontology)}" if ontology
    post(path, { note_ids: note_ids }, timeout: BATCH_DISTILL_TIMEOUT_SECONDS)
  end

  def dedup_project(project_id)
    require_tenant!
    post("/v1/projects/#{encode_segment(project_id)}/dedup", nil,
         timeout: DISTILL_TIMEOUT_SECONDS)
  end

  # ---------------------------------------------------------------------------
  # Ontologies
  # ---------------------------------------------------------------------------

  def list_ontologies
    require_tenant!
    get("/v1/ontologies")
  end

  def get_ontology(name)
    require_tenant!
    get("/v1/ontologies/#{encode_segment(name)}")
  end

  private

  def require_tenant!
    return unless @tenant_id.nil? || @tenant_id.empty?
    raise TenantRequired, "tenant_id is required for this method — pass tenant_id: to BrainClient.new"
  end

  def get(path)
    request(Net::HTTP::Get, path)
  end

  def post(path, body, timeout: nil)
    request(Net::HTTP::Post, path, body: body, timeout: timeout)
  end

  def put(path, body, extra_headers: {})
    request(Net::HTTP::Put, path, body: body, extra_headers: extra_headers)
  end

  def delete(path)
    request(Net::HTTP::Delete, path)
  end

  def patch(path, body = nil)
    request(Net::HTTP::Patch, path, body: body)
  end

  def request(verb_class, path, body: nil, extra_headers: {}, timeout: nil)
    bad = extra_headers.keys.map { |k| k.to_s.downcase }.intersection(FORBIDDEN_EXTRA_HEADERS)
    raise ArgumentError, "extra_headers may not override reserved headers: #{bad.join(', ')}" if bad.any?

    t = timeout || HTTP_TIMEOUT_SECONDS
    http = Net::HTTP.new(@uri.host, @uri.port)
    http.read_timeout  = t
    http.open_timeout  = t
    http.write_timeout = t

    req = verb_class.new(path)
    attach_headers(req)
    extra_headers.each { |k, v| req[k] = v }
    if body
      req["Content-Type"] = "application/json"
      req.body = body.to_json
    end

    handle_response(http.request(req))
  rescue *NETWORK_FAILURES => e
    raise UpstreamError.new(e.message, upstream_status: nil)
  end

  # :reek:FeatureEnvy — response is the data we're inspecting; moving the dispatch elsewhere would add a class for no benefit.
  def handle_response(response)
    code = response.code.to_i

    verify_tenant_echo!(response, code) if @tenant_id

    if code < 300
      # 204 No Content — return nil rather than attempting JSON.parse("")
      return nil if response.body.nil? || response.body.empty?

      body = read_body(response.body, code)

      begin
        parsed = JSON.parse(body)
      rescue JSON::ParserError
        raise UpstreamError.new("brain returned non-JSON response", upstream_status: code)
      end

      # A JSON null body on a 200 is not a valid collection response
      raise UpstreamError.new("brain returned null body", upstream_status: code) if parsed.nil?

      return parsed
    end

    body = read_body(response.body, code)
    error_msg, error_code = parse_error_envelope(body)
    error_class = ERROR_CODE_TO_CLASS.fetch(error_code, UpstreamError)
    raise error_class.new(error_msg, upstream_status: code)
  end

  # Defense-in-depth: refuse to surface a response body unless Brain echoes the
  # tenant we asked for. Runs before both success and error branches so a
  # tenant-routing bug in Brain cannot leak another tenant's error payload
  # either. Case-insensitive because UUIDs are canonically lowercase but the
  # comparison must not depend on either side's casing.
  def verify_tenant_echo!(response, upstream_status)
    echo = response["X-Finch-Resolved-Tenant"]
    expected = @tenant_id.to_s.downcase
    return if echo && echo.downcase == expected

    raise TenantMismatch.new(
      "tenant echo absent or mismatched (expected: #{@tenant_id}, got: #{echo.inspect})",
      upstream_status: upstream_status
    )
  end

  # Checks the byte size of body against MAX_RESPONSE_BYTES. Raises
  # UpstreamError (with the original HTTP status) if over the limit; returns
  # the body string unchanged otherwise. Called for both success and error
  # branches so that an oversized 5xx body cannot OOM before parse_error_envelope.
  def read_body(body, upstream_status)
    return body if body.nil? || body.empty?
    if body.bytesize > MAX_RESPONSE_BYTES
      raise UpstreamError.new(
        "brain response body too large (#{body.bytesize} bytes, max #{MAX_RESPONSE_BYTES})",
        upstream_status: upstream_status
      )
    end
    body
  end

  # Brain's typed error envelope. Two shapes are accepted:
  #   1. flat:   {"error":"msg","code":"invalid_request"}
  #   2. nested: {"error":{"message":"msg","code":"invalid_request"}}
  # Any other value for "error" (Array, Number, nil, etc.) falls back to the
  # generic message — callers always receive a String error message.
  # Falls back to a generic message when the body is missing/non-JSON.
  def parse_error_envelope(body)
    envelope = JSON.parse(body)
    err      = envelope["error"]
    if err.is_a?(Hash)
      [ err["message"] || "brain returned non-success", err["code"] || envelope["code"] ]
    elsif err.is_a?(String)
      [ err, envelope["code"] ]
    else
      [ "brain returned non-success", envelope["code"] ]
    end
  rescue JSON::ParserError, NoMethodError, TypeError
    [ "brain returned non-success", nil ]
  end

  def attach_headers(request)
    request["Authorization"]  = "Bearer #{@secret}"
    request["Accept"]         = "application/json"
    request["X-Finch-Tenant"] = @tenant_id if @tenant_id
  end

  def stringify_keys(hash)
    hash.transform_keys(&:to_s)
  end

  # :reek:UtilityFunction — intentional extraction; same instance scope as the rest of the private helpers.
  # :reek:FeatureEnvy
  def encode_segment(id)
    CGI.escape(id.to_s)
  end
end
