# frozen_string_literal: true

require "net/http"
require "json"
require "uri"

# GraphClient — HTTP wrapper for Bird → Context Engine graph API calls.
#
# Points at CE_GRAPH_ADDR (default: localhost:9090). No auth required —
# the CE graph API is unauthenticated in local dev.
class GraphClient
  class Unavailable < StandardError; end

  HTTP_TIMEOUT_SECONDS = 10

  NETWORK_FAILURES = [
    Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EHOSTUNREACH,
    Errno::ETIMEDOUT, Net::OpenTimeout, Net::ReadTimeout, SocketError
  ].freeze

  def initialize(project_id: nil)
    @project_id = project_id
    addr = ENV.fetch("CE_GRAPH_ADDR", "localhost:9090")
    @uri = URI.parse("http://#{addr}")
  end

  def available?
    get("/healthz")
    true
  rescue Unavailable
    false
  end

  def search(query, limit: 20, types: "Entity")
    params = { "q" => query, "limit" => limit.to_s }
    params["types"] = types unless types.nil? || types.to_s.empty?
    params["project_id"] = @project_id if @project_id
    path = "/api/v1/search?#{URI.encode_www_form(params)}"
    get(path)
  end

  def traverse(slug, depth: 2, edge_types: nil)
    params = { "slug" => slug, "depth" => depth.to_s }
    params["edge_types"] = edge_types if edge_types
    params["project_id"] = @project_id if @project_id
    path = "/api/v1/traverse?#{URI.encode_www_form(params)}"
    get(path)
  end

  private

  def get(path)
    http = Net::HTTP.new(@uri.host, @uri.port)
    http.read_timeout  = HTTP_TIMEOUT_SECONDS
    http.open_timeout  = HTTP_TIMEOUT_SECONDS
    http.write_timeout = HTTP_TIMEOUT_SECONDS

    req = Net::HTTP::Get.new(path)
    req["Accept"] = "application/json"

    response = http.request(req)
    code = response.code.to_i
    raise Unavailable, "CE graph returned #{code}" unless code < 300

    return {} if response.body.nil? || response.body.empty?
    JSON.parse(response.body)
  rescue *NETWORK_FAILURES => e
    raise Unavailable, e.message
  end
end
