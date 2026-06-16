# frozen_string_literal: true

# Bird MCP gateway feature configuration. Read once at boot; the proxy
# controller reads Rails.application.config.x.mcp_auth_required at request time.
mcp_auth_required = ActiveModel::Type::Boolean.new
  .cast(ENV.fetch("BIRD_MCP_AUTH_REQUIRED", "false"))

Rails.application.config.x.mcp_auth_required = mcp_auth_required

# Production tripwire. Auth-disabled is acceptable only in development and test.
# Staging, canary, and production must fail closed — `Rails.env.production?` alone
# would let RAILS_ENV=staging bypass this check silently. Invert the guard to
# allow only the two known-safe environments; everything else (production,
# staging, canary, or an unrecognised RAILS_ENV) is treated as unsafe.
if !mcp_auth_required && !Rails.env.development? && !Rails.env.test? &&
    ENV["BIRD_MCP_AUTH_OPT_OUT"] != "1"
  abort(
    "FATAL: BIRD_MCP_AUTH_REQUIRED is false outside dev/test and BIRD_MCP_AUTH_OPT_OUT is not set. " \
    "Set BIRD_MCP_AUTH_REQUIRED=true (recommended) or BIRD_MCP_AUTH_OPT_OUT=1 to acknowledge running unauthenticated."
  )
elsif !mcp_auth_required
  Rails.logger&.warn(
    "[finch_mcp] BIRD_MCP_AUTH_REQUIRED=false — MCP gateway is unauthenticated. " \
    "Only acceptable in development/test; production must set BIRD_MCP_AUTH_REQUIRED=true."
  )
end

# Constrain Brain's address to loopback. The shared secret is the only
# authentication on the upstream call; if FINCH_BRAIN_ADDR were ever set to
# an external host (e.g. instance metadata services), Bird would happily
# leak that secret. Limit to localhost / loopback explicitly.
#
# We use URI.parse to extract the host because split(":", 2).first is wrong
# for IPv6: "[::1]:8080".split(":", 2).first → "[" (corrupt), and
# "::1:8080".split(":", 2).first → "" (empty). URI wraps the address in a
# synthetic http:// scheme so the parser handles both IPv4 and bracket-quoted
# IPv6 correctly and strips the brackets from the returned host.
finch_brain_addr = ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080")
finch_brain_host = begin
  URI.parse("http://#{finch_brain_addr}").host
rescue URI::InvalidURIError
  nil
end
unless %w[127.0.0.1 localhost ::1].include?(finch_brain_host)
  abort(
    "FATAL: FINCH_BRAIN_ADDR=#{finch_brain_addr.inspect} is not loopback. " \
    "Bird's MCP gateway forwards BIRD_BRAIN_SHARED_SECRET to this address; " \
    "external hosts would leak the secret. Set FINCH_BRAIN_ADDR to 127.0.0.1:<port> or localhost:<port>."
  )
end
