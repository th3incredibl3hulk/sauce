# frozen_string_literal: true

require "base64"

# Rack::Attack rate limiting on Bird's auth endpoints.
#
# Seven throttle rules. Rack::Attack evaluates ALL throttles per request
# and 429s if any rule matches; declaration order only affects the order
# of counter increments and the value of `rack.attack.matched` when
# multiple rules trip on the same request (first match wins for the
# matched name). It is NOT a short-circuit on first match — every rule
# below increments its counter on every applicable request.
#
# "bucket_ip" below refers to BirdRackAttack.bucket_ip(req): returns
# REMOTE_ADDR when set and non-empty, the literal "unix-socket" sentinel
# when REMOTE_ADDR is "" (Thruster path), and falls through to req.ip
# when REMOTE_ADDR is nil. Note: req.ip walks X-Forwarded-For when
# REMOTE_ADDR is a trusted proxy (loopback only per application.rb), so
# loopback peers + spoofed XFF land in per-XFF buckets — by design;
# this is the path the smoke harness exercises.
#
#   1. "auth/ip"           — 80 attempts / 60s on POST auth write paths (keyed by bucket_ip).
#   2. "login/email"       — 20 attempts / 60s on POST /login (keyed by normalised
#                             email: downcase + strip).
#   3. "remember/ip"       — 80 requests / 60s on POST auth paths bearing a `_remember`
#                             cookie (keyed by bucket_ip).
#   4. "oauth/token/by_ip" — 60 requests / 60s on POST /oauth/token (keyed by req.ip
#                             directly, NOT bucket_ip — no unix-socket sentinel, see
#                             sauce-i23q for the alignment plan).
#   5. "oauth/ip"          — 40 requests / 30s on POST /oauth/token (keyed by bucket_ip).
#                             Stricter burst cap; coexists with by_ip as defense in depth.
#   6. "oauth/client_id"   — 25 requests / 60s on POST /oauth/token (keyed by client_id,
#                             extracted from HTTP Basic auth or form params per RFC 6749 §2.3.1).
#   7. "invite_accept/ip"  — 40 requests / 60s on POST invite-acceptance (keyed by bucket_ip).
#   8. "signup_redeem/ip"  — 20 requests / 60s on POST signup-link redemption (keyed by bucket_ip).
#
# Loopback (127.0.0.1, ::1) is safelisted so request specs and on-host
# probes are never throttled by accident.
#
# Trust-posture decision (BIRD_LOOPBACK_SAFELIST, sauce-23by):
#   Setting BIRD_LOOPBACK_SAFELIST=0 disables ONLY the loopback safelist
#   below. It does NOT relax trusted-proxy promotion: Rails
#   `config.action_dispatch.trusted_proxies` and `Rack::Request.ip_filter`
#   (config/application.rb) remain pinned to loopback only. The smoke
#   harness therefore exercises Bird in a posture identical to a real
#   proxy deployment — loopback is still a trusted proxy, req.ip still
#   walks X-Forwarded-For — it just stops being throttle-exempt.
#
# Throttled responses branch on Accept:
#   - HTML clients → 429 + Location header (informational; browsers don't follow
#                    Location on a 429) + HTML body with the throttle message.
#   - JSON clients → 429 + {"error":"rate_limit_exceeded"} body.
#
# Thruster / Unix-socket topology — Phase 0 trade-off (see also bucket_ip):
#   When Thruster proxies over a Unix socket, REMOTE_ADDR arrives as "".
#   bucket_ip collapses all such requests into a single "unix-socket" bucket.
#   This means one attacker can exhaust the per-rule throttle limit for the
#   entire appliance, locking out all co-located users. This is an accepted
#   Phase 0 trade-off: the appliance is single-tenant so there is no other
#   legitimate user to lock out. The alternative — using X-Forwarded-For as
#   the discriminator — re-opens the XFF-spray bypass that the sentinel was
#   introduced to close. Revisit before any multi-tenant or hosted deployment.

# In-memory store. Each Puma worker has its own counters — that is acceptable
# for the demo deployment shape (single appliance container). When we scale
# horizontally we'll switch to solid_cache.
Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new(size: 8.megabytes)

module BirdRackAttack
  unless const_defined?(:AUTH_WRITE_PATHS)
    AUTH_WRITE_PATHS = %w[/login /create-account /change-password /remember /close-account].freeze
    THROTTLE_MESSAGE = "Too many attempts. Please wait and try again."

    # Cap the JSON body read in the login/email throttle. A single oversized
    # JSON body should not be allowed to allocate unbounded memory inside the
    # throttle middleware. 64 KB is far above any legitimate login payload.
    MAX_LOGIN_JSON_BYTES = 64 * 1024

    # Matches POST /invites/:tenant_slug/:token/accept exactly. Anchored on
    # both ends so paths like /foo/invites/x/y/accept or
    # /invites/x/y/accept/extra do not slip through, and each segment is
    # restricted to a single path component so /invites/a/b/c/accept does not
    # match either.
    INVITE_ACCEPT_PATH = %r{\A/invites/[^/]+/[^/]+/accept\z}

    # Matches POST /signup/:tenant_slug/:token exactly. Anchored on both ends
    # so paths like /foo/signup/x/y or /signup/x/y/extra do not slip through,
    # and each segment is restricted to a single path component.
    SIGNUP_REDEEM_PATH = %r{\A/signup/[^/]+/[^/]+\z}

    # Map throttled-request paths back to the form they came from. Anything
    # else falls through to /login as a safe default.
    REDIRECT_TARGETS = Hash.new("/login").merge!(
      "/create-account"  => "/create-account",
      "/change-password" => "/change-password"
    ).freeze
  end

  # Boot-time check: warn if WEB_CONCURRENCY > 1 because Rack::Attack uses a
  # per-process MemoryStore — counters do not aggregate across workers.
  # Extracted so specs can invoke it directly without reloading the whole file
  # (which would re-register throttles, reset the cache store, and emit
  # constant-redefinition warnings).
  def self.warn_if_multi_worker(env: ENV)
    return unless env.fetch("WEB_CONCURRENCY", "1").to_i > 1
    return if env.fetch("BIRD_ALLOW_MULTI_WORKER", "").to_s.strip == "1"

    raise <<~MSG.strip
      FATAL: WEB_CONCURRENCY > 1 is not supported with MemoryStore rate limiting.
      Each Puma worker has independent counters — effective throttle limits
      multiply by worker count, silently weakening all throttles.
      Switch to a shared cache store (solid_cache) before scaling, or set
      BIRD_ALLOW_MULTI_WORKER=1 to explicitly acknowledge this behaviour.
    MSG
  end

  # Boot-time check: in production, TLS_DOMAIN MUST be set. When TLS_DOMAIN is
  # blank, Thruster enables FORWARD_HEADERS, allowing X-Forwarded-For spoofing
  # to bypass IP-based throttles entirely. Refuse to boot loudly so this can
  # never silently regress.
  def self.assert_tls_safe!(env:, rails_env: Rails.env)
    return unless rails_env.production?
    return if env.fetch("TLS_DOMAIN", "").to_s.strip != ""
    return if env.fetch("BIRD_INSECURE_NO_TLS", "").to_s.strip == "1"

    raise <<~MSG.strip
      FATAL: TLS_DOMAIN must be set in production.
      Without TLS_DOMAIN, Thruster enables FORWARD_HEADERS, allowing
      X-Forwarded-For spoofing to bypass all IP-based rate-limit throttles.
      Set TLS_DOMAIN to your public hostname or set BIRD_INSECURE_NO_TLS=1
      to explicitly opt out of this check.
    MSG
  end

  # Boot-time warning: when BIRD_LOOPBACK_SAFELIST is disabled (any value
  # other than the literal "1" after strip), emit a single Rails.logger.warn
  # so the operator notices on the next boot. Disabling the safelist is a
  # deliberate operator action (throttle smoke testing) — use warn, not
  # raise, so the smoke harness can still boot Bird.
  def self.warn_if_loopback_safelist_disabled(env: ENV)
    value = env.fetch("BIRD_LOOPBACK_SAFELIST", "1").to_s.strip
    return if value == "1"

    Rails.logger.warn(
      "[rack-attack] BIRD_LOOPBACK_SAFELIST=#{value.inspect} disables the " \
      "loopback safelist. Loopback (127.0.0.1, ::1) is now subject to all " \
      "throttle rules. This is intended only for ship/scripts/throttle-smoke.sh. " \
      "Unset or set to \"1\" before normal operation."
    )
  end

  # True when req is a POST to one of the AUTH_WRITE_PATHS (trailing slash tolerated).
  def self.auth_write_post?(req)
    req.post? && AUTH_WRITE_PATHS.include?(req.path.chomp("/"))
  end

  # True when req is a POST whose path matches the invite-accept shape:
  # /invites/:tenant_slug/:token/accept exactly.
  def self.invite_accept_post?(req)
    req.post? && INVITE_ACCEPT_PATH.match?(req.path)
  end

  # True when req is a POST whose path matches the signup-redeem shape:
  # /signup/:tenant_slug/:token exactly.
  def self.signup_redeem_post?(req)
    req.post? && SIGNUP_REDEEM_PATH.match?(req.path)
  end

  # Throttle bucket key: prefer REMOTE_ADDR (set by the upstream transport);
  # collapse blank REMOTE_ADDR (Thruster Unix-socket shape) into a single
  # constant bucket so attacker-controlled X-Forwarded-For cannot create a
  # fresh bucket per request and bypass the throttle.
  def self.bucket_ip(req)
    remote = req.env["REMOTE_ADDR"]
    # NOTE: All Thruster Unix-socket requests share this bucket. A single attacker
    # can exhaust the per-rule limit appliance-wide (Phase 0 single-tenant is
    # acceptable; revisit before multi-tenant). The alternative — using XFF as the
    # key — re-opens the spray bypass this sentinel was introduced to close.
    return "unix-socket" if remote.is_a?(String) && remote.empty?
    # REMOTE_ADDR absent (test stubs / non-Thruster transports): defer to
    # req.ip (which still respects trusted_proxies).
    req.ip
  end

  # Extract client_id from a POST /oauth/token request. Checks Authorization:
  # Basic first (RFC 6749 §2.3.1 — the primary credential path in rodauth-oauth),
  # then falls back to the client_id form param. Returns nil if neither is present.
  # Values are normalised (downcase + strip) to prevent trivial bucketing bypasses.
  def self.oauth_client_id(req)
    return nil unless req.post? && req.path.chomp("/").downcase == "/oauth/token"

    cid = nil
    if (auth = req.get_header("HTTP_AUTHORIZATION"))&.match?(/\ABasic /i)
      decoded = begin
        Base64.strict_decode64(auth.sub(/\ABasic\s+/i, ""))
      rescue ArgumentError
        nil # Malformed Basic credentials — fall back to IP-only throttle bucket
      end
      cid = decoded&.split(":", 2)&.first.presence
    end
    cid ||= req.params["client_id"].presence
    cid&.downcase&.strip
  end
end

BirdRackAttack.warn_if_multi_worker
BirdRackAttack.assert_tls_safe!(env: ENV.to_h)
BirdRackAttack.warn_if_loopback_safelist_disabled

# ---------------------------------------------------------------------------
# Safelist
# ---------------------------------------------------------------------------

# Loopback IPs — used by health checks and request specs.
#
# Gated on BIRD_LOOPBACK_SAFELIST (default "1" → safelist ON). Set to "0"
# only when running ship/scripts/throttle-smoke.sh: the harness needs to
# spoof X-Forwarded-For from a loopback peer and observe the throttle
# fire, which the safelist would otherwise short-circuit.
#
# The check reads ENV per-request rather than at boot so specs can flip
# the gate without reloading the initializer (which would re-register
# throttles and clobber the cache store). Any value other than the
# literal "1" (after .to_s.strip) disables the safelist — fail-closed for
# typos. Same parse precedent as warn_if_multi_worker and assert_tls_safe!.
#
# Production note: the appliance runs behind Thruster on a unix socket
# where REMOTE_ADDR is "", which never matched this safelist in the
# first place. This env gate is a no-op in production — it only affects
# direct-Puma topologies (specs, local dev, on-host probes).
Rack::Attack.safelist("allow/loopback") do |req|
  ENV.fetch("BIRD_LOOPBACK_SAFELIST", "1").to_s.strip == "1" &&
    (req.env["REMOTE_ADDR"] == "127.0.0.1" || req.env["REMOTE_ADDR"] == "::1")
end

# ---------------------------------------------------------------------------
# Throttles
# ---------------------------------------------------------------------------

# Covers the five POST auth write routes in the current Rodauth feature set:
#   POST /login, POST /create-account, POST /change-password, POST /remember, POST /close-account
# If GET-based token flows are enabled (reset_password, verify_account, etc.),
# add separate throttle rules for those paths.
Rack::Attack.throttle("auth/ip", limit: 80, period: 60) do |req|
  BirdRackAttack.bucket_ip(req) if BirdRackAttack.auth_write_post?(req)
end

# Per-email throttle on login attempts.
Rack::Attack.throttle("login/email", limit: 20, period: 60) do |req|
  if req.post? && req.path.chomp("/") == "/login"
    # Check Content-Type to route body extraction.
    is_json = req.env["CONTENT_TYPE"].to_s.downcase.include?("application/json")

    begin
      val = if is_json
        # Cap the read so an oversized JSON body cannot exhaust worker memory.
        # If the body is at or over the cap, skip the email-bucket entirely
        # (return nil) — the request still falls through to the auth/ip throttle.
        body = req.env["rack.input"].read(BirdRackAttack::MAX_LOGIN_JSON_BYTES)
        req.env["rack.input"].rewind
        next nil if body.nil? || body.bytesize >= BirdRackAttack::MAX_LOGIN_JSON_BYTES
        parsed = JSON.parse(body) rescue nil
        parsed&.dig("login")
      else
        req.env["rack.input"].rewind
        body = req.env["rack.input"].read(BirdRackAttack::MAX_LOGIN_JSON_BYTES)
        req.env["rack.input"].rewind
        next nil if body.nil? || body.bytesize >= BirdRackAttack::MAX_LOGIN_JSON_BYTES
        Rack::Utils.parse_nested_query(body)&.dig("login")
      end
      # Multi-valued params (login[]=) arrive as an Array — take the first
      # element. Anything that is not a String after that (Integer, Hash,
      # nested Array) is not a valid throttle discriminator: skip the bucket.
      val = val.first if val.is_a?(Array)
      next nil unless val.is_a?(String)
      val.unicode_normalize(:nfc).downcase.strip.presence
    rescue Rack::Utils::ParameterTypeError, Rack::QueryParser::ParamsTooDeepError, ArgumentError, IOError, RangeError, EncodingError
      nil
    end
  end
end

# Throttle requests that present a remember cookie. Brute-forcing remember
# tokens is a credible attack vector — cap exercise of the cookie path.
#
# Use Rack::Utils.parse_cookies_header so we match an exact `_remember`
# cookie name and not a substring like `foo_remember_bar`.
Rack::Attack.throttle("remember/ip", limit: 80, period: 60) do |req|
  cookie_header = req.env["HTTP_COOKIE"]
  next unless cookie_header && !cookie_header.empty?
  cookies = Rack::Utils.parse_cookies_header(cookie_header)
  next unless cookies.key?("_remember")
  next unless BirdRackAttack.auth_write_post?(req)
  BirdRackAttack.bucket_ip(req)
end

# Per-IP throttle on OAuth token requests — defense-in-depth layer that fires
# independently of the per-client_id rule above. Catches credential-stuffing
# attacks that rotate client_ids but originate from a single IP. Higher limit
# (60/60s) than oauth/ip (40/30s) because this window is longer and some
# legitimate automated clients may burst briefly.
# Declared before "oauth/ip" so its counter is incremented before the broader
# short-window rule short-circuits evaluation via any?.
Rack::Attack.throttle("oauth/token/by_ip", limit: 60, period: 60) do |req|
  req.ip if req.post? && req.path.chomp("/").downcase == "/oauth/token"
end

# Client-credential token requests. Each valid token lasts 3600s so legitimate
# MCP clients rarely need more than one per hour. Cap at 40/30s to bound
# parallel brute-force of client_secret without blocking normal use.
Rack::Attack.throttle("oauth/ip", limit: 40, period: 30) do |req|
  BirdRackAttack.bucket_ip(req) if req.post? && req.path.chomp("/") == "/oauth/token"
end

# Per-client_id throttle on OAuth token requests. client_id is extracted from
# HTTP Basic auth (RFC 6749 §2.3.1, the primary rodauth-oauth credential path)
# before falling back to the form param — ensuring both auth paths are covered.
Rack::Attack.throttle("oauth/client_id", limit: 25, period: 60) do |req|
  BirdRackAttack.oauth_client_id(req)
end

# Invite-accept token brute-force protection. POST /invites/:tenant_slug/:token/accept
# is an unauthenticated write path — a single IP can attempt the full token
# namespace without a throttle. Tighter limit than auth/ip (40 vs 80) because
# token brute-force is more targeted than password spraying.
Rack::Attack.throttle("invite_accept/ip", limit: 40, period: 60) do |req|
  BirdRackAttack.bucket_ip(req) if BirdRackAttack.invite_accept_post?(req)
end

# Signup-link redemption brute-force protection. POST /signup/:tenant_slug/:token
# is an unauthenticated write path — a single IP can attempt the full token
# namespace without a throttle. Tighter limit than invite_accept/ip (20 vs 40)
# because signup links are long-lived and the token namespace is guessable from
# a fixed prefix without account context.
Rack::Attack.throttle("signup_redeem/ip", limit: 20, period: 60) do |req|
  BirdRackAttack.bucket_ip(req) if BirdRackAttack.signup_redeem_post?(req)
end

# ---------------------------------------------------------------------------
# Throttled responder
# ---------------------------------------------------------------------------

Rack::Attack.throttled_responder = lambda do |req|
  match_data   = req.env["rack.attack.match_data"] || {}
  period       = match_data[:period] || 60
  now          = Time.now.to_i
  window_start = (now / period) * period
  # Fixed-window bucket: a client throttled at the end of one window can
  # burst again at the start of the next. Intentional — not a sliding window.
  retry_after  = ((window_start + period) - now).clamp(1, period)

  accept     = req.env["HTTP_ACCEPT"].to_s
  wants_json = accept.include?("application/json") && !accept.include?("text/html")
  # /oauth/token is a JSON-only API endpoint per RFC 6749 — always respond with
  # JSON regardless of Accept header (clients may omit it entirely).
  wants_json ||= req.path.chomp("/").downcase == "/oauth/token"

  if wants_json
    [
      429,
      { "Content-Type" => "application/json", "Retry-After" => retry_after.to_s },
      [ '{"error":"rate_limit_exceeded"}' ]
    ]
  else
    target = BirdRackAttack::REDIRECT_TARGETS[req.path]

    [
      429,
      {
        "Content-Type" => "text/html; charset=utf-8",
        "Location"     => target,
        "Retry-After"  => retry_after.to_s
      },
      [ "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>#{BirdRackAttack::THROTTLE_MESSAGE}</body></html>" ]
    ]
  end
end

# ---------------------------------------------------------------------------
# Logging — emit a single line per blocked request so operators can spot
# brute-force patterns in the standard request log.
# ---------------------------------------------------------------------------
ActiveSupport::Notifications.subscribe("rack.attack") do |_name, _start, _finish, _id, payload|
  req = payload[:request]
  next unless req

  match_type = req.env["rack.attack.match_type"]
  next unless match_type == :throttle || match_type == :blocklist

  Rails.logger.warn(
    "[rack-attack] #{match_type} matched=#{req.env['rack.attack.matched']} " \
    "ip=#{req.ip} path=#{req.path.inspect} " \
    "ua=#{req.user_agent.to_s.truncate(120).inspect} " \
    "request_id=#{req.env['action_dispatch.request_id']}"
  )
end
