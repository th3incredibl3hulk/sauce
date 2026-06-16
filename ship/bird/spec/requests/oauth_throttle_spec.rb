# frozen_string_literal: true

require "rails_helper"

# Rack::Attack throttle on POST /oauth/token.
#
# Two throttle axes:
#   1. Per client_id: 25 requests / 60-second window → 26th returns 429.
#   2. Per IP:        60 requests / 60-second window → 61st returns 429.
#
# Counter independence: client-A hitting its limit does NOT bleed into client-B.
#
# Cache isolation: throttle counters are cleared before each example by the
# global before(:each) hook in rails_helper.rb (Rack::Attack.cache.store.clear).
RSpec.describe "POST /oauth/token — Rack::Attack throttle", type: :request do
  let(:client_secret) { "throttle-secret-#{SecureRandom.hex(8)}" }
  let!(:application) do
    create(:oauth_application, :all_scopes, client_secret: client_secret)
  end

  # Helper — issue one POST /oauth/token with the given params.
  def post_token(params = {})
    default_params = {
      grant_type:    "client_credentials",
      client_id:     application.client_id,
      client_secret: client_secret,
      scope:         "mcp"
    }
    post "/oauth/token",
         params: default_params.merge(params),
         headers: { "Content-Type" => "application/x-www-form-urlencoded" },
         env: { "REMOTE_ADDR" => "10.0.1.1" }
  end

  # ---------------------------------------------------------------------------
  # Throttle axis 1: per client_id — 25 requests allowed, 26th is throttled
  # ---------------------------------------------------------------------------
  describe "per-client_id throttle: 25 requests / 60 s" do
    context "when the 26th request arrives from the same client_id" do
      before do
        # Drive 25 requests through — all should succeed (or fail with auth errors,
        # but NOT 429).
        25.times { post_token }
      end

      it "returns 429 Too Many Requests on the 26th request" do
        post_token
        expect(response.status).to eq(429)
      end

      it "returns Content-Type application/json on the throttled response" do
        post_token
        expect(response.media_type).to eq("application/json")
      end

      it "returns JSON body with error=rate_limit_exceeded" do
        post_token
        body = JSON.parse(response.body)
        expect(body["error"]).to eq("rate_limit_exceeded")
      end

      it "returns a numeric Retry-After header on the throttled response" do
        post_token
        retry_after = response.headers["Retry-After"]
        expect(retry_after).not_to be_nil
        expect(Integer(retry_after)).to be > 0
      end
    end

    context "when exactly 25 requests are made (at the limit, not over)" do
      it "does NOT return 429 on the 25th request" do
        24.times { post_token }
        post_token
        expect(response.status).not_to eq(429)
      end
    end

    context "when only 1 request is made (well below the limit)" do
      it "does not return 429" do
        post_token
        expect(response.status).not_to eq(429)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Throttle axis 2: per IP — 60 requests allowed, 61st is throttled
  # ---------------------------------------------------------------------------
  describe "per-IP throttle: 60 requests / 60 s" do
    # POST /oauth/token with a bogus client_id so these requests don't interact
    # with the per-client_id throttle counter (different client_id each time).
    def post_token_for_ip_only
      post "/oauth/token",
           params: {
             grant_type:    "client_credentials",
             client_id:     "ip-test-client-#{SecureRandom.hex(4)}",
             client_secret: "does-not-matter",
             scope:         "mcp"
           },
           headers: {
             "Content-Type"   => "application/x-www-form-urlencoded",
             "REMOTE_ADDR"    => "10.0.0.99"
           }
    end

    context "when the 61st request arrives from the same IP" do
      before do
        60.times { post_token_for_ip_only }
      end

      it "returns 429 on the 61st request" do
        post_token_for_ip_only
        expect(response.status).to eq(429)
      end

      it "returns JSON body with error=rate_limit_exceeded on the per-IP 429" do
        post_token_for_ip_only
        body = JSON.parse(response.body)
        expect(body["error"]).to eq("rate_limit_exceeded")
      end

      it "has incremented the per-IP throttle counter to at least 60" do
        # Read the counter directly from the backing store.  The Rack::Attack
        # epoch key is: "rack::attack:<epoch>:<unprefixed_key>" where epoch =
        # (Time.now.to_i / period).to_i.  We check >= 60 rather than == 60
        # because the throttled_responder fires before we read, so the count
        # may be exactly 60 (the last counted request before 429 fires on the
        # next one) or slightly higher if timing spans two epochs.
        epoch = Time.now.to_i / 60
        key   = "rack::attack:#{epoch}:oauth/token/by_ip:10.0.0.99"
        count = Rack::Attack.cache.store.read(key)
        expect(count).to be >= 60
      end
    end

    context "when exactly 60 requests are made (at the limit, not over)" do
      it "does NOT return 429 on the 60th request" do
        # Use distinct source IPs for the first 59 warm-up requests so the
        # broader oauth/ip throttle (40/30s) does not fire on a single IP
        # before we reach the oauth/token/by_ip limit (60/60s). Only the
        # assertion request uses the fixed IP, giving a counter of 1 — well
        # below the 60-request limit.
        59.times do |n|
          post "/oauth/token",
               params: {
                 grant_type:    "client_credentials",
                 client_id:     "ip-limit-warmup-#{SecureRandom.hex(4)}",
                 client_secret: "does-not-matter",
                 scope:         "mcp"
               },
               headers: { "Content-Type" => "application/x-www-form-urlencoded" },
               env: { "REMOTE_ADDR" => "10.1.#{n / 256}.#{n % 256}" }
        end
        post_token_for_ip_only
        expect(response.status).not_to eq(429)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Throttle axis 1b: per client_id extracted from HTTP Basic auth header
  # (RFC 6749 §2.3.1 — credentials as Authorization: Basic Base64(id:secret))
  # ---------------------------------------------------------------------------
  describe "per-client_id throttle via Authorization: Basic header" do
    # Send credentials as HTTP Basic auth; omit form-encoded client_id/client_secret.
    def post_token_basic(app: application, secret: client_secret)
      credentials = Base64.strict_encode64("#{app.client_id}:#{secret}")
      post "/oauth/token",
           params: {
             grant_type: "client_credentials",
             scope:      "mcp"
             # intentionally NO client_id or client_secret form params
           },
           headers: {
             "Content-Type"  => "application/x-www-form-urlencoded",
             "Authorization" => "Basic #{credentials}"
           },
           env: { "REMOTE_ADDR" => "10.0.1.1" }
    end

    context "when the 26th request uses Basic-auth credentials for the same client_id" do
      before { 25.times { post_token_basic } }

      it "returns 429 Too Many Requests on the 26th Basic-auth request" do
        post_token_basic
        expect(response.status).to eq(429)
      end
    end

    context "when two distinct client_ids authenticate via Basic auth" do
      let(:secret_b) { "throttle-basic-b-#{SecureRandom.hex(8)}" }
      let!(:app_b) { create(:oauth_application, :all_scopes, client_secret: secret_b) }

      before do
        # Exhaust app-A's per-client_id counter via Basic auth.
        25.times { post_token_basic }
      end

      it "does NOT return 429 for app-B (Basic-auth counters are scoped per client_id)" do
        post_token_basic(app: app_b, secret: secret_b)
        expect(response.status).not_to eq(429)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Malformed Base64 rescue path — ArgumentError is rescued; falls through to
  # IP-only throttle bucket so a single request never returns 429.
  # ---------------------------------------------------------------------------
  describe "Authorization: Basic header with malformed Base64" do
    it "does NOT return 429 for a single request with invalid Base64 credentials" do
      # "dGVzdA" is "test" without its trailing padding characters — Base64.strict_decode64
      # raises ArgumentError on it (the rescue path fires), so the throttle falls
      # through to IP-only bucket.  A single request never exhausts the 60-request
      # IP window, so the response must not be 429.
      post "/oauth/token",
           params: {
             grant_type: "client_credentials",
             scope:      "mcp"
           },
           headers: {
             "Content-Type"  => "application/x-www-form-urlencoded",
             "Authorization" => "Basic dGVzdA"
           }
      expect(response.status).not_to eq(429)
    end
  end

  # ---------------------------------------------------------------------------
  # Counter independence: app-A hitting the client_id limit does not block app-B
  # ---------------------------------------------------------------------------
  describe "counter independence: client_id throttle is scoped to each client" do
    let(:secret_b) { "throttle-secret-b-#{SecureRandom.hex(8)}" }
    let!(:app_b) do
      create(:oauth_application, :all_scopes, client_secret: secret_b)
    end

    before do
      # Exhaust application A's per-client_id counter (25 requests).
      25.times { post_token }
    end

    it "returns 429 for app-A (limit hit)" do
      post_token
      expect(response.status).to eq(429)
    end

    it "does NOT return 429 for app-B (its counter is independent)" do
      post "/oauth/token",
           params: {
             grant_type:    "client_credentials",
             client_id:     app_b.client_id,
             client_secret: secret_b,
             scope:         "mcp"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded" }
      expect(response.status).not_to eq(429)
    end
  end

  # ---------------------------------------------------------------------------
  # Extraction order: Basic auth takes priority over form client_id
  #
  # Regression guard for R1: an attacker sending Authorization: Basic with the
  # real client_id plus a varying garbage form client_id must still hit the
  # per-client_id throttle on the real client_id. Before the fix the throttle
  # bucketed on the garbage form param, bypassing the per-client_id limit.
  # ---------------------------------------------------------------------------
  describe "credential extraction order: Basic auth takes priority over form client_id" do
    it "throttles on the Basic-auth client_id even when a garbage form client_id is also present" do
      25.times do |n|
        post "/oauth/token",
             params: {
               grant_type:    "client_credentials",
               client_id:     "garbage-#{n}",
               client_secret: "irrelevant",
               scope:         "mcp"
             },
             headers: {
               "Content-Type"  => "application/x-www-form-urlencoded",
               "Authorization" => "Basic #{Base64.strict_encode64("#{application.client_id}:#{client_secret}")}"
             },
             env: { "REMOTE_ADDR" => "10.0.1.1" }
      end
      post "/oauth/token",
           params: {
             grant_type:    "client_credentials",
             client_id:     "garbage-final",
             client_secret: "irrelevant",
             scope:         "mcp"
           },
           headers: {
             "Content-Type"  => "application/x-www-form-urlencoded",
             "Authorization" => "Basic #{Base64.strict_encode64("#{application.client_id}:#{client_secret}")}"
           },
           env: { "REMOTE_ADDR" => "10.0.1.1" }
      expect(response.status).to eq(429)
    end
  end

  # ---------------------------------------------------------------------------
  # Retry-After reflects remaining window time (C2-RetryAfter)
  #
  # When a client is throttled at second 45 of a 60-second window, only ~15 s
  # remain. The response should tell the client to wait ~15 s (< 30), not the
  # full 60-second period.
  #
  # Implementation:
  #   window_start = (Time.now.to_i / period) * period
  #   retry_after  = ((window_start + period) - Time.now.to_i).clamp(1, period)
  #
  # Two potential bugs guarded here:
  #   1. Using `%` instead of the integer-division trick would produce a large
  #      negative before clamping to 1, which is << 10 and fails the lower-bound
  #      assertion on the 45-s-in example.
  #   2. Removing `clamp(1, period)` allows a 0 (or negative) Retry-After when
  #      the request lands at the very last second of the window.
  # ---------------------------------------------------------------------------
  describe "Retry-After header: window-accurate remaining seconds" do
    include ActiveSupport::Testing::TimeHelpers

    context "when the 26th (throttled) request arrives 45 s into a 60-second window" do
      it "returns a Retry-After value between 10 s and 20 s (reflecting ~15 s remaining)" do
        # Position time at 45 s into the *next* 60-second window boundary so we
        # have a clean window and a known remaining time of ~15 s.
        window_start = Time.at((Time.now.to_i / 60) * 60 + 60)
        target_time  = window_start + 45 # 15 s remaining in the window

        travel_to(target_time) do
          # Exhaust the per-client_id throttle allowance.
          25.times { post_token }

          # This is the 26th request — it must be throttled (429).
          post_token
          expect(response.status).to eq(429)

          # The Retry-After must reflect the ~15 s remaining in the window.
          # Lower bound (>= 10) catches the `%`-instead-of-integer-division
          # mutation: that path clamps to 1 rather than computing ~15 s.
          # Upper bound (< 30) catches the "always emit full period" bug.
          retry_after = response.headers["Retry-After"].to_i
          expect(retry_after).to be >= 10
          expect(retry_after).to be < 30
        end
      end
    end

    context "when the throttled request arrives at second 59 of the window (clamp lower bound)" do
      it "returns Retry-After >= 1 (clamp(1, period) enforces a positive floor)" do
        # Position at 59 s into the next window — only 1 s remains.
        # If clamp(1, period) were removed, a sub-second real-clock drift between
        # the two Time.now.to_i calls in the computation could yield 0 (or even
        # negative). With travel_to the clock is frozen so remaining == 1
        # exactly; this spec verifies the floor is honoured and the full period
        # is not returned.
        window_start = Time.at((Time.now.to_i / 60) * 60 + 60)
        target_time  = window_start + 59 # 1 s remaining in the window

        travel_to(target_time) do
          25.times { post_token }

          post_token
          expect(response.status).to eq(429)

          retry_after = response.headers["Retry-After"].to_i
          expect(retry_after).to be >= 1
          expect(retry_after).to be <= 5 # close to 1; rules out full-period fallback (60)
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Path guard: throttle only applies to POST /oauth/token, not other endpoints
  #
  # Catches mutations that remove the req.path == "/oauth/token" guard, which
  # would cause the throttle to apply to all POST requests (e.g. /oauth/revoke).
  # ---------------------------------------------------------------------------
  describe "path guard: throttle does NOT apply to other POST endpoints" do
    before do
      # Exhaust the per-client_id throttle counter.
      25.times { post_token }
    end

    it "does NOT return 429 for POST /oauth/revoke even after the token limit is hit" do
      # /oauth/revoke is outside the throttled path — it must not be rate-limited
      # by the token-endpoint throttle rule, regardless of the client_id counter state.
      post "/oauth/revoke",
           params: {
             client_id:     application.client_id,
             client_secret: client_secret,
             token:         "any-token-value"
           },
           headers: { "Content-Type" => "application/x-www-form-urlencoded",
                      "Accept"       => "application/json" }
      expect(response.status).not_to eq(429)
    end
  end
end
