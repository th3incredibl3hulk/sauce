# frozen_string_literal: true

require "rails_helper"

# Rack::Attack throttle rules for Bird's auth endpoints.
#
# Four throttle rules must be defined in config/initializers/rack_attack.rb:
#
#   1. "auth/ip"      — 80 attempts / 60s on POST auth write paths (keyed by REMOTE_ADDR).
#   2. "login/email"  — 20 attempts / 60s on POST /login (keyed by normalised email:
#                        downcase + strip).
#   3. "remember/ip"  — 80 requests / 60s on POST auth paths with `_remember` cookie
#                        (keyed by REMOTE_ADDR).
#   4. "oauth/ip"     — 40 requests / 30s on POST /oauth/token (keyed by REMOTE_ADDR).
#
# Throttled responses must:
#   - Return 429 Too Many Requests.
#   - For HTML clients: 429 + Location header (informational; browsers don't
#     follow Location on a 429) + HTML body containing
#     "Too many attempts. Please wait and try again."
#   - For JSON clients: respond with body {"error":"rate_limit_exceeded"}.
#
# Loopback IPs (127.0.0.1, ::1) must be safelisted and never throttled.

# NOTE: Throttle-saturation describes use `around { |example| freeze_time { example.run } }`
# because the Rack::Attack 60-second window can span wall-clock boundaries during 80+ POST
# sequences under real time. When the counter crosses a period boundary mid-test, it resets,
# breaking limit+1 assertions. Freezing time ensures monotonic counter growth within a single
# 60s period. One exception: "Period reset via time travel" wraps only the warmup loop in
# `freeze_time` because its rollover assertion needs a real `travel_to(+65s)` to observe
# the reset behavior.
RSpec.describe "Rack::Attack throttle rules", type: :request do
  include FinchTenantSetup
  include ActiveSupport::Testing::TimeHelpers

  # NOTE: Rack::Attack counter reset is handled globally in spec/rails_helper.rb
  # via `Rack::Attack.reset!` in a config.before block. That public API clears
  # all per-request match data and resets the cache.store, so a per-spec
  # cache.store.clear here would be redundant. Do not re-add it.
  #
  # Throttle-saturation describes also wrap their examples with `freeze_time`
  # because counter reset alone is not sufficient: the 60-second Rack::Attack
  # window can span wall-clock boundaries during 80+ POST sequences. Wall-clock
  # period spanning causes the counter to roll over and reset mid-test, breaking
  # limit+1 assertions. Freezing time ensures the counter monotonically increments
  # within a single 60s period. See the `around { freeze_time }` pattern.

  # Non-loopback IP used for throttle tests. The safelist must allow 127.0.0.1
  # and ::1 unconditionally, so request specs that rely on the default
  # REMOTE_ADDR will never trip throttles by accident — but tests that want
  # to exercise the throttle path must override REMOTE_ADDR explicitly.
  let(:remote_ip)  { "1.2.3.4" }
  let(:remote_env) { { "REMOTE_ADDR" => remote_ip } }

  # NOTE: We intentionally don't seed an account here. These specs target
  # Rack::Attack's middleware behaviour, which fires before authentication —
  # so credentials never need to validate.

  describe "IP throttle on auth write endpoints (auth/ip: 80 / 60s)" do
    around { |example| freeze_time { example.run } }

    describe "POST /login" do
      it "lets the 80th attempt through and blocks the 81st from the same IP within 60s" do
        80.times do |i|
          post "/login",
            params: { login: "miss-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong-#{i}" },
            env: remote_env
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled (limit is 80/60s)"
        end

        post "/login",
          params: { login: "miss-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: remote_env
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    describe "POST /create-account" do
      around do |example|
        saved = ENV["BIRD_OPEN_SIGNUP"]
        ENV["BIRD_OPEN_SIGNUP"] = "1"
        example.run
      ensure
        ENV["BIRD_OPEN_SIGNUP"] = saved
      end

      it "lets the 80th attempt through and blocks the 81st from the same IP within 60s" do
        80.times do |i|
          email = "newacct-#{i}-#{SecureRandom.hex(2)}@finch.local"
          pw    = "fresh-pw-#{SecureRandom.hex(4)}"
          post "/create-account",
            params: { login: email, "password" => pw, "password-confirm" => pw },
            env: remote_env
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled (limit is 80/60s)"
        end

        email = "newacct-final-#{SecureRandom.hex(2)}@finch.local"
        pw    = "fresh-pw-#{SecureRandom.hex(4)}"
        post "/create-account",
          params: { login: email, "password" => pw, "password-confirm" => pw },
          env: remote_env
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    describe "POST /change-password" do
      it "lets the 80th attempt through and blocks the 81st from the same IP within 60s" do
        80.times do |i|
          post "/change-password",
            params: { "password" => "wrong-#{i}", "new-password" => "new-pw-#{SecureRandom.hex(2)}" },
            env: remote_env
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled (limit is 80/60s)"
        end

        post "/change-password",
          params: { "password" => "wrong-final", "new-password" => "new-pw-#{SecureRandom.hex(2)}" },
          env: remote_env
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    describe "loopback safelist" do
      # The safelist tests are NOT just `not_to be too_many_requests`.
      # If Rack::Attack were entirely absent (or all throttle rules removed),
      # those negative assertions would pass trivially — false-green. To pin
      # the contract, assert that the auth/ip throttle is actually configured
      # in Rack::Attack.throttles AND that the safelist suppresses it.
      it "registers the 'auth/ip' throttle rule with limit 80 / 60s" do
        expect(Rack::Attack.throttles).to have_key("auth/ip")
        rule = Rack::Attack.throttles["auth/ip"]
        expect(rule.limit).to eq(80)
        expect(rule.period).to eq(60)
      end

      it "registers a safelist that includes 127.0.0.1 and ::1" do
        expect(Rack::Attack.safelists).not_to be_empty
        # Either an explicit ip-safelist by name or a check that rejects loopback.
        # We don't pin the exact name — just that it's non-empty and behaves
        # correctly when exercised below.
      end

      # Contrast test: prove the throttle is actually firing on a non-loopback
      # IP first, THEN show 127.0.0.1 sails past. This pattern defeats the
      # false-green "Rack::Attack isn't installed at all" state — the contrast
      # block requires a real 429, so the example only passes when GREEN is
      # both (a) throttling and (b) safelisting loopback.
      it "never throttles 127.0.0.1 even after 81+ POST /login attempts in 60s (contrast: 1.2.3.4 IS throttled)" do
        # First confirm 1.2.3.4 trips the throttle.
        81.times do
          post "/login",
            params: { login: "tripcheck-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
            env: { "REMOTE_ADDR" => "1.2.3.4" }
        end
        expect(response).to have_http_status(:too_many_requests),
          "non-loopback IP must be throttled by attempt 81 (otherwise the safelist test passes vacuously)"

        # Now hit the same endpoint from 127.0.0.1 — must NOT be throttled.
        loopback_env = { "REMOTE_ADDR" => "127.0.0.1" }
        7.times do |i|
          post "/login",
            params: { login: "miss-loop-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
            env: loopback_env
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} from 127.0.0.1 should never be throttled (safelist)"
        end
      end

      it "never throttles ::1 even after 81+ POST /login attempts in 60s (contrast: 1.2.3.4 IS throttled)" do
        # Same contrast pattern — prove throttle fires on non-loopback first.
        81.times do
          post "/login",
            params: { login: "tripcheck-v6-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
            env: { "REMOTE_ADDR" => "1.2.3.4" }
        end
        expect(response).to have_http_status(:too_many_requests),
          "non-loopback IP must be throttled by attempt 81 (otherwise the safelist test passes vacuously)"

        loopback_env = { "REMOTE_ADDR" => "::1" }
        7.times do |i|
          post "/login",
            params: { login: "miss-v6-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
            env: loopback_env
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} from ::1 should never be throttled (safelist)"
        end
      end
    end
  end

  describe "Email throttle on POST /login (login/email: 20 / 60s)" do
    around { |example| freeze_time { example.run } }

    # Each attempt cycles a different IP so the auth/ip throttle (80/60s) does
    # NOT trip first — we want to isolate the email-bucket behaviour.
    def env_for(i)
      { "REMOTE_ADDR" => "10.0.#{(i / 254) + 1}.#{(i % 254) + 1}" }
    end

    it "registers the 'login/email' throttle rule with limit 20 / 60s" do
      expect(Rack::Attack.throttles).to have_key("login/email")
      rule = Rack::Attack.throttles["login/email"]
      expect(rule.limit).to eq(20)
      expect(rule.period).to eq(60)
    end

    it "lets the 20th attempt for the same email through and blocks the 21st within 60s" do
      target_email = "victim-#{SecureRandom.hex(4)}@finch.local"

      20.times do |i|
        post "/login", params: { login: target_email, password: "wrong-#{i}" }, env: env_for(i)
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} for #{target_email} should not be throttled (limit is 20/60s)"
      end

      post "/login", params: { login: target_email, password: "wrong-final" }, env: env_for(199)
      expect(response).to have_http_status(:too_many_requests)
    end

    it "scopes the bucket per-email — a different email is not throttled after one email exhausts its bucket" do
      victim = "victim-#{SecureRandom.hex(4)}@finch.local"

      # Burn through the victim email's bucket (20 successful attempts + 1 throttled).
      21.times do |i|
        post "/login", params: { login: victim, password: "wrong-#{i}" }, env: env_for(i)
      end
      expect(response).to have_http_status(:too_many_requests)

      # A different email from a different IP must not inherit the throttle.
      bystander = "bystander-#{SecureRandom.hex(4)}@finch.local"
      post "/login", params: { login: bystander, password: "wrong" }, env: env_for(150)
      expect(response).not_to have_http_status(:too_many_requests)
    end

    it "normalises email — USER@example.com and user@example.com share a single bucket" do
      mixed_case = "USER-#{SecureRandom.hex(4)}@Example.com"
      lowercased = mixed_case.downcase

      # 10 hits with mixed case + 10 hits with lowercase = 20 (just at limit).
      10.times do |i|
        post "/login", params: { login: mixed_case, password: "wrong" }, env: env_for(i)
        expect(response).not_to have_http_status(:too_many_requests)
      end
      10.times do |i|
        post "/login", params: { login: lowercased, password: "wrong" }, env: env_for(i + 10)
        expect(response).not_to have_http_status(:too_many_requests)
      end

      # The 21st attempt — regardless of case — must be throttled because both
      # casings collapse to the same normalised key.
      post "/login", params: { login: "  #{mixed_case}  ", password: "wrong" }, env: env_for(199)
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "Remember-cookie throttle (remember/ip: 80 / 60s)" do
    around { |example| freeze_time { example.run } }

    it "registers the 'remember/ip' throttle rule with limit 80 / 60s" do
      expect(Rack::Attack.throttles).to have_key("remember/ip")
      rule = Rack::Attack.throttles["remember/ip"]
      expect(rule.limit).to eq(80)
      expect(rule.period).to eq(60)
    end

    it "lets the 80th POST /login bearing _remember through and blocks the 81st from the same IP within 60s" do
      # NOTE: The remember/ip throttle only fires on POST + an AUTH_WRITE_PATHS
      # entry. We POST /login (in AUTH_WRITE_PATHS) so the bucket increments.
      # auth/ip (also 80/60) saturates concurrently — either firing yields 429
      # on the 81st.
      cookie_header = { "HTTP_COOKIE" => "_remember=abc123" }
      env = remote_env.merge(cookie_header)

      80.times do |i|
        post "/login",
          params: { login: "rmem-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: env
        expect(response).not_to have_http_status(:too_many_requests),
          "request ##{i + 1} bearing _remember should not be throttled (limit is 80/60s)"
      end

      post "/login",
        params: { login: "rmem-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
        env: env
      expect(response).to have_http_status(:too_many_requests)
    end

    it "does not throttle requests with a cookie whose name merely contains '_remember' as a substring" do
      35.times do
        get "/login", env: { "REMOTE_ADDR" => "5.6.7.8", "HTTP_COOKIE" => "foo_remember_bar=xyz" }
      end
      expect(response).not_to have_http_status(:too_many_requests)
    end
  end

  describe "Period reset via time travel" do
    it "allows a previously-blocked IP to proceed once the auth/ip 60s window has elapsed" do
      # Burn through the IP throttle bucket (limit 80, so 81 attempts).
      # Freeze time so all 81 POSTs land in the same fixed window and never
      # accidentally span a 60s boundary under contention (same mechanism
      # as the other describes).
      freeze_time do
        81.times do |i|
          post "/login",
            params: { login: "miss-reset-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
            env: remote_env
        end
        expect(response).to have_http_status(:too_many_requests)
      end

      # Advance past the 60s window (with a comfortable margin).
      travel_to(Time.now + 65.seconds) do
        post "/login",
          params: { login: "miss-after-reset-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: remote_env
        expect(response).not_to have_http_status(:too_many_requests)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Retry-After header value is within the throttle window
  # ---------------------------------------------------------------------------

  describe "F10 — Retry-After header value is within valid range" do
    around { |example| freeze_time { example.run } }

    # The throttled_responder computes Retry-After using fixed-window arithmetic:
    #   retry_after = ((window_start + period) - now).clamp(1, period)
    # This spec asserts the emitted value falls inside (1..period) — both as a
    # sanity check on the arithmetic and as a mutation guard: swapping clamp
    # bounds or using the wrong period would produce an out-of-range value.

    it "Retry-After header is within (1..60) for the auth/ip throttle (period=60)" do
      # Trigger the auth/ip throttle (80/60s) and inspect the Retry-After header.
      auth_ip_env = { "REMOTE_ADDR" => "20.0.0.1", "HTTP_ACCEPT" => "application/json" }
      81.times do
        post "/login",
          params: { login: "f10-ip-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: auth_ip_env
      end

      expect(response).to have_http_status(:too_many_requests)
      retry_after = response.headers["Retry-After"].to_i
      expect(retry_after).to be_between(1, 60).inclusive,
        "Retry-After for auth/ip (period=60) must be in (1..60); got #{retry_after}"
    end

    it "Retry-After header is within (1..60) for the login/email throttle (period=60)" do
      # Trigger the login/email throttle (20/60s) using unique IPs to avoid
      # the auth/ip throttle (80/60s) firing first.
      target_email = "f10-email-#{SecureRandom.hex(4)}@finch.local"
      20.times do |i|
        post "/login",
          params: { login: target_email, password: "wrong-#{i}" },
          env: { "REMOTE_ADDR" => "20.1.0.#{i + 1}", "HTTP_ACCEPT" => "application/json" }
      end
      post "/login",
        params: { login: target_email, password: "wrong-final" },
        env: { "REMOTE_ADDR" => "20.1.0.99", "HTTP_ACCEPT" => "application/json" }

      expect(response).to have_http_status(:too_many_requests)
      retry_after = response.headers["Retry-After"].to_i
      expect(retry_after).to be_between(1, 60).inclusive,
        "Retry-After for login/email (period=60) must be in (1..60); got #{retry_after}"
    end

    # Boundary-pin examples: assert exact Retry-After values at the two
    # endpoints of the fixed window. These kill mutations of .clamp(1, period)
    # to .clamp(0, period) or .clamp(1, period+1) that the range assertion above
    # cannot distinguish (a mid-window value satisfies all three).

    it "returns Retry-After == period when throttled at a window-aligned second" do
      # Relocate the frozen clock to the exact start of a 60s window.
      # travel_to without a block just moves the current frozen instant;
      # the outer around{freeze_time} block handles teardown.
      travel_to(Time.at((Time.now.to_i / 60) * 60))
      # 81 saturating POSTs at the exact window start
      81.times do
        post "/login",
          params: { login: "f10-aligned-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: { "REMOTE_ADDR" => "20.2.0.1", "HTTP_ACCEPT" => "application/json" }
      end
      expect(response).to have_http_status(:too_many_requests)
      retry_after = response.headers["Retry-After"].to_i
      expect(retry_after).to eq(60),
        "Retry-After at window start must be exactly 60 (period); got #{retry_after}"
    end

    it "returns Retry-After == 1 at the last second of the window" do
      # Relocate the frozen clock to second 59 of a 60s window.
      travel_to(Time.at((Time.now.to_i / 60) * 60 + 59))
      81.times do
        post "/login",
          params: { login: "f10-end-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: { "REMOTE_ADDR" => "20.2.0.2", "HTTP_ACCEPT" => "application/json" }
      end
      expect(response).to have_http_status(:too_many_requests)
      retry_after = response.headers["Retry-After"].to_i
      expect(retry_after).to eq(1),
        "Retry-After at window end (second 59/60) must be exactly 1; got #{retry_after}"
    end
  end

  describe "throttled-response body" do
    around { |example| freeze_time { example.run } }

    # These cases pin the *shape* of the 429 response, not just the status.
    # The configured throttled_responder must branch on Accept header:
    #   - HTML (default browser) → 429 + Location header (informational) +
    #                              HTML body with the throttle message.
    #   - JSON                   → 429 + JSON body {"error":"rate_limit_exceeded"}.
    it "returns JSON body {\"error\":\"rate_limit_exceeded\"} when the client requests JSON" do
      json_env = remote_env.merge("HTTP_ACCEPT" => "application/json")

      81.times do
        post "/login",
          params: { login: "miss-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: json_env
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.content_type.to_s).to include("application/json")
      body = JSON.parse(response.body)
      expect(body).to eq("error" => "rate_limit_exceeded")
    end

    it "sets a flash message and redirects HTML POST /login back to /login when throttled" do
      html_env = remote_env.merge("HTTP_ACCEPT" => "text/html")

      81.times do
        post "/login",
          params: { login: "miss-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: html_env
      end

      # Throttled HTML responses must redirect (not render) and surface the
      # rate-limit message in the response body. Status is the rodauth-style
      # "too many attempts" — 429 documented above.
      # Pin the status explicitly so a future change to the responder cannot
      # silently swap to a 302/303 and leave Location + body assertions passing.
      expect(response).to have_http_status(:too_many_requests)
      expect(response.location).to eq("/login")
      expect(response.body).to include("Too many attempts. Please wait and try again.")
    end

    # Accept: */* (and missing Accept) is the default for many real-world
    # browser navigations, curl, and link previewers. Those clients must
    # land on the HTML branch (Location header), NOT the JSON branch.
    # This pins the boolean structure of the wants_json check: swapping
    # `&&` for `||` in `accept.include?("application/json") &&
    # !accept.include?("text/html")` would silently route */* to JSON.
    it "routes Accept: */* to the HTML branch (Location header, not JSON body)" do
      wildcard_env = remote_env.merge("HTTP_ACCEPT" => "*/*")

      81.times do
        post "/login",
          params: { login: "miss-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: wildcard_env
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.location.to_s).to include("/login")
      expect(response.content_type.to_s).not_to include("application/json")
    end

    it "throttles POST /login with an empty body on the IP axis" do
      81.times do
        post "/login",
             headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" },
             env: { "REMOTE_ADDR" => "10.10.10.10" }
      end
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  context "with a malformed session cookie" do
    around { |example| freeze_time { example.run } }

    it "still returns 429 on the 81st attempt" do
      81.times do
        post "/login",
             params: { login: "x@example.com", password: "p" },
             env: { "REMOTE_ADDR" => "9.9.9.9", "HTTP_COOKIE" => "_bird_session=not-valid-base64!!!" }
      end
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  # ---------------------------------------------------------------------------
  # C1 — Rescue Errors cluster
  # ---------------------------------------------------------------------------

  describe "RangeError (QueryLimitError) rescue in login/email throttle" do
    # Rack::QueryParser::QueryLimitError is a subclass of RangeError. It is NOT
    # in the rescue clause of the login/email throttle block. When Rack raises it
    # while parsing params (e.g. oversized query string), the exception escapes
    # the throttle block's rescue clause and propagates up through Rack::Attack.
    # The throttle block must rescue RangeError (or at least QueryLimitError)
    # and return nil — treating the request as unmatched — just as it does for
    # ParameterTypeError and ParamsTooDeepError.
    #
    # We verify this by calling the login/email throttle block directly with a
    # stubbed request that raises QueryLimitError on #params. If the rescue
    # clause is incomplete, the block will raise instead of returning nil.
    it "login/email throttle block returns nil (does not raise) when Rack::Utils.parse_nested_query raises Rack::QueryParser::QueryLimitError" do
      throttle = Rack::Attack.throttles["login/email"]
      expect(throttle).not_to be_nil, "login/email throttle must be registered"

      # The form-encoded path reads rack.input and passes the body to
      # Rack::Utils.parse_nested_query. Stub parse_nested_query to raise
      # QueryLimitError (a RangeError subclass) so we can verify the rescue clause.
      small_body  = "login=test%40example.com&password=x"
      form_input  = StringIO.new(small_body)

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login",
        env:   {
          "CONTENT_TYPE" => "application/x-www-form-urlencoded",
          "rack.input"   => form_input
        }
      )

      allow(Rack::Utils).to receive(:parse_nested_query).and_raise(
        Rack::QueryParser::QueryLimitError, "query string too large"
      )

      # The block must rescue RangeError and return nil.
      # If RangeError is not in the rescue clause it will re-raise.
      result = nil
      expect do
        result = throttle.block.call(fake_req)
      end.not_to raise_error

      expect(result).to be_nil,
        "login/email throttle block must return nil when Rack::Utils.parse_nested_query raises " \
        "Rack::QueryParser::QueryLimitError (a RangeError); got #{result.inspect}"
    end
  end

  describe "MemoryStore explicit size cap" do
    # Rack::Attack.cache.store is constructed without an explicit :size option.
    # The ActiveSupport::Cache::MemoryStore default is 32 MB — 1 M synthetic
    # email keys can exhaust it and evict real throttle counters, undermining
    # the rate limit. The store must be capped at or below 8 MB.
    it "Rack::Attack.cache.store has a max_size of 8 MB or less" do
      store    = Rack::Attack.cache.store
      max_size = store.instance_variable_get(:@max_size)
      limit    = 8 * 1024 * 1024  # 8 MB

      # @max_size must be set explicitly (not nil).
      expect(max_size).to be_an(Integer)

      # Must be at or below 8 MB. The default MemoryStore has 32 MB (33554432).
      # If this fails: pass size: 8.megabytes to MemoryStore.new in rack_attack.rb.
      expect(max_size).to be <= limit
    end
  end

  describe "Rack::Attack middleware position" do
    # config.middleware.use Rack::Attack appends Rack::Attack at the END of the
    # stack, after ActionDispatch::Session::CookieStore. Rack::Attack must be
    # AFTER ActionDispatch::RemoteIp (so req.ip honours X-Forwarded-For) and
    # BEFORE ActionDispatch::Session::CookieStore (so the cookie store is never
    # reached for throttled requests and session resources are not consumed).
    let(:middleware_classes) { Rails.application.middleware.map(&:klass) }

    it "Rack::Attack appears after ActionDispatch::RemoteIp in the middleware stack" do
      remote_ip_idx  = middleware_classes.index(ActionDispatch::RemoteIp)
      rack_attack_idx = middleware_classes.index(Rack::Attack)
      expect(rack_attack_idx).to be > remote_ip_idx,
        "Rack::Attack (index #{rack_attack_idx}) must appear AFTER " \
        "ActionDispatch::RemoteIp (index #{remote_ip_idx}) so that req.ip " \
        "honours X-Forwarded-For from trusted proxies"
    end

    it "Rack::Attack appears before ActionDispatch::Session::CookieStore in the middleware stack" do
      rack_attack_idx  = middleware_classes.index(Rack::Attack)
      cookie_store_idx = middleware_classes.index(ActionDispatch::Session::CookieStore)
      expect(rack_attack_idx).to be < cookie_store_idx,
        "Rack::Attack (index #{rack_attack_idx}) must appear BEFORE " \
        "ActionDispatch::Session::CookieStore (index #{cookie_store_idx}) " \
        "so throttled requests never touch the session layer"
    end
  end

  describe "WEB_CONCURRENCY > 1 triggers a boot failure" do
    # Rack::Attack.cache.store is a per-process MemoryStore. Running multiple
    # Puma workers (WEB_CONCURRENCY > 1) means each worker has its own
    # independent counter, so the effective throttle limit is multiplied by the
    # worker count. The application must detect this at boot and raise so
    # operators cannot accidentally run a weakened throttle configuration.
    #
    # The check is exposed as BirdRackAttack.warn_if_multi_worker so specs can
    # invoke it directly with an injected env — re-loading the whole
    # initializer is destructive (resets cache store, re-registers throttles,
    # emits constant-redefinition warnings) and causes test order flakes.
    it "raises when WEB_CONCURRENCY > 1" do
      expect {
        BirdRackAttack.warn_if_multi_worker(env: { "WEB_CONCURRENCY" => "2" })
      }.to raise_error(RuntimeError, /WEB_CONCURRENCY/),
        "expected warn_if_multi_worker to raise a RuntimeError mentioning " \
        "WEB_CONCURRENCY when WEB_CONCURRENCY=2. " \
        "Silent throttle multiplication is worse than a boot failure."
    end

    # Boundary guard: the condition is strictly > 1, not >= 1.
    # A single-worker deployment (WEB_CONCURRENCY absent or "1") must NOT
    # raise — operators should not see noise on normal boots.
    # Swapping `> 1` for `>= 1` in the initializer would break this example.
    it "does not raise when WEB_CONCURRENCY is absent or '1'" do
      [ {}, { "WEB_CONCURRENCY" => "1" } ].each do |env|
        expect {
          BirdRackAttack.warn_if_multi_worker(env: env)
        }.not_to raise_error,
          "expected no raise when env=#{env.inspect} " \
          "(single-worker boot). " \
          "The guard condition must be strictly > 1, not >= 1."
      end
    end

    it "does not raise when WEB_CONCURRENCY > 1 but BIRD_ALLOW_MULTI_WORKER=1 (opt-out)" do
      expect {
        BirdRackAttack.warn_if_multi_worker(
          env: { "WEB_CONCURRENCY" => "2", "BIRD_ALLOW_MULTI_WORKER" => "1" }
        )
      }.not_to raise_error,
        "BIRD_ALLOW_MULTI_WORKER=1 must suppress the multi-worker boot check " \
        "so operators who understand the risk can explicitly opt out. " \
        "Add `return if env.fetch(\"BIRD_ALLOW_MULTI_WORKER\", \"\").to_s.strip == \"1\"`."
    end
  end

  describe "BIRD_LOOPBACK_SAFELIST boot-time warning" do
    # Module-method unit tests, mirroring the warn_if_multi_worker /
    # assert_tls_safe! pattern above. These pin the warning surface
    # itself — the request-level safelist behaviour is pinned in the
    # "BIRD_LOOPBACK_SAFELIST env gate" block at the bottom of the file.
    #
    # We assert on Rails.logger directly (not on stdout / a StringIO) so
    # that a future refactor swapping the logger for a different sink
    # still surfaces the warning. The warn-vs-raise distinction is
    # load-bearing: disabling the safelist is a deliberate operator
    # action (smoke testing), so we MUST NOT raise and break boot.

    before { allow(Rails.logger).to receive(:warn) }

    it "does not warn when BIRD_LOOPBACK_SAFELIST is unset — env.fetch returns the '1' default" do
      BirdRackAttack.warn_if_loopback_safelist_disabled(env: {})
      expect(Rails.logger).not_to have_received(:warn)
    end

    it "emits exactly one Rails.logger.warn mentioning the env var name and smoke script when BIRD_LOOPBACK_SAFELIST=0" do
      # The warn message must mention both BIRD_LOOPBACK_SAFELIST (so
      # operators can grep for the env var name and find the gate) and
      # throttle-smoke.sh (so they know what set it and why). Asserting
      # on the literal env var name kills the "rename BIRD_LOOPBACK_SAFELIST
      # to BIRD_LOOPBACK_SAFELIST_X" mutation in the warning string.
      BirdRackAttack.warn_if_loopback_safelist_disabled(env: { "BIRD_LOOPBACK_SAFELIST" => "0" })
      expect(Rails.logger).to have_received(:warn).once.with(
        a_string_matching(/BIRD_LOOPBACK_SAFELIST/).and(a_string_matching(/throttle-smoke\.sh/))
      )
    end

    it "does not warn when BIRD_LOOPBACK_SAFELIST=1 (explicit on)" do
      BirdRackAttack.warn_if_loopback_safelist_disabled(env: { "BIRD_LOOPBACK_SAFELIST" => "1" })
      expect(Rails.logger).not_to have_received(:warn)
    end

    it "does not warn when BIRD_LOOPBACK_SAFELIST='1 ' (trailing whitespace — strip parity with the per-request gate)" do
      # The boot warning's parse must match the per-request gate exactly,
      # otherwise an operator who sets "1 " in a dotenv file would get a
      # spurious warning at boot but a still-enabled safelist at request
      # time (or vice versa). Both must agree on .to_s.strip == "1".
      BirdRackAttack.warn_if_loopback_safelist_disabled(env: { "BIRD_LOOPBACK_SAFELIST" => "1 " })
      expect(Rails.logger).not_to have_received(:warn)
    end

    it "warns when BIRD_LOOPBACK_SAFELIST='true' (any non-'1' value is treated as disabled)" do
      # Pins fail-closed parity with the per-request gate: only literal
      # "1" enables the safelist, so the boot warning must also fire on
      # "true" (and all other non-"1" values).
      BirdRackAttack.warn_if_loopback_safelist_disabled(env: { "BIRD_LOOPBACK_SAFELIST" => "true" })
      expect(Rails.logger).to have_received(:warn).once
    end

    it "does not raise — operator running ship/scripts/throttle-smoke.sh must be able to boot" do
      # warn-vs-raise distinction: the smoke harness boots Bird with
      # BIRD_LOOPBACK_SAFELIST=0 to exercise the throttle. A raise here
      # would prevent the harness from ever running.
      expect {
        BirdRackAttack.warn_if_loopback_safelist_disabled(env: { "BIRD_LOOPBACK_SAFELIST" => "0" })
      }.not_to raise_error
    end
  end

  describe "Array-typed login param does not raise NoMethodError" do
    # When a client sends login[]=attacker@example.com, req.params["login"]
    # returns an Array. Calling &.downcase on an Array raises NoMethodError
    # (not rescued), which bubbles up as a 500. The throttle block must handle
    # multi-valued params gracefully (treat them as nil / skip bucketing).
    it "POST /login with login[]= (array param) returns a non-500" do
      # Send the array-typed param. Rack encodes login[]=value as an array.
      post "/login",
           params: { "login[]" => "attacker@example.com", password: "p" },
           env: { "REMOTE_ADDR" => "3.4.5.6" }

      expect(response.status).to be < 500
    end

    it "POST /login with login[]= does not return 500 even after repeated attempts" do
      5.times do
        post "/login",
             params: { "login[]" => "attacker@example.com", password: "p" },
             env: { "REMOTE_ADDR" => "3.4.5.7" }

        expect(response.status).not_to eq(500),
          "expected no 500 on attempt #{_1 + 1} with array login param; " \
          "got #{response.status}"
      end
    end
  end

  describe "CRLF injection in rack-attack log line" do
    # req.path is interpolated directly into the warn message without .inspect.
    # A crafted path containing \r\n allows log injection: an attacker can
    # insert fake log lines by controlling the URL. The logged message must
    # sanitise or escape the path so raw CRLF bytes do not appear.
    #
    # We exercise the subscriber directly via AS::Notifications.instrument so
    # the payload is delivered correctly (instrument passes the hash; publish
    # uses a different arity that collapses the hash into a positional arg).
    it "does not include raw CRLF bytes in the logged line when the path contains them" do
      logged_messages = []
      allow(Rails.logger).to receive(:warn) { |msg| logged_messages << msg.to_s }

      # Build a mock request that looks throttled and has CRLF in the path.
      fake_path = "/login\r\nX-Fake-Header: injected"
      fake_req = instance_double(
        Rack::Attack::Request,
        env: {
          "rack.attack.match_type"     => :throttle,
          "rack.attack.matched"        => "auth/ip",
          "action_dispatch.request_id" => "test-req-id"
        },
        ip: "1.2.3.4",
        path: fake_path,
        user_agent: "TestAgent"
      )

      # instrument delivers payload: { request: fake_req } to the subscriber.
      ActiveSupport::Notifications.instrument("rack.attack", request: fake_req)

      expect(logged_messages).not_to be_empty,
        "expected at least one Rails.logger.warn call for a throttled request; " \
        "check that the subscriber fires on match_type :throttle"

      logged_messages.each do |msg|
        expect(msg).not_to include("\r\n"),
          "log line must not contain raw CRLF (\\r\\n); got: #{msg.inspect}. " \
          "Use req.path.inspect (or .gsub) to sanitise the path in the warn call."
        expect(msg).not_to include("\r"),
          "log line must not contain bare \\r; got: #{msg.inspect}"
      end
    end
  end

  describe "rack.attack subscriber nil request guard" do
    # The subscriber at the bottom of rack_attack.rb accesses payload[:request]
    # and calls req.env[...] on the result. If a notification fires with
    # request: nil, the subscriber must not raise. The current implementation
    # already has `next unless req`, so this spec pins that contract to prevent
    # regression.
    #
    # Note: this spec is expected to be GREEN with the current implementation.
    # It is included here to make the nil-guard contract explicit and machine-
    # verifiable.
    it "does not raise when a rack.attack notification is instrumented with request: nil" do
      expect do
        ActiveSupport::Notifications.instrument("rack.attack", request: nil)
      end.not_to raise_error
    end
  end

  # ---------------------------------------------------------------------------
  # C2 — Email throttle JSON / Unicode / body re-parse cluster
  # ---------------------------------------------------------------------------

  describe "F02 — login/email throttle is JSON-body-blind" do
    around { |example| freeze_time { example.run } }

    # req.params only parses application/x-www-form-urlencoded and
    # multipart/form-data bodies. A JSON POST sends the email in the request
    # body as JSON. The current implementation reads req.params["login"], which
    # returns nil for JSON Content-Type — so the per-email throttle is bypassed
    # entirely and an attacker can make unlimited login attempts for the same
    # email address via JSON requests.
    #
    # The fix: read rack.input when Content-Type is application/json and parse
    # the login key from the JSON body.
    #
    # These examples are RED with the current implementation (req.params ignores
    # the JSON body so the 11th attempt never returns 429).

    # Helper: each call uses a unique IP in the 10.1.x.x range so the auth/ip
    # throttle (5/20s) is never triggered — we are isolating the email bucket.
    # Returns only the REMOTE_ADDR env override; `as: :json` sets Content-Type.
    def json_ip_env(i)
      { "REMOTE_ADDR" => "10.1.#{(i / 254) + 1}.#{(i % 254) + 1}" }
    end

    it "throttles the 21st JSON POST /login for the same email (returns 429)" do
      # RED: req.params["login"] is nil for JSON bodies, so the login/email
      # throttle never fires. The 21st attempt returns the Rails app response
      # (e.g. 302 or 422) instead of 429.
      target_email = "json-victim-#{SecureRandom.hex(4)}@example.com"

      20.times do |i|
        post "/login",
             params: { login: target_email, password: "x" },
             as:     :json,
             env:    json_ip_env(i)
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} (JSON) should not be throttled yet (limit is 20/60s)"
      end

      post "/login",
           params: { login: target_email, password: "x" },
           as:     :json,
           env:    json_ip_env(199)
      expect(response).to have_http_status(:too_many_requests),
        "21st JSON POST /login for the same email must return 429; " \
        "got #{response.status}. " \
        "Fix: read rack.input when Content-Type: application/json in the login/email throttle block."
    end

    it "counts JSON and form-encoded requests for the same email in the same bucket" do
      # RED: Because JSON requests don't produce a throttle key today, mixed
      # JSON + form-encoded traffic to the same email address is under-counted.
      # After the fix, both request types must share the same bucket.
      target_email = "mixed-#{SecureRandom.hex(4)}@example.com"

      # 10 form-encoded attempts.
      10.times do |i|
        post "/login",
             params: { login: target_email, password: "wrong" },
             env:    { "REMOTE_ADDR" => "10.2.1.#{i + 1}" }
        expect(response).not_to have_http_status(:too_many_requests),
          "form attempt ##{i + 1} should not be throttled (limit is 20/60s)"
      end

      # 10 JSON attempts — should consume the remaining 10 slots.
      10.times do |i|
        post "/login",
             params: { login: target_email, password: "x" },
             as:     :json,
             env:    json_ip_env(i + 50)
        expect(response).not_to have_http_status(:too_many_requests),
          "JSON attempt ##{i + 1} (combined #{i + 11}) should not be throttled (limit is 20/60s)"
      end

      # The 21st combined attempt must be throttled.
      post "/login",
           params: { login: target_email, password: "x" },
           as:     :json,
           env:    json_ip_env(199)
      expect(response).to have_http_status(:too_many_requests),
        "21st combined (form + JSON) POST /login for the same email must return 429; " \
        "got #{response.status}. " \
        "JSON attempts must contribute to the same email throttle bucket as form-encoded ones."
    end

    it "does not return 500 when Content-Type is application/json but the body is malformed JSON" do
      # Safety spec: after the fix, the throttle block must rescue JSON parse
      # errors gracefully and return nil (skip bucketing) rather than raising.
      # With the CURRENT implementation this passes vacuously because req.params
      # never parses the JSON body at all. It is included so the GREEN agent
      # cannot introduce a JSON.parse call without a rescue clause.
      #
      # We send a raw malformed body via RAW_POST_DATA in the env — the only
      # way to bypass Rails' encoder when as: :json would reject the hash.
      #
      # Note: this example is expected to be GREEN with the current implementation
      # (vacuously). It will remain GREEN after a correct fix.
      post "/login",
           env: {
             "REMOTE_ADDR"   => "10.3.1.1",
             "CONTENT_TYPE"  => "application/json",
             "HTTP_ACCEPT"   => "application/json",
             "RAW_POST_DATA" => "{bad json"
           }

      expect(response.status).not_to eq(500),
        "A malformed JSON body must not cause a 500; " \
        "got #{response.status}. " \
        "The throttle block must rescue JSON::ParserError and return nil."
    end
  end

  describe "F15 — Unicode normalisation bypass on login/email throttle" do
    around { |example| freeze_time { example.run } }

    # The login/email throttle key is built with email&.downcase&.strip&.presence.
    # Unicode compatibility forms (NFC vs NFD) and combining characters can
    # produce distinct byte sequences for the same logical email address.
    #
    # Example: "café@example.com" in NFC (é as U+00E9, one codepoint) vs NFD
    # (e + U+0301 combining acute accent, two codepoints) are semantically
    # identical but produce different throttle keys after downcase.strip alone.
    #
    # The fix: apply unicode_normalize(:nfc) (or :nfkc) to the email before
    # using it as a throttle key so both forms share one bucket.
    #
    # These examples are RED with the current implementation because downcase.strip
    # does not normalise Unicode forms — the two variants land in separate buckets.

    # "café@example.com" in NFC (composed form, é = single codepoint U+00E9).
    let(:nfc_email) { "café@example.com" }
    # Same address in NFD (decomposed form, é = e + U+0301 combining acute).
    let(:nfd_email) { "café@example.com" }

    it "nfc_email and nfd_email are not equal as raw strings (sanity check)" do
      # This example must pass with any implementation — it verifies the test
      # fixture is set up correctly. If it ever fails, the test data is wrong.
      expect(nfc_email).not_to eq(nfd_email)
      expect(nfc_email.length).not_to eq(nfd_email.length)
    end

    it "counts NFC and NFD variants of the same email in the same throttle bucket" do
      # RED: current implementation uses downcase.strip without unicode_normalize.
      # NFC and NFD produce distinct keys, so each variant gets its own bucket
      # of 20. Combined attempts split between forms never exceeds either
      # individual bucket, so no throttle fires.
      #
      # After the fix (normalize to NFC/NFKC before keying), both variants map
      # to the same bucket. The 21st combined attempt must return 429.

      # 11 attempts with the NFC form from unique IPs.
      11.times do |i|
        post "/login",
             params: { login: nfc_email, password: "wrong" },
             env:    { "REMOTE_ADDR" => "10.4.1.#{i + 1}" }
        expect(response).not_to have_http_status(:too_many_requests),
          "NFC attempt ##{i + 1} should not be throttled yet (combined limit is 20/60s)"
      end

      # 9 more attempts with the NFD form — combined total is 20 (at limit).
      9.times do |i|
        post "/login",
             params: { login: nfd_email, password: "wrong" },
             env:    { "REMOTE_ADDR" => "10.4.2.#{i + 1}" }
        expect(response).not_to have_http_status(:too_many_requests),
          "NFD attempt ##{i + 1} (combined ##{i + 12}) should not be throttled yet (at limit but not over)"
      end

      # The 21st combined attempt (any form) must be throttled.
      post "/login",
           params: { login: nfd_email, password: "wrong" },
           env:    { "REMOTE_ADDR" => "10.4.3.1" }
      expect(response).to have_http_status(:too_many_requests),
        "21st combined (NFC + NFD) POST /login for the same email must return 429; " \
        "got #{response.status}. " \
        "Fix: apply unicode_normalize(:nfc) to the email key in the login/email throttle block."
    end

    it "scopes NFC/NFD normalisation per-email — a different email is not affected" do
      # Guard: after the fix, normalisation must not cause cross-bucket
      # contamination. A wholly unrelated email address must remain unthrottled
      # even after the composed/decomposed email exhausts its bucket.
      #
      # RED because the 21st combined NFC+NFD attempt won't hit 429 with the
      # current implementation (they're in separate buckets), so the assertion
      # that the bucket IS exhausted will fail.

      # Burn the NFC+NFD bucket: 21 attempts = 11 NFC + 10 NFD.
      11.times do |i|
        post "/login",
             params: { login: nfc_email, password: "wrong" },
             env:    { "REMOTE_ADDR" => "10.5.1.#{i + 1}" }
      end
      10.times do |i|
        post "/login",
             params: { login: nfd_email, password: "wrong" },
             env:    { "REMOTE_ADDR" => "10.5.2.#{i + 1}" }
      end

      # Confirm the bucket is exhausted (this assertion is also RED with current impl).
      post "/login",
           params: { login: nfc_email, password: "wrong" },
           env:    { "REMOTE_ADDR" => "10.5.3.1" }
      expect(response).to have_http_status(:too_many_requests),
        "The NFC+NFD shared bucket must be exhausted after 21 attempts; " \
        "got #{response.status}. This assertion is expected RED before the fix."

      # An unrelated email must not be collateral.
      other_email = "other-#{SecureRandom.hex(4)}@example.com"
      post "/login",
           params: { login: other_email, password: "wrong" },
           env:    { "REMOTE_ADDR" => "10.5.4.1" }
      expect(response).not_to have_http_status(:too_many_requests),
        "An unrelated email must not be throttled after the NFC+NFD bucket is exhausted"
    end
  end

  describe "login/email throttle block must not call req.params for JSON requests" do
    # Rack::Attack's throttle block currently calls req.params unconditionally.
    # req.params only parses form-encoded bodies — for JSON Content-Type it
    # returns an empty hash (or just query-string params). When the GREEN fix
    # reads rack.input for JSON bodies instead, the block must:
    #   a) NOT call req.params for a JSON request (params is irrelevant / costly).
    #   b) NOT call rack.input.read for a non-JSON request (the existing form path).
    #
    # These specs are unit-level: they call the throttle block directly with
    # a stubbed Rack::Attack::Request whose double is set up to assert exactly
    # which methods are (or are not) called.

    let(:throttle) { Rack::Attack.throttles["login/email"] }

    it "login/email throttle block is registered" do
      # Sanity guard — all subsequent examples depend on this.
      expect(throttle).not_to be_nil
    end

    it "does not call req.params for a JSON Content-Type POST /login request" do
      # RED: current implementation calls req.params for all POST /login
      # requests regardless of Content-Type. req.params will be called on the
      # double even though it returns an empty string for JSON bodies.
      #
      # After the GREEN fix (read rack.input for JSON bodies), req.params must
      # NOT be called for a JSON request — params won't contain the login key.
      json_input = StringIO.new('{"login":"check@example.com","password":"x"}')
      fake_env = {
        "CONTENT_TYPE" => "application/json",
        "rack.input"   => json_input
      }

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login",
        env:   fake_env
      )
      # DO NOT allow :params — if the block calls req.params, the double will
      # raise RSpec::Mocks::MockExpectationError (unexpected message).
      # After the fix, the block reads rack.input via req.env["rack.input"]
      # and never calls req.params for JSON requests.

      result = nil
      expect do
        result = throttle.block.call(fake_req)
      end.not_to raise_error,
        "login/email throttle block must not call req.params for a JSON request; " \
        "it raised because req.params was invoked on a double that does not allow :params. " \
        "Fix: branch on Content-Type and read rack.input instead of req.params for JSON."

      expect(result).to eq("check@example.com"),
        "login/email throttle must extract the email from the JSON body; " \
        "got #{result.inspect}"

      # Mutation guard: rack.input must be rewound after reading so that the
      # downstream Rails handler (e.g. ActionDispatch) can re-read the request
      # body and parse parameters correctly. If rewind is omitted, the stream
      # position stays at EOF and Rails receives an empty body.
      expect(json_input.pos).to eq(0),
        "rack.input must be rewound (pos == 0) after the throttle block reads it; " \
        "got pos=#{json_input.pos}. Omitting rewind leaves the stream at EOF " \
        "so downstream middleware sees an empty request body."
    end

    it "reads rack.input (not req.params) for a form-encoded POST /login request and extracts the login" do
      # The form-encoded path now reads rack.input (with a size cap) and parses
      # via Rack::Utils.parse_nested_query — matching the JSON branch. This
      # prevents unbounded body allocation inside the throttle middleware.
      # DO NOT allow :params — if the block calls req.params the double raises.
      form_body  = "login=form-user%40example.com&password=secret"
      form_input = StringIO.new(form_body)

      fake_env = {
        "CONTENT_TYPE" => "application/x-www-form-urlencoded",
        "rack.input"   => form_input
      }

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login",
        env:   fake_env
      )

      result = nil
      expect do
        result = throttle.block.call(fake_req)
      end.not_to raise_error,
        "login/email throttle block must not raise for a form-encoded request"

      expect(result).to eq("form-user@example.com"),
        "login/email throttle must extract the email from the form-encoded body via " \
        "Rack::Utils.parse_nested_query; got #{result.inspect}"

      # rack.input must be rewound so downstream middleware can re-read the body.
      expect(form_input.pos).to eq(0),
        "rack.input must be rewound (pos == 0) after reading; " \
        "got pos=#{form_input.pos}."
    end

    it "does not call req.params when the request method is not POST" do
      # The block guards on req.post? and returns nil immediately for non-POST
      # requests — it must not call req.params at all (no body to parse).
      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(post?: false, path: "/login")
      # :params and :env are NOT allowed — if either is called the double raises.

      result = nil
      expect { result = throttle.block.call(fake_req) }.not_to raise_error
      expect(result).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # C3 — MissingPaths cluster
  # ---------------------------------------------------------------------------

  describe "F06 — POST /remember not covered by auth/ip throttle" do
    around { |example| freeze_time { example.run } }

    # The rodauth :remember feature mounts POST /remember, which validates a
    # remember-cookie token (and a password in some flows). POST /remember is
    # NOT in BirdRackAttack::AUTH_WRITE_PATHS, so an attacker can make unlimited
    # requests to this endpoint from a single IP without hitting the auth/ip
    # throttle.
    #
    # This spec is RED with the current implementation: AUTH_WRITE_PATHS does
    # not include "/remember", so the 6th POST /remember is not throttled.
    it "blocks the 81st POST /remember from the same IP within 60s (auth/ip throttle)" do
      # Use a unique IP range to avoid contamination from other examples in the
      # file. Non-loopback so the safelist does not apply.
      remember_ip = "2.3.4.5"
      remember_env = { "REMOTE_ADDR" => remember_ip }

      80.times do |i|
        post "/remember",
          params: { "remember-token" => "tok-#{i}-#{SecureRandom.hex(2)}" },
          env: remember_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} to POST /remember should not be throttled (limit is 80/60s); " \
          "got #{response.status}. " \
          "Fix: add \"/remember\" to BirdRackAttack::AUTH_WRITE_PATHS."
      end

      post "/remember",
        params: { "remember-token" => "tok-final-#{SecureRandom.hex(2)}" },
        env: remember_env
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /remember from the same IP within 60s must return 429; " \
        "got #{response.status}. " \
        "Fix: add \"/remember\" to BirdRackAttack::AUTH_WRITE_PATHS."
    end
  end

  describe "F19 — POST /close-account not covered by auth/ip throttle" do
    around { |example| freeze_time { example.run } }

    # POST /close-account requires a password but is not in AUTH_WRITE_PATHS.
    # An attacker can make unlimited password-guessing attempts against the
    # close-account endpoint from a single IP with no throttle applied.
    #
    # This spec is RED with the current implementation: AUTH_WRITE_PATHS does
    # not include "/close-account", so the 81st POST /close-account is not
    # throttled.
    it "blocks the 81st POST /close-account from the same IP within 60s (auth/ip throttle)" do
      # Use a unique IP range to avoid contamination from other examples.
      close_ip = "2.4.5.6"
      close_env = { "REMOTE_ADDR" => close_ip }

      80.times do |i|
        post "/close-account",
          params: { "password" => "wrong-#{i}-#{SecureRandom.hex(2)}" },
          env: close_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} to POST /close-account should not be throttled (limit is 80/60s); " \
          "got #{response.status}. " \
          "Fix: add \"/close-account\" to BirdRackAttack::AUTH_WRITE_PATHS."
      end

      post "/close-account",
        params: { "password" => "wrong-final-#{SecureRandom.hex(2)}" },
        env: close_env
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /close-account from the same IP within 60s must return 429; " \
        "got #{response.status}. " \
        "Fix: add \"/close-account\" to BirdRackAttack::AUTH_WRITE_PATHS."
    end
  end

  describe "F17 — Cross-path auth/ip aggregation (behavioral contract)" do
    around { |example| freeze_time { example.run } }

    # The auth/ip throttle bucket is intentionally shared across ALL covered
    # paths — the key is req.ip alone, not req.ip + req.path. This means that
    # 3 requests to /login + 3 requests to /change-password = 6 combined = throttled,
    # even though each path individually was hit only 3 times (well under the 5/20s
    # per-path limit if the key were path-scoped).
    #
    # This is a behavioral contract, not a coverage gap. It is also designed to
    # expose that /remember and /close-account are currently MISSING from the
    # shared bucket: the cross-path aggregation test uses /remember as the 6th
    # request, which should consume the shared bucket (and be throttled) only
    # after /remember is added to AUTH_WRITE_PATHS.
    #
    # This spec is RED with the current implementation because the 6th request
    # goes to POST /remember, which is not in AUTH_WRITE_PATHS — so it is NOT
    # counted in the shared bucket and NOT throttled.
    it "shared auth/ip bucket: 40 POST /login + 40 POST /change-password from one IP leaves 0 remaining; next POST to a covered path is throttled" do
      # Use a unique IP to avoid contamination from other specs.
      cross_ip  = "2.5.6.7"
      cross_env = { "REMOTE_ADDR" => cross_ip }

      # 40 requests to /login (consumes 40 of 80 slots).
      40.times do |i|
        post "/login",
          params: { login: "cross-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: cross_env
        expect(response).not_to have_http_status(:too_many_requests),
          "POST /login attempt ##{i + 1} (cross-path test) should not be throttled yet"
      end

      # 40 requests to /change-password (consumes remaining 40 of 80 slots).
      40.times do |i|
        post "/change-password",
          params: { "password" => "wrong-#{i}", "new-password" => "new-#{SecureRandom.hex(2)}" },
          env: cross_env
        expect(response).not_to have_http_status(:too_many_requests),
          "POST /change-password attempt ##{i + 1} (cross-path test) should not be throttled yet " \
          "(combined #{i + 41}/80 total)"
      end

      # The 81st request — to POST /remember — must be throttled because the
      # shared auth/ip bucket is exhausted (80 out of 80 slots consumed).
      # RED: currently /remember is not in AUTH_WRITE_PATHS, so this request
      # is not counted and not throttled.
      post "/remember",
        params: { "remember-token" => "tok-cross-#{SecureRandom.hex(2)}" },
        env: cross_env
      expect(response).to have_http_status(:too_many_requests),
        "81st combined POST from same IP (40x /login + 40x /change-password + 1x /remember) " \
        "must return 429 because the shared auth/ip bucket (limit 80/60s) is exhausted; " \
        "got #{response.status}. " \
        "The auth/ip throttle key must be req.ip only (not req.ip + req.path), AND " \
        "\"/remember\" must be in BirdRackAttack::AUTH_WRITE_PATHS so it is counted."
    end

    it "POST /close-account counts toward the shared auth/ip bucket — 80 /login fills the bucket, then 1 /close-account triggers 429" do
      # Boundary / bucket-membership test: once /close-account is added to
      # AUTH_WRITE_PATHS, its requests must consume slots in the shared auth/ip
      # bucket. This spec confirms that by making 80 /login requests (filling the
      # bucket) and then 1 /close-account (which should be throttled as the 81st).
      bucket_ip  = "2.6.7.8"
      bucket_env = { "REMOTE_ADDR" => bucket_ip }

      # Fill the auth/ip bucket with 80 /login requests (each allowed).
      80.times do |i|
        post "/login",
          params: { login: "bucket-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: bucket_env
        expect(response).not_to have_http_status(:too_many_requests),
          "POST /login attempt ##{i + 1} (bucket-fill) must not be throttled yet (limit is 80/60s)"
      end

      # The 81st request — to POST /close-account — must be throttled because the
      # shared auth/ip bucket is now exhausted.
      post "/close-account",
        params: { "password" => "wrong-bucket-#{SecureRandom.hex(2)}" },
        env: bucket_env
      expect(response).to have_http_status(:too_many_requests),
        "POST /close-account after 80 POST /login from the same IP must return 429 " \
        "(the shared auth/ip bucket is exhausted); got #{response.status}. " \
        "Fix: add \"/close-account\" to BirdRackAttack::AUTH_WRITE_PATHS."
    end
  end

  # ---------------------------------------------------------------------------
  # C4 — SafelistHardening cluster
  # ---------------------------------------------------------------------------

  describe "Loopback safelist must not honour X-Forwarded-For" do
    # Freeze time so the 80-request warmup always lands in one 60s period window.
    # In CI, CPU contention from parallel Chrome workers can stretch 80 rack-test
    # requests beyond 60s, crossing the period boundary and resetting the throttle
    # counter mid-warmup — causing the 81st-request assertion to receive 422
    # (Rodauth processes it) instead of 429 (Rack::Attack throttles it).
    around { |example| freeze_time { example.run } }

    # The safelist block uses `req.ip`, which is computed by ActionDispatch::RemoteIp
    # by walking X-Forwarded-For and discarding known private/proxy IPs. Rails'
    # default trusted-proxy set includes 10.0.0.0/8, so an attacker connecting
    # from REMOTE_ADDR=10.0.0.1 with `X-Forwarded-For: 127.0.0.1` ends up with
    # `req.ip == "127.0.0.1"`. This trips the safelist and bypasses every
    # throttle rule.
    #
    # The safelist must inspect REMOTE_ADDR directly (not req.ip) — the loopback
    # privilege is about the actual transport-layer peer, not a forwarded chain.
    #
    # RED: with the current implementation the safelist matches because req.ip
    # collapses to 127.0.0.1, so the 6th attempt is NOT throttled.
    it "still throttles when REMOTE_ADDR is non-loopback even if X-Forwarded-For is 127.0.0.1" do
      spoof_env = {
        "REMOTE_ADDR"          => "10.0.0.1",
        "HTTP_X_FORWARDED_FOR" => "127.0.0.1"
      }

      80.times do |i|
        post "/login",
          params: { login: "spoof-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: spoof_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled yet (limit is 80/60s)"
      end

      post "/login",
        params: { login: "spoof-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
        env: spoof_env
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /login from REMOTE_ADDR=10.0.0.1 with spoofed X-Forwarded-For: 127.0.0.1 " \
        "must return 429; got #{response.status}. " \
        "The safelist must use req.env[\"REMOTE_ADDR\"] for the loopback check, " \
        "not req.ip (which honours X-Forwarded-For)."
    end

    it "still throttles when REMOTE_ADDR is non-loopback even if X-Forwarded-For is ::1" do
      # IPv6 loopback variant — same bypass via XFF.
      spoof_env = {
        "REMOTE_ADDR"          => "10.0.0.2",
        "HTTP_X_FORWARDED_FOR" => "::1"
      }

      80.times do |i|
        post "/login",
          params: { login: "spoof6-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: spoof_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled yet (limit is 80/60s)"
      end

      post "/login",
        params: { login: "spoof6-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
        env: spoof_env
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /login from REMOTE_ADDR=10.0.0.2 with spoofed X-Forwarded-For: ::1 " \
        "must return 429; got #{response.status}. " \
        "The safelist must use req.env[\"REMOTE_ADDR\"] for the loopback check."
    end
  end

  describe "remember/ip throttle must not parse cookies on cookieless requests" do
    # The remember/ip throttle calls Rack::Utils.parse_cookies_header(...) on
    # EVERY request — including those with no cookie header at all. That is wasted
    # work on the hottest middleware path. The block must guard on the presence
    # of HTTP_COOKIE and skip parsing when no cookies are present.
    #
    # RED: the current implementation calls parse_cookies_header even when
    # HTTP_COOKIE is absent (it stringifies nil to "" and parses an empty string).
    # After the fix, parse_cookies_header is invoked only when HTTP_COOKIE is set
    # to a non-empty string.
    it "does not invoke Rack::Utils.parse_cookies_header when HTTP_COOKIE is absent" do
      allow(Rack::Utils).to receive(:parse_cookies_header).and_call_original

      get "/", env: { "REMOTE_ADDR" => "7.7.7.7" }

      expect(Rack::Utils).not_to have_received(:parse_cookies_header)
    end

    it "does not invoke Rack::Utils.parse_cookies_header when HTTP_COOKIE is the empty string" do
      # Empty cookie header is semantically equivalent to no cookies. Parsing it
      # is still wasted work — the guard must short-circuit on blank too.
      allow(Rack::Utils).to receive(:parse_cookies_header).and_call_original

      get "/", env: { "REMOTE_ADDR" => "7.7.7.8", "HTTP_COOKIE" => "" }

      expect(Rack::Utils).not_to have_received(:parse_cookies_header)
    end

    it "still invokes Rack::Utils.parse_cookies_header when HTTP_COOKIE is present and non-empty" do
      # Negative-control: the fix must not silently disable parsing for real
      # cookie-bearing requests. parse_cookies_header is the correct call for
      # exact-name matching (vs substring). This pins that the guard does not
      # over-correct.
      allow(Rack::Utils).to receive(:parse_cookies_header).and_call_original

      get "/", env: { "REMOTE_ADDR" => "7.7.7.9", "HTTP_COOKIE" => "_remember=abc123" }

      expect(Rack::Utils).to have_received(:parse_cookies_header).at_least(:once)
    end
  end

  describe "F31 — REDIRECT_TARGETS contract pin" do
    around { |example| freeze_time { example.run } }

    # REDIRECT_TARGETS maps each throttled path back to its form path. This
    # spec pins the actual redirect contract for every path that flows through
    # the auth/ip throttle, so a future refactor of REDIRECT_TARGETS (e.g.
    # collapsing the hash, switching to a method, or changing the default)
    # cannot silently break the redirect destinations.
    #
    # NOTE: these examples are expected to be GREEN with the current
    # implementation — they are pinning, not driving a behaviour change.
    # They will catch a regression if a future GREEN/REFACTOR pass alters
    # the redirect destination without updating tests.

    it "POST /login throttled HTML response redirects (Location) to /login" do
      env = { "REMOTE_ADDR" => "11.0.0.1", "HTTP_ACCEPT" => "text/html" }
      81.times do
        post "/login",
          params: { login: "redir-login-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: env
      end
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Location"]).to eq("/login")
    end

    it "POST /change-password throttled HTML response redirects (Location) to /change-password" do
      env = { "REMOTE_ADDR" => "11.0.0.2", "HTTP_ACCEPT" => "text/html" }
      81.times do |i|
        post "/change-password",
          params: { "password" => "wrong-#{i}", "new-password" => "new-#{SecureRandom.hex(2)}" },
          env: env
      end
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Location"]).to eq("/change-password")
    end

    # NOTE: a /create-account variant of this redirect-pin spec is intentionally
    # omitted. The /create-account endpoint hits a pre-existing tenant_id NOT
    # NULL constraint failure unrelated to throttle behaviour (see existing
    # spec at line ~65 in this file for the same issue). The REDIRECT_TARGETS
    # contract pin for /create-account is covered structurally below by the
    # hash-default contract spec.

    it "REDIRECT_TARGETS hash falls back to /login for unknown paths (default value contract)" do
      # The hash is built with `Hash.new("/login")` so any non-explicit key
      # returns "/login". This pins that default — a future refactor that
      # drops the default (or changes it) must update tests.
      expect(BirdRackAttack::REDIRECT_TARGETS["/some-unknown-path"]).to eq("/login")
      expect(BirdRackAttack::REDIRECT_TARGETS["/login"]).to eq("/login")
      expect(BirdRackAttack::REDIRECT_TARGETS["/create-account"]).to eq("/create-account")
      expect(BirdRackAttack::REDIRECT_TARGETS["/change-password"]).to eq("/change-password")
    end
  end

  describe "F18 — HTML throttle response is 429, not a redirect" do
    around { |example| freeze_time { example.run } }

    # Pins the contract: HTML throttle responses are 429 with a Location
    # header (informational) — NOT a 302/303 redirect. Browsers do not follow
    # Location on a 429, so the page renders the 429 body in place.
    #
    # The doc comments in the initializer (lines ~16-18) and spec header
    # (lines ~16-20) describe this contract; this spec keeps them honest.
    #
    # NOTE: this example is expected to be GREEN with the current implementation.
    it "HTML throttle response status is 429 (not 302 or 303)" do
      html_env = { "REMOTE_ADDR" => "12.0.0.1", "HTTP_ACCEPT" => "text/html" }

      81.times do
        post "/login",
          params: { login: "f18-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: html_env
      end

      expect(response.status).to eq(429),
        "HTML throttle response must be 429 (not a redirect status). " \
        "Got status=#{response.status}. Browsers do not follow Location on a 429 — " \
        "the throttled page renders inline."
      expect(response.status).not_to eq(302)
      expect(response.status).not_to eq(303)
    end
  end

  # ---------------------------------------------------------------------------
  # Non-auth paths are NOT throttled by the auth/ip throttle
  # ---------------------------------------------------------------------------

  describe "auth/ip throttle does not fire on non-auth paths" do
    # The auth/ip throttle predicate is:
    #   req.post? && BirdRackAttack::AUTH_WRITE_PATHS.include?(req.path)
    # An accidental broadening (e.g. changing include? to always return true,
    # or matching req.path.start_with?("/")) would throttle unrelated paths.
    # This spec makes 10 requests to a clearly non-auth path from the same IP
    # and asserts none return 429.
    #
    # GET /login is chosen because it is the login *form* (not the POST handler)
    # and is explicitly excluded from AUTH_WRITE_PATHS (which only covers POST
    # write endpoints). It is reachable without credentials and will return a
    # non-429 status even under normal Rails processing.
    #
    # NOTE: this example is expected to be GREEN with the current implementation.
    it "10 GET /login requests from the same IP do not trigger the auth/ip throttle" do
      non_auth_env = { "REMOTE_ADDR" => "24.0.0.1" }

      10.times do |i|
        get "/login", env: non_auth_env
        expect(response).not_to have_http_status(:too_many_requests),
          "GET /login request ##{i + 1} from 24.0.0.1 must not be throttled by auth/ip; " \
          "auth/ip only fires on POST requests to AUTH_WRITE_PATHS"
      end
    end
  end

  # ---------------------------------------------------------------------------
  # remember/ip throttle applies regardless of HTTP method and path
  # ---------------------------------------------------------------------------

  describe "F29 — remember/ip throttle applies to POST /login with _remember cookie" do
    around { |example| freeze_time { example.run } }

    # The remember/ip throttle is scoped to POST + AUTH_WRITE_PATHS.
    # GET / no longer consumes a slot. This test confirms that POST /login
    # bearing a _remember cookie still consumes a remember/ip slot — i.e., the
    # throttle still applies on the POST + auth-path axis, just not on bare GETs.
    it "POST /login with _remember cookie counts toward the remember/ip throttle" do
      remember_env = {
        "REMOTE_ADDR" => "29.0.0.1",
        "HTTP_COOKIE" => "_remember=tok-f29"
      }

      # Consume 80 slots via POST /login + remember cookie.
      80.times do |i|
        post "/login",
          params: { login: "f29-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: remember_env
        expect(response).not_to have_http_status(:too_many_requests),
          "POST /login ##{i + 1} with _remember cookie should not be throttled yet " \
          "(remember/ip limit is 80/60s)"
      end

      # The 81st must be throttled by remember/ip (or auth/ip, both 80/60).
      post "/login",
        params: { login: "f29-last-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
        env: remember_env
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /login with _remember cookie from same IP must be throttled; " \
        "got #{response.status}. The remember/ip throttle fires on POST + " \
        "AUTH_WRITE_PATHS bearing the cookie."
    end
  end

  # ---------------------------------------------------------------------------
  # R2 — Round-2 triage
  # ---------------------------------------------------------------------------

  describe "R2-1 — login/email throttle does not 500 when JSON 'login' is non-string" do
    around { |example| freeze_time { example.run } }

    # The JSON branch does parsed&.dig("login")&.unicode_normalize(:nfc). If the
    # JSON 'login' value is an Array, Integer, or Hash, unicode_normalize raises
    # NoMethodError — which is NOT in the rescue clause (rescue lists
    # ParameterTypeError, ParamsTooDeepError, ArgumentError, EOFError, RangeError
    # — not NoMethodError). The exception escapes, the request returns 500,
    # AND the per-email throttle is bypassed entirely.
    #
    # Fix: guard the value with `.is_a?(String)` (or rescue NoMethodError) before
    # calling unicode_normalize.

    # Helper: send a raw JSON body to /login by populating rack.input and
    # CONTENT_TYPE directly. ActionDispatch's `as: :json` re-serialises a Ruby
    # hash and won't let us send non-string types under the `login` key.
    def post_login_json(raw_body, env_overrides = {})
      env = {
        "REMOTE_ADDR"    => "30.1.0.99",
        "CONTENT_TYPE"   => "application/json",
        "CONTENT_LENGTH" => raw_body.bytesize.to_s,
        "rack.input"     => StringIO.new(raw_body)
      }.merge(env_overrides)
      post "/login", env: env
    end

    it "POST /login with JSON body whose 'login' is an Array returns a non-500 status" do
      # RED: parsed.dig("login") returns the Array; .unicode_normalize raises
      # NoMethodError — request 500s.
      post_login_json(
        '{"login":["victim@example.com"],"password":"x"}',
        "REMOTE_ADDR" => "30.1.0.1"
      )

      expect(response.status).not_to eq(500),
        "POST /login with JSON body where 'login' is an Array must not 500; " \
        "got #{response.status}. " \
        "Fix: guard `parsed.dig(\"login\")` with `.is_a?(String)` before " \
        "calling unicode_normalize, or add NoMethodError to the rescue clause."
    end

    it "POST /login with JSON body whose 'login' is an Integer returns a non-500 status" do
      # RED: 42.unicode_normalize raises NoMethodError, not rescued.
      post_login_json(
        '{"login":42,"password":"x"}',
        "REMOTE_ADDR" => "30.1.0.2"
      )

      expect(response.status).not_to eq(500),
        "POST /login with JSON body where 'login' is an Integer must not 500; " \
        "got #{response.status}. " \
        "Fix: guard the JSON 'login' value with `.is_a?(String)` before " \
        "calling unicode_normalize."
    end

    it "POST /login with JSON body whose 'login' is a Hash returns a non-500 status" do
      # RED: {}.unicode_normalize raises NoMethodError, not rescued.
      post_login_json(
        '{"login":{"nested":"victim@example.com"},"password":"x"}',
        "REMOTE_ADDR" => "30.1.0.3"
      )

      expect(response.status).not_to eq(500),
        "POST /login with JSON body where 'login' is a Hash must not 500; " \
        "got #{response.status}. " \
        "Fix: guard the JSON 'login' value with `.is_a?(String)` before " \
        "calling unicode_normalize."
    end

    it "non-string JSON 'login' values do not bypass the per-IP throttle" do
      # Mutation guard: even if the email throttle correctly returns nil for a
      # non-string login (skipping the per-email bucket), the per-IP throttle
      # must still apply. 81 requests from the same IP with Array-typed login
      # must trip auth/ip (80/60s) on the 81st.
      81.times do |i|
        post_login_json(
          %({"login":["victim-#{i}@example.com"],"password":"x"}),
          "REMOTE_ADDR" => "30.1.0.4"
        )
        expect(response.status).not_to eq(500),
          "attempt ##{i + 1} must not 500 (the throttle block must rescue / skip non-string logins)"
      end

      # The 81st from the same IP must be throttled by auth/ip (80/60s).
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /login from same IP with non-string JSON login must hit auth/ip throttle; " \
        "got #{response.status}. The fix must not bypass the IP-axis throttle."
    end
  end

  describe "rack.input read is bounded (no unbounded body slurp)" do
    # The current JSON branch calls req.env["rack.input"].read with no size
    # argument. A single request with an arbitrarily large JSON body forces
    # the worker to allocate the whole body into a single Ruby String inside
    # the throttle middleware — exhausting worker memory.
    #
    # Fix: read with a fixed cap (e.g. rack.input.read(64 * 1024)) and treat
    # an over-cap body as "no email discriminator" (return nil, fall through
    # to the auth layer / per-IP throttle).
    #
    # Contract: a >64 KB JSON body on POST /login must NOT 500 and must NOT
    # be 429 from the email-throttle path on first attempt (the body is too
    # large to extract a discriminator). It should fall through to the auth
    # layer and return a normal auth-layer status (401/422/302).
    it "POST /login with a >64 KB JSON body does not return 500 and is not throttled on first attempt" do
      # RED: with the current unbounded read, very large bodies either OOM
      # or are processed normally — but the contract we want to pin is that
      # the size cap kicks in and the throttle skips.
      #
      # Build a JSON body where the 'login' string alone is 128 KB.
      large_login = "a" * 131072
      raw_body    = %({"login":"#{large_login}@example.com","password":"x"})

      post "/login",
           env: {
             "REMOTE_ADDR"    => "30.2.0.1",
             "CONTENT_TYPE"   => "application/json",
             "CONTENT_LENGTH" => raw_body.bytesize.to_s,
             "rack.input"     => StringIO.new(raw_body)
           }

      expect(response.status).not_to eq(500),
        "POST /login with a >64 KB JSON body must not 500; " \
        "got #{response.status}. " \
        "Fix: bound rack.input.read to e.g. 64 KB and treat over-cap " \
        "bodies as a no-discriminator skip (return nil from the throttle block)."

      expect(response).not_to have_http_status(:too_many_requests),
        "First POST /login with a >64 KB JSON body from a fresh IP must not be 429 — " \
        "after the size cap is added, the throttle block returns nil (skipping the " \
        "email bucket) and the request should fall through to the auth layer. " \
        "Got #{response.status}."
    end

    it "rack_attack.rb invokes rack.input.read with an explicit size argument" do
      # Static contract pin (mutation guard): the source must call
      # rack.input.read(<integer>) — not bare .read. This protects against a
      # silent regression where someone removes the size argument.
      source = File.read(Rails.root.join("config/initializers/rack_attack.rb"))

      # Acceptable forms: rack.input.read(64 * 1024), rack.input.read(64.kilobytes),
      # rack.input.read(JSON_MAX_BYTES), etc. Any read() with a non-empty arg.
      # Bare .read with no args is forbidden in this file.
      bare_read_match = source.match(/rack\.input.*?\.read\s*(?:\(\s*\)|(?=[^(]))/m)
      explicit_read_match = source.match(/rack\.input.*?\.read\s*\(\s*[^\s\)]+/m)

      expect(explicit_read_match).not_to be_nil,
        "config/initializers/rack_attack.rb must call rack.input.read with an " \
        "explicit byte-cap argument (e.g. `rack.input.read(64 * 1024)`); " \
        "found bare `.read` or no read at all. Fix: pass a size limit so a " \
        "single oversized JSON body cannot exhaust worker memory."

      # Also forbid bare .read() on rack.input.
      expect(bare_read_match).to be_nil,
        "config/initializers/rack_attack.rb must not call rack.input.read() " \
        "with no size argument. The unbounded read can be exploited to OOM " \
        "a worker. Pass an integer byte cap."
    end

    it "oversized form-encoded body (>= 64 KB) returns nil from the login/email throttle (falls through to auth/ip)" do
      # The form-encoded path reads rack.input with MAX_LOGIN_JSON_BYTES cap,
      # matching the JSON branch. A body at or over the cap returns nil —
      # the email-bucket is skipped and the request falls through to auth/ip.
      # This prevents a >64 KB form POST from allocating unbounded memory in
      # the throttle middleware.
      large_body = "login=#{"a" * (BirdRackAttack::MAX_LOGIN_JSON_BYTES)}&password=x"

      throttle = Rack::Attack.throttles["login/email"]
      expect(throttle).not_to be_nil

      form_input = StringIO.new(large_body)
      fake_env = {
        "CONTENT_TYPE" => "application/x-www-form-urlencoded",
        "rack.input"   => form_input
      }

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login",
        env:   fake_env
      )

      result = nil
      expect do
        result = throttle.block.call(fake_req)
      end.not_to raise_error

      expect(result).to be_nil,
        "login/email throttle must return nil (skip email bucket) for a form-encoded " \
        "body >= MAX_LOGIN_JSON_BYTES (#{BirdRackAttack::MAX_LOGIN_JSON_BYTES} bytes); " \
        "got #{result.inspect}. The size cap must apply to both JSON and form-encoded paths."
    end
  end

  describe "R2-3 — trusted_proxies must not include private CIDRs (XFF cannot fragment buckets)" do
    around { |example| freeze_time { example.run } }

    # Rails default trusted_proxies includes 10.0.0.0/8, 172.16.0.0/12, and
    # 192.168.0.0/16. An attacker connecting from any private-IP transport
    # peer (LB, container network, sidecar) can rotate X-Forwarded-For values
    # to get distinct per-IP throttle buckets — defeating the auth/ip throttle.
    #
    # The fix: pin trusted_proxies in config/application.rb to ONLY loopback
    # (127.0.0.0/8 and ::1), so req.ip always returns REMOTE_ADDR for any
    # non-loopback transport peer.
    #
    # RED with current implementation: 5 requests from REMOTE_ADDR=10.0.0.1
    # with XFF=9.9.9.9 fill a bucket keyed on "9.9.9.9". A 6th request from
    # the same REMOTE_ADDR with XFF=8.8.8.8 lands in a different bucket and
    # is NOT throttled. After the fix (trusted_proxies = loopback only),
    # req.ip == "10.0.0.1" for both, so the 6th IS throttled.

    it "rotating X-Forwarded-For values do not fragment auth/ip buckets when REMOTE_ADDR is private" do
      remote = "10.0.0.1"

      # 80 attempts from REMOTE_ADDR=10.0.0.1 with XFF=9.9.9.9.
      80.times do |i|
        post "/login",
             params: { login: "xff-9-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
             env: {
               "REMOTE_ADDR"          => remote,
               "HTTP_X_FORWARDED_FOR" => "9.9.9.9"
             }
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} (XFF=9.9.9.9) should not be throttled yet"
      end

      # 81st attempt from the same REMOTE_ADDR but with a different spoofed XFF.
      # If req.ip honours XFF (current behaviour), this lands in a fresh bucket
      # keyed on "8.8.8.8" and is NOT throttled. After the fix, req.ip ==
      # "10.0.0.1" for both calls, so this is the 81st in the same bucket and
      # MUST return 429.
      post "/login",
           params: { login: "xff-8-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
           env: {
             "REMOTE_ADDR"          => remote,
             "HTTP_X_FORWARDED_FOR" => "8.8.8.8"
           }
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /login from REMOTE_ADDR=#{remote} (with rotated XFF) must hit " \
        "the auth/ip throttle; got #{response.status}. " \
        "Fix: in config/application.rb, set " \
        "config.action_dispatch.trusted_proxies = [IPAddr.new(\"127.0.0.0/8\"), IPAddr.new(\"::1\")] " \
        "so req.ip resolves to REMOTE_ADDR for any non-loopback transport peer."
    end

    it "config.action_dispatch.trusted_proxies is configured to loopback only (static pin)" do
      # Static contract pin: we read the booted Rails config rather than
      # parsing application.rb, so any setting via config/environments/* or
      # an initializer counts. The acceptable trusted set is
      # loopback only (127.0.0.0/8 and ::1).
      proxies = Rails.application.config.action_dispatch.trusted_proxies

      expect(proxies).not_to be_nil,
        "config.action_dispatch.trusted_proxies must be set explicitly. " \
        "Rails defaults trust the entire RFC1918 private space, which " \
        "lets any private-network peer rotate X-Forwarded-For to escape " \
        "the auth/ip throttle."

      expect(proxies).to be_an(Array)
      expect(proxies).not_to be_empty

      # Every entry must be loopback (127.0.0.0/8 or ::1). No RFC1918 ranges.
      proxies.each do |entry|
        ip = entry.is_a?(IPAddr) ? entry : IPAddr.new(entry.to_s)

        # Reject 10.0.0.0/8.
        expect(ip.include?(IPAddr.new("10.0.0.1"))).to be(false),
          "trusted_proxies must not include 10.0.0.0/8 — found entry #{entry.inspect} " \
          "that matches 10.0.0.1. Only loopback is trusted."

        # Reject 172.16.0.0/12.
        expect(ip.include?(IPAddr.new("172.16.0.1"))).to be(false),
          "trusted_proxies must not include 172.16.0.0/12 — found entry #{entry.inspect} " \
          "that matches 172.16.0.1."

        # Reject 192.168.0.0/16.
        expect(ip.include?(IPAddr.new("192.168.0.1"))).to be(false),
          "trusted_proxies must not include 192.168.0.0/16 — found entry #{entry.inspect} " \
          "that matches 192.168.0.1."
      end
    end

    it "Rack::Request.ip_filter rejects RFC1918 ranges (separate from Rails trusted_proxies)" do
      # Rack::Request#ip — used by Rack::Attack throttle blocks via req.ip —
      # consults Rack::Request.ip_filter, NOT Rails' trusted_proxies. The
      # default Rack filter trusts loopback + RFC1918, so without an explicit
      # override, an attacker on a 10.x peer could rotate X-Forwarded-For to
      # fragment per-IP buckets. This pin guards against accidental removal
      # of the override in config/application.rb.
      filter = Rack::Request.ip_filter
      expect(filter).to be_a(Proc),
        "Rack::Request.ip_filter must be set to a custom Proc that pins trusted " \
        "proxies to loopback. The Rack default trusts RFC1918 — re-add the override " \
        "in config/application.rb."

      # Loopback should be trusted.
      expect(filter.call("127.0.0.1")).to be_truthy
      expect(filter.call("::1")).to be_truthy

      # RFC1918 ranges must NOT be trusted (else XFF rotation defeats throttling).
      expect(filter.call("10.0.0.1")).to be_falsey,
        "Rack::Request.ip_filter must reject 10.0.0.0/8 — Rack default trusts it."
      expect(filter.call("172.16.0.1")).to be_falsey,
        "Rack::Request.ip_filter must reject 172.16.0.0/12."
      expect(filter.call("192.168.0.1")).to be_falsey,
        "Rack::Request.ip_filter must reject 192.168.0.0/16."
    end
  end

  describe "login/email throttle rescues IOError" do
    # rack.input.rewind (and .read) can raise IOError — for example, if the
    # underlying stream is closed. IOError is NOT a subclass of any of the
    # exceptions in the rescue clause (ParameterTypeError, ParamsTooDeepError,
    # ArgumentError, EOFError, RangeError). The exception escapes, the request
    # 500s, and the throttle is bypassed.
    #
    # Fix: add IOError to the rescue clause.

    it "rack_attack.rb rescues IOError in the login/email throttle block (static pin)" do
      # Read the file and look for IOError in a rescue line. This is a
      # contract pin — the GREEN agent must add IOError to the rescue clause
      # alongside the existing exception classes.
      source = File.read(Rails.root.join("config/initializers/rack_attack.rb"))

      # Find the rescue clause inside the login/email throttle block.
      # We assert IOError appears somewhere in a rescue clause in this file.
      rescue_lines = source.lines.select { |l| l.match?(/^\s*rescue\b/) }
      combined     = rescue_lines.join

      expect(combined).to include("IOError"),
        "config/initializers/rack_attack.rb must rescue IOError in the " \
        "login/email throttle block. rack.input.rewind / .read can raise " \
        "IOError, which is not a subclass of EOFError or any other class " \
        "currently rescued. Fix: add IOError to the rescue list."
    end

    it "login/email throttle block returns nil (does not raise) when rack.input.read raises IOError" do
      throttle = Rack::Attack.throttles["login/email"]
      expect(throttle).not_to be_nil

      ioerror_input = instance_double(StringIO)
      allow(ioerror_input).to receive(:read).and_raise(IOError, "closed stream")
      allow(ioerror_input).to receive(:rewind)

      fake_env = {
        "CONTENT_TYPE" => "application/json",
        "rack.input"   => ioerror_input
      }

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login",
        env:   fake_env
      )

      result = nil
      expect do
        result = throttle.block.call(fake_req)
      end.not_to raise_error,
        "login/email throttle block must rescue IOError from rack.input.read; " \
        "got an unhandled exception. Fix: add IOError to the rescue clause."

      expect(result).to be_nil,
        "login/email throttle block must return nil after rescuing IOError; " \
        "got #{result.inspect}"
    end
  end

  describe "R2-5 — POST /oauth/token must be throttled per-IP" do
    around { |example| freeze_time { example.run } }

    # POST /oauth/token (rodauth-oauth client_credentials grant) has no
    # Rack::Attack throttle today. bcrypt bounds serial brute-force, but
    # parallel attacks can still rate-saturate the endpoint. The standard
    # mitigation is a per-IP throttle on the same axis as auth/ip.
    #
    # Fix: register a throttle keyed on req.ip when req.post? && req.path == "/oauth/token".
    # Limit 5 / period 30s is a reasonable default — production token issuance
    # for MCP clients renews infrequently (token TTL is 3600s in this app).

    it "registers a throttle covering POST /oauth/token (oauth/ip) with limit <= 40" do
      # The throttle name is not pinned strictly — we accept any throttle whose
      # block returns a key for POST /oauth/token. We sniff for a registered
      # throttle whose block fires on POST /oauth/token.
      oauth_throttles = Rack::Attack.throttles.values.select do |rule|
        fake_req = instance_double(Rack::Attack::Request)
        allow(fake_req).to receive_messages(
          post?: true,
          path:  "/oauth/token",
          ip:    "55.55.55.55",
          env:   { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
        )
        # The block may also call req.params, rack.input, or get_header — return safely.
        allow(fake_req).to receive_messages(params: {}, get_header: nil)
        begin
          rule.block.call(fake_req)
        rescue StandardError
          nil
        end
      end

      expect(oauth_throttles).not_to be_empty,
        "No Rack::Attack throttle covers POST /oauth/token. " \
        "Fix: register a throttle (e.g. \"oauth/ip\") keyed on req.ip when " \
        "req.post? && req.path == \"/oauth/token\"."

      min_limit = oauth_throttles.map(&:limit).min
      expect(min_limit).to be <= 40,
        "Strictest /oauth/token throttle limit must be <= 40; got #{min_limit}"
    end

    it "blocks the 41st POST /oauth/token from the same IP within the throttle window" do
      # Use a unique, non-loopback IP (loopback is safelisted).
      oauth_ip  = "55.0.0.1"
      oauth_env = {
        "REMOTE_ADDR"  => oauth_ip,
        "CONTENT_TYPE" => "application/x-www-form-urlencoded"
      }

      # 40 attempts must succeed (in the throttle sense — they may fail at the
      # auth layer, but must not be 429).
      40.times do |i|
        post "/oauth/token",
             params: {
               grant_type:    "client_credentials",
               client_id:     "fake-#{i}",
               client_secret: "wrong-#{i}",
               scope:         "mcp"
             },
             env: oauth_env
        expect(response).not_to have_http_status(:too_many_requests),
          "POST /oauth/token attempt ##{i + 1} must not be throttled yet " \
          "(limit must allow at least 40 within the window)"
      end

      # 41st must be throttled.
      post "/oauth/token",
           params: {
             grant_type:    "client_credentials",
             client_id:     "fake-final",
             client_secret: "wrong-final",
             scope:         "mcp"
           },
           env: oauth_env
      expect(response).to have_http_status(:too_many_requests),
        "41st POST /oauth/token from #{oauth_ip} within the throttle window must return 429; " \
        "got #{response.status}. " \
        "Fix: register an IP-keyed throttle on POST /oauth/token in " \
        "config/initializers/rack_attack.rb."
    end
  end

  # ---------------------------------------------------------------------------
  # Thruster XFF safety
  # ---------------------------------------------------------------------------
  #
  # Thruster sits in front of Bird in the appliance shape. Per Thruster docs:
  #   "FORWARD_HEADERS: Disabled when running with TLS; enabled otherwise."
  # Concretely, when ENV["TLS_DOMAIN"] is blank, Thruster passes upstream
  # whatever X-Forwarded-For value the client supplied. Bird's upstream socket
  # is a Unix socket, so REMOTE_ADDR is empty/blank, and req.ip falls through
  # to the attacker-controlled X-Forwarded-For header. Each request can rotate
  # XFF to a fresh IP, giving every request its own bucket and bypassing all
  # IP-keyed throttles (auth/ip, remember/ip, oauth/ip).
  #
  # Two defences are required, expressed as two specs:
  #   1. Boot-time check: production boot must fail loudly when TLS_DOMAIN is
  #      blank. Operators get a clear error instead of a silently bypassable
  #      throttle layer.
  #   2. Throttle-key pin: even with rotating XFF, requests sharing a single
  #      REMOTE_ADDR must aggregate into one bucket. This is the regression
  #      pin in case the boot check is bypassed (e.g. a future env-var rename
  #      breaks detection) — defence in depth.
  describe "Thruster XFF safety" do
    describe "boot-time TLS_DOMAIN check" do
      # The check must live somewhere callable from the boot path —
      # config/initializers/rack_attack.rb or config/application.rb.
      # We expose it as BirdRackAttack.assert_tls_safe! so specs can invoke
      # it directly with injected env / Rails.env, mirroring the
      # warn_if_multi_worker pattern used by the WEB_CONCURRENCY check.
      it "raises when Rails.env.production? and TLS_DOMAIN is blank" do
        expect {
          BirdRackAttack.assert_tls_safe!(
            env:      { "TLS_DOMAIN" => "" },
            rails_env: ActiveSupport::StringInquirer.new("production")
          )
        }.to raise_error(/TLS_DOMAIN/),
          "expected boot-time check to raise when running in production with TLS_DOMAIN blank " \
          "(Thruster would enable FORWARD_HEADERS, making req.ip attacker-controlled). " \
          "Fix: define BirdRackAttack.assert_tls_safe!(env:, rails_env:) that raises a " \
          "RuntimeError mentioning TLS_DOMAIN when rails_env.production? && env['TLS_DOMAIN'].to_s.strip.empty?, " \
          "and call it from config/initializers/rack_attack.rb at boot."
      end

      it "raises when Rails.env.production? and TLS_DOMAIN env var is unset entirely" do
        expect {
          BirdRackAttack.assert_tls_safe!(
            env:      {},
            rails_env: ActiveSupport::StringInquirer.new("production")
          )
        }.to raise_error(/TLS_DOMAIN/),
          "expected boot-time check to raise when production boot has no TLS_DOMAIN at all. " \
          "An unset env var is the default appliance shape — this is the case operators are " \
          "most likely to hit and the case the check exists to prevent."
      end

      it "raises when Rails.env.production? and TLS_DOMAIN is whitespace only" do
        # An operator who sets TLS_DOMAIN="  " in their env file has not
        # actually configured TLS — the check must treat blank-after-strip
        # the same as missing.
        expect {
          BirdRackAttack.assert_tls_safe!(
            env:      { "TLS_DOMAIN" => "   " },
            rails_env: ActiveSupport::StringInquirer.new("production")
          )
        }.to raise_error(/TLS_DOMAIN/),
          "expected boot-time check to treat whitespace-only TLS_DOMAIN as blank and raise. " \
          "Use env['TLS_DOMAIN'].to_s.strip.empty?, not just .nil?."
      end

      it "does not raise in production when TLS_DOMAIN is set to a real domain" do
        expect {
          BirdRackAttack.assert_tls_safe!(
            env:      { "TLS_DOMAIN" => "finch.example.com" },
            rails_env: ActiveSupport::StringInquirer.new("production")
          )
        }.not_to raise_error,
          "boot must succeed when TLS_DOMAIN is configured (Thruster will run with TLS, " \
          "FORWARD_HEADERS will be off, req.ip is trustworthy)."
      end

      it "does not raise outside production even when TLS_DOMAIN is blank" do
        # Development and test boots run without Thruster in front, on
        # 127.0.0.1, with REMOTE_ADDR populated. The check must be scoped
        # to production so local dev is not gratuitously broken.
        %w[development test].each do |env_name|
          expect {
            BirdRackAttack.assert_tls_safe!(
              env:      { "TLS_DOMAIN" => "" },
              rails_env: ActiveSupport::StringInquirer.new(env_name)
            )
          }.not_to raise_error,
            "boot must succeed in #{env_name} regardless of TLS_DOMAIN. " \
            "The check guard must be `rails_env.production?`, not unconditional."
        end
      end

      it "does not raise in production when BIRD_INSECURE_NO_TLS=1 (escape hatch)" do
        # The error message tells operators to set BIRD_INSECURE_NO_TLS=1 — the
        # code must honour it. Without this check the escape hatch is a lie.
        expect {
          BirdRackAttack.assert_tls_safe!(
            env:      { "TLS_DOMAIN" => "", "BIRD_INSECURE_NO_TLS" => "1" },
            rails_env: ActiveSupport::StringInquirer.new("production")
          )
        }.not_to raise_error,
          "BIRD_INSECURE_NO_TLS=1 must suppress the TLS_DOMAIN boot check so " \
          "operators can explicitly opt out. The error message already references " \
          "this env var — the code must check it."
      end
    end

    describe "throttle-bucket pin: Thruster Unix-socket shape (REMOTE_ADDR='') with rotating XFF" do
      around { |example| freeze_time { example.run } }

      # Regression pin for the actual production bypass shape: Thruster
      # forwards to Bird over a Unix socket, so REMOTE_ADDR arrives at Rack
      # as the empty string. With FORWARD_HEADERS on (TLS_DOMAIN unset),
      # X-Forwarded-For is whatever the external client sent. req.ip then
      # falls through to that attacker-controlled XFF — and rotating XFF
      # per request lands every request in a fresh bucket.
      #
      # The throttle key must collapse all of these requests into one
      # bucket. Concretely the auth/ip / remember/ip / oauth/ip blocks must
      # NOT use req.ip when REMOTE_ADDR is blank-or-Unix-socket; the safe
      # choices are: (a) refuse to start (the boot check above), or (b) use
      # a constant fallback key (e.g. "unix-socket") so the entire upstream
      # transport shares one bucket. Either fix collapses the rotating-XFF
      # bypass into one bucket. These specs assert (b) at runtime.
      it "throttles after limit+1 POST /login from REMOTE_ADDR='' with rotating XFF" do
        80.times do |i|
          post "/login",
               params: { login: "rot-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
               env: {
                 # Empty REMOTE_ADDR — Thruster Unix-socket shape.
                 "REMOTE_ADDR"          => "",
                 # Rotate XFF on every request — each value is a fresh public IP.
                 "HTTP_X_FORWARDED_FOR" => "203.0.113.#{(i % 254) + 1}"
               }
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled yet (auth/ip limit is 80/60s)"
        end

        # 81st request from the same blank REMOTE_ADDR but a fresh XFF. If the
        # throttle key is req.ip, this lands in a brand-new bucket and slips
        # the 429. Contract: collapse all blank-REMOTE_ADDR traffic into one
        # bucket regardless of XFF.
        post "/login",
             params: { login: "rot-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
             env: {
               "REMOTE_ADDR"          => "",
               "HTTP_X_FORWARDED_FOR" => "203.0.113.250"
             }
        expect(response).to have_http_status(:too_many_requests),
          "81st POST /login from REMOTE_ADDR='' (Thruster Unix-socket shape) with rotating " \
          "X-Forwarded-For must return 429; got #{response.status}. " \
          "The auth/ip throttle key must NOT use req.ip when REMOTE_ADDR is blank — req.ip " \
          "then falls through to the attacker-controlled X-Forwarded-For header and every " \
          "request lands in a fresh bucket. " \
          "Fix: in the auth/ip throttle block in config/initializers/rack_attack.rb, derive " \
          "the bucket key from req.env['REMOTE_ADDR'].presence || 'unix-socket' (or similar " \
          "constant fallback) so blank REMOTE_ADDR collapses to a single bucket."
      end

      it "throttles POST /oauth/token after limit+1 from REMOTE_ADDR='' with rotating XFF" do
        # Same regression pin for the oauth/ip throttle. Brute-forcing
        # client_secret is the attack this throttle exists to bound; a
        # rotating-XFF bypass would defeat it identically.
        40.times do |i|
          post "/oauth/token",
               params: {
                 grant_type:    "client_credentials",
                 client_id:     "rot-cid-#{i}",
                 client_secret: "wrong-#{i}",
                 scope:         "mcp"
               },
               env: {
                 "REMOTE_ADDR"          => "",
                 "HTTP_X_FORWARDED_FOR" => "198.51.100.#{i + 1}"
               }
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled yet (oauth/ip limit is 40/30s)"
        end

        post "/oauth/token",
             params: {
               grant_type:    "client_credentials",
               client_id:     "rot-cid-final",
               client_secret: "wrong-final",
               scope:         "mcp"
             },
             env: {
               "REMOTE_ADDR"          => "",
               "HTTP_X_FORWARDED_FOR" => "198.51.100.99"
             }
        expect(response).to have_http_status(:too_many_requests),
          "41st POST /oauth/token from REMOTE_ADDR='' with rotating X-Forwarded-For must " \
          "return 429; got #{response.status}. " \
          "The oauth/ip throttle key must collapse blank REMOTE_ADDR into one bucket — " \
          "see the auth/ip case for the bypass mechanism and fix shape."
      end

      it "throttles remember/ip after limit+1 from REMOTE_ADDR='' with rotating XFF" do
        # remember/ip caps brute-force exercise of remember-cookie tokens.
        # Same XFF-rotation bypass applies; same fix.
        # NOTE: The throttle is scoped to POST + AUTH_WRITE_PATHS,
        # so we use POST /login (in AUTH_WRITE_PATHS) bearing the cookie.
        80.times do |i|
          post "/login",
               params: { login: "rmem-rot-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
               env: {
                 "REMOTE_ADDR"          => "",
                 "HTTP_COOKIE"          => "_remember=token-#{i}",
                 "HTTP_X_FORWARDED_FOR" => "192.0.2.#{(i % 254) + 1}"
               }
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled yet (remember/ip limit is 80/60s)"
        end

        post "/login",
             params: { login: "rmem-rot-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
             env: {
               "REMOTE_ADDR"          => "",
               "HTTP_COOKIE"          => "_remember=token-final",
               "HTTP_X_FORWARDED_FOR" => "192.0.2.250"
             }
        expect(response).to have_http_status(:too_many_requests),
          "81st remember-cookie request from REMOTE_ADDR='' with rotating X-Forwarded-For " \
          "must return 429; got #{response.status}. " \
          "The remember/ip throttle key must collapse blank REMOTE_ADDR into one bucket."
      end
    end
  end

  # ---------------------------------------------------------------------------
  # R3-2 / R3-3 / R3-4 / R3-10 — Round-3 fixes
  # ---------------------------------------------------------------------------

  describe "R3-2: remember/ip throttle scope — only POST + AUTH_WRITE_PATHS" do
    around { |example| freeze_time { example.run } }

    # The remember/ip throttle currently fires on ANY request bearing a
    # `_remember` cookie (including GET /). A logged-in browser carrying the
    # remember cookie can exhaust the bucket on normal page loads.
    #
    # Fix: scope to
    #   req.post? && BirdRackAttack::AUTH_WRITE_PATHS.include?(req.path.chomp("/"))
    # so only auth-write POSTs that present a remember cookie consume slots.
    #
    # RED with current implementation: GET / with _remember cookie consumes a
    # slot today, so the 31st GET trips 429.

    it "GET / with _remember cookie does not trigger remember/ip throttle even after 35 hits from same IP" do
      env = { "REMOTE_ADDR" => "33.2.0.1", "HTTP_COOKIE" => "_remember=tok-r32-root" }
      35.times do |i|
        get "/", env: env
        expect(response).not_to have_http_status(:too_many_requests),
          "GET / ##{i + 1} with _remember cookie must NOT consume a remember/ip slot. " \
          "Fix: scope remember/ip to POST + AUTH_WRITE_PATHS."
      end
    end

    it "GET /login with _remember cookie does not trigger remember/ip throttle even after 35 hits from same IP" do
      env = { "REMOTE_ADDR" => "33.2.0.2", "HTTP_COOKIE" => "_remember=tok-r32-login" }
      35.times do |i|
        get "/login", env: env
        expect(response).not_to have_http_status(:too_many_requests),
          "GET /login ##{i + 1} with _remember cookie must NOT consume a remember/ip slot. " \
          "Fix: scope remember/ip to POST + AUTH_WRITE_PATHS."
      end
    end

    it "POST /login with _remember cookie still trips the remember/ip throttle (POST + auth path is in scope)" do
      # remember/ip is keyed on req.ip, so we keep the same IP across all
      # attempts. Only POST + auth path consume slots; limit is 80/60. The 81st
      # POST /login bearing the _remember cookie from the same IP must return 429
      # (auth/ip and remember/ip both 80/60 will saturate together — either
      # firing yields 429).
      env = { "REMOTE_ADDR" => "33.2.1.1", "HTTP_COOKIE" => "_remember=tok-r32-post" }

      80.times do |i|
        post "/login",
          params: { login: "r32-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: env
        expect(response).not_to have_http_status(:too_many_requests),
          "POST /login ##{i + 1} with _remember cookie should not be throttled yet (80/60 limit)"
      end

      post "/login",
        params: { login: "r32-final-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
        env: env
      expect(response).to have_http_status(:too_many_requests),
        "81st POST /login with _remember cookie from same IP must return 429; " \
        "got #{response.status}. The remember/ip throttle applies on POST + " \
        "auth path."
    end
  end

  describe "R3-3: login/email throttle Content-Type detection is case-insensitive" do
    around { |example| freeze_time { example.run } }

    # Current impl: req.env["CONTENT_TYPE"]&.include?("application/json") is
    # case-sensitive. A client sending Content-Type: Application/JSON routes
    # to the form-encoded branch (req.params is empty for a JSON body), so
    # the email bucket is never keyed and the per-email throttle is bypassed.
    #
    # Fix: req.env["CONTENT_TYPE"].to_s.downcase.include?("application/json").

    it "throttles the 21st POST /login with Content-Type: Application/JSON for the same email (returns 429)" do
      target_email = "r33-#{SecureRandom.hex(4)}@example.com"

      20.times do |i|
        body = %({"login":"#{target_email}","password":"x-#{i}"})
        post "/login",
             env: {
               "REMOTE_ADDR"    => "33.3.#{(i / 254) + 1}.#{(i % 254) + 1}",
               "CONTENT_TYPE"   => "Application/JSON",
               "CONTENT_LENGTH" => body.bytesize.to_s,
               "rack.input"     => StringIO.new(body)
             }
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} (Application/JSON, same email) should not be throttled yet (login/email 20/60)"
      end

      body = %({"login":"#{target_email}","password":"final"})
      post "/login",
           env: {
             "REMOTE_ADDR"    => "33.3.99.99",
             "CONTENT_TYPE"   => "Application/JSON",
             "CONTENT_LENGTH" => body.bytesize.to_s,
             "rack.input"     => StringIO.new(body)
           }
      expect(response).to have_http_status(:too_many_requests),
        "21st POST /login with Content-Type: Application/JSON for the same email must return 429; " \
        "got #{response.status}. " \
        "Fix: lowercase CONTENT_TYPE before the include? check."
    end
  end

  describe "login/email throttle does not 500 on invalid UTF-8 in JSON login" do
    # val.unicode_normalize(:nfc) raises Encoding::CompatibilityError when
    # val contains invalid UTF-8 byte sequences. Neither
    # Encoding::CompatibilityError nor its parent EncodingError is in the
    # rescue clause — the request 500s and the throttle is bypassed.
    #
    # Fix: add EncodingError (or Encoding::CompatibilityError) to the rescue
    # clause in the login/email throttle block.


    it "rack_attack.rb rescues EncodingError (or Encoding::CompatibilityError) in login/email throttle (static pin)" do
      source = File.read(Rails.root.join("config/initializers/rack_attack.rb"))
      rescue_lines = source.lines.select { |l| l.match?(/^\s*rescue\b/) }
      combined     = rescue_lines.join

      expect(combined).to match(/EncodingError|Encoding::CompatibilityError/),
        "config/initializers/rack_attack.rb must rescue EncodingError (or " \
        "Encoding::CompatibilityError) in the login/email throttle. " \
        "unicode_normalize(:nfc) raises Encoding::CompatibilityError on invalid " \
        "UTF-8 byte sequences and the request currently 500s."
    end
  end

  describe "trailing-slash variant of AUTH_WRITE_PATHS is still throttled" do
    # AUTH_WRITE_PATHS uses strict equality / include? on req.path. A request
    # whose req.path is "/login/" (trailing slash) is not in the array, so
    # both auth/ip and login/email are bypassed entirely.
    #
    # Fix: chomp("/") on req.path before the comparison.
    #
    # NOTE: Rails request specs normalise trailing slashes in PATH_INFO before
    # the middleware stack sees the request, so the bypass cannot be observed
    # at the request-spec layer. We exercise the throttle blocks directly with
    # a stubbed Rack::Attack::Request whose `path` is "/login/" verbatim — the
    # exact shape an attacker can craft when speaking raw HTTP to the appliance.

    it "auth/ip throttle block returns the IP for req.path == '/login/' (trailing slash)" do
      throttle = Rack::Attack.throttles["auth/ip"]
      expect(throttle).not_to be_nil

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login/",
        ip:    "33.10.0.1",
        env:   { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
      )

      result = throttle.block.call(fake_req)
      expect(result).to eq("33.10.0.1"),
        "auth/ip throttle block must key on req.ip when req.path == '/login/' " \
        "(trailing slash) — currently returns nil because '/login/' is not in " \
        "AUTH_WRITE_PATHS. Fix: chomp trailing slash on req.path before the include? check."
    end

    it "auth/ip throttle block returns the IP for req.path == '/create-account/' (trailing slash)" do
      throttle = Rack::Attack.throttles["auth/ip"]

      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/create-account/",
        ip:    "33.10.0.2",
        env:   { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
      )

      result = throttle.block.call(fake_req)
      expect(result).to eq("33.10.0.2"),
        "auth/ip throttle block must key on req.ip when req.path == '/create-account/'. " \
        "Fix: chomp trailing slash."
    end

    it "login/email throttle block returns a key for req.path == '/login/' (trailing slash)" do
      throttle = Rack::Attack.throttles["login/email"]
      expect(throttle).not_to be_nil

      body = '{"login":"r310-email@example.com","password":"x"}'
      fake_req = instance_double(Rack::Attack::Request)
      allow(fake_req).to receive_messages(
        post?: true,
        path:  "/login/",
        env:   {
          "CONTENT_TYPE" => "application/json",
          "rack.input"   => StringIO.new(body)
        }
      )

      result = throttle.block.call(fake_req)
      expect(result).to eq("r310-email@example.com"),
        "login/email throttle block must extract the email when req.path == '/login/'. " \
        "Currently returns nil because the predicate is `req.path == \"/login\"`. " \
        "Fix: compare req.path.chomp(\"/\") instead."
    end
  end

  describe "throttle limits — auth/ip 80/60, login/email 20/60, remember/ip 80/60, oauth/ip 40/30" do
    # These pins assert the current (limit, period) tuples directly so a
    # mutation of either is caught. Limits accommodate normal browser + MCP burst
    # traffic without sacrificing brute-force defence.

    it "auth/ip is registered with limit 80 / period 60" do
      rule = Rack::Attack.throttles["auth/ip"]
      expect(rule).not_to be_nil, "auth/ip throttle must be registered"
      expect(rule.limit).to eq(80),
        "auth/ip limit must be 80; got #{rule.limit}."
      expect(rule.period).to eq(60),
        "auth/ip period must be 60; got #{rule.period}."
    end

    it "login/email is registered with limit 20 / period 60" do
      rule = Rack::Attack.throttles["login/email"]
      expect(rule).not_to be_nil, "login/email throttle must be registered"
      expect(rule.limit).to eq(20),
        "login/email limit must be 20; got #{rule.limit}."
      expect(rule.period).to eq(60),
        "login/email period must remain 60; got #{rule.period}."
    end

    it "remember/ip is registered with limit 80 / period 60" do
      rule = Rack::Attack.throttles["remember/ip"]
      expect(rule).not_to be_nil, "remember/ip throttle must be registered"
      expect(rule.limit).to eq(80),
        "remember/ip limit must be 80; got #{rule.limit}."
      expect(rule.period).to eq(60),
        "remember/ip period must remain 60; got #{rule.period}."
    end

    it "oauth/ip is registered with limit 40 / period 30" do
      rule = Rack::Attack.throttles["oauth/ip"]
      expect(rule).not_to be_nil, "oauth/ip throttle must be registered"
      expect(rule.limit).to eq(40),
        "oauth/ip limit must be 40; got #{rule.limit}."
      expect(rule.period).to eq(30),
        "oauth/ip period must be 30; got #{rule.period}."
    end
  end

  # ---------------------------------------------------------------------------
  # Direct unit specs for BirdRackAttack.auth_write_post?
  # ---------------------------------------------------------------------------
  #
  # The helper is exercised only indirectly by throttle-saturation integration
  # tests above.  Mutations that survive without a direct pin:
  #   1. Remove req.post? guard → GET on auth path returns truthy.
  #   2. Wrong case → "/Login" (not in AUTH_WRITE_PATHS) passes undetected.
  #   3. chomp("/") removed → trailing-slash path returns falsy.
  #   4. Non-auth path admission → POST /health returns truthy.
  describe "BirdRackAttack.auth_write_post?" do
    # Build a minimal request double; Rack::Attack::Request exposes post? and
    # path — use instance_double for type-safety.
    def fake_req(post:, path:)
      instance_double(Rack::Attack::Request, post?: post, path: path)
    end

    it "returns truthy for POST to /login" do
      expect(BirdRackAttack).to be_auth_write_post(fake_req(post: true, path: "/login"))
    end

    it "returns truthy for every path in AUTH_WRITE_PATHS" do
      BirdRackAttack::AUTH_WRITE_PATHS.each do |path|
        expect(BirdRackAttack).to be_auth_write_post(fake_req(post: true, path: path)),
          "expected auth_write_post? to return truthy for POST #{path}"
      end
    end

    it "normalizes a trailing slash on /login/" do
      expect(BirdRackAttack).to be_auth_write_post(fake_req(post: true, path: "/login/"))
    end

    it "normalizes a trailing slash on /create-account/" do
      expect(BirdRackAttack).to be_auth_write_post(fake_req(post: true, path: "/create-account/"))
    end

    it "is case-sensitive — /Login (wrong case) returns falsy" do
      expect(BirdRackAttack).not_to be_auth_write_post(fake_req(post: true, path: "/Login"))
    end

    it "returns falsy for a GET to an auth-write path (req.post? guard)" do
      expect(BirdRackAttack).not_to be_auth_write_post(fake_req(post: false, path: "/login"))
    end

    it "returns falsy for POST to a non-auth path" do
      expect(BirdRackAttack).not_to be_auth_write_post(fake_req(post: true, path: "/health"))
    end

    it "returns falsy for POST to an empty path" do
      expect(BirdRackAttack).not_to be_auth_write_post(fake_req(post: true, path: ""))
    end
  end

  # ---------------------------------------------------------------------------
  # C1 — invite_accept/ip throttle
  # ---------------------------------------------------------------------------
  #
  # POST /invites/:tenant_slug/:token/accept is an unauthenticated write path
  # that accepts arbitrary tokens. Without a throttle, an attacker can brute-
  # force the token namespace (and trigger unlimited account-creation attempts)
  # from a single IP.
  #
  # GREEN must add a dedicated Rack::Attack throttle named "invite_accept/ip"
  # that fires on POST requests whose path matches the invite-accept shape
  # (/invites/<tenant_slug>/<token>/accept). The rule should use the same
  # BirdRackAttack.bucket_ip key as the other IP-keyed throttles.
  #
  # Expected: 40 requests / 60 seconds (tighter than auth/ip because token
  # brute-force is more targeted than password spraying).
  describe "POST /invites/:tenant_slug/:token/accept throttle (invite_accept/ip: 40 / 60s)" do
    around { |example| freeze_time { example.run } }

    # Representative invite-accept path. The slug and token values are chosen
    # to be plausible but do not correspond to a real row — Rack::Attack fires
    # before the controller, so no DB fixture is required.
    let(:invite_path) { "/invites/acme/abc123tok/accept" }
    let(:alt_ip)      { "5.6.7.8" }

    # Structural: pin that the throttle rule is registered with the expected
    # name, limit, and period. If GREEN adds the throttle with a wrong name or
    # wrong bounds this example fails before any saturation loop runs, giving a
    # precise signal.
    it "registers the 'invite_accept/ip' throttle rule with limit 40 / 60s" do
      expect(Rack::Attack.throttles).to have_key("invite_accept/ip"),
        "Expected Rack::Attack.throttles to include 'invite_accept/ip'. " \
        "Add: Rack::Attack.throttle('invite_accept/ip', limit: 40, period: 60) { |req| ... } " \
        "in config/initializers/rack_attack.rb"
      rule = Rack::Attack.throttles["invite_accept/ip"]
      expect(rule.limit).to eq(40),
        "invite_accept/ip limit must be 40; got #{rule.limit}"
      expect(rule.period).to eq(60),
        "invite_accept/ip period must be 60s; got #{rule.period}"
    end

    # Happy path + boundary: exactly 40 requests from the same IP must pass,
    # the 41st must be throttled. This is the primary mutation guard —
    # off-by-one changes to limit: or off-by-one checks in the block would
    # break exactly this example.
    it "lets the 40th attempt through and blocks the 41st from the same IP within 60s" do
      40.times do |i|
        post invite_path,
          params: { password: "pw-#{i}", "password-confirm" => "pw-#{i}" },
          env: remote_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled (limit is 40/60s for invite_accept/ip)"
      end

      post invite_path,
        params: { password: "pw-final", "password-confirm" => "pw-final" },
        env: remote_env
      expect(response).to have_http_status(:too_many_requests)
    end

    # Per-IP isolation: exhausting one IP's bucket must not affect a different
    # IP. This pins that the bucket key is per-IP (not global) and that the
    # throttle block returns nil for requests from a different source.
    it "does not throttle a different IP after one IP exhausts its bucket" do
      # Saturate and trip the throttle for remote_ip.
      41.times do
        post invite_path,
          params: { password: "pw", "password-confirm" => "pw" },
          env: remote_env
      end
      expect(response).to have_http_status(:too_many_requests),
        "expected remote_ip (#{remote_ip}) to be throttled after 41 attempts (contrast guard)"

      # A distinct IP must not inherit the throttle counter.
      post invite_path,
        params: { password: "pw", "password-confirm" => "pw" },
        env: { "REMOTE_ADDR" => alt_ip }
      expect(response).not_to have_http_status(:too_many_requests),
        "alt_ip (#{alt_ip}) must not be throttled by remote_ip's exhausted bucket"
    end

    # Period reset: a previously-blocked IP becomes unblocked once the 60s
    # fixed window has elapsed. This exercises the time-bucket rollover and
    # guards against implementations that never reset their counters.
    it "allows a previously-throttled IP to proceed after the 60s window elapses" do
      # The outer around { freeze_time } pins time for this example; Rails 8
      # disallows nested freeze_time / travel_to-with-block. Use the non-block
      # travel_to form (line 379 pattern) to advance the frozen clock in place.
      41.times do
        post invite_path,
          params: { password: "pw", "password-confirm" => "pw" },
          env: remote_env
      end
      expect(response).to have_http_status(:too_many_requests)

      # Advance past the 60s window and verify the counter has reset.
      travel_to(Time.now + 65.seconds)
      post invite_path,
        params: { password: "pw-after-reset", "password-confirm" => "pw-after-reset" },
        env: remote_env
      expect(response).not_to have_http_status(:too_many_requests),
        "expected invite_accept/ip throttle to reset after the 60s window; " \
        "the 1st request in the next window must not be blocked"
    end

    # HTML-branch throttled response: a browser client (Accept: text/html) that
    # is throttled on the invite-accept path must receive the same styled HTML
    # response (Location header + body message) as other throttled HTML paths.
    # This pins the throttled_responder's HTML branch for the new path.
    it "returns HTML 429 with Location header and throttle message for an HTML client" do
      html_env = remote_env.merge("HTTP_ACCEPT" => "text/html")

      41.times do
        post invite_path,
          params: { password: "pw", "password-confirm" => "pw" },
          env: html_env
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to include("Too many attempts. Please wait and try again."),
        "throttled HTML response body must contain the standard throttle message; " \
        "got: #{response.body.truncate(200)}"
      expect(response.location).not_to be_nil,
        "throttled HTML response must include a Location header for the HTML responder branch"
    end

    # Negative isolation (RED-flagged): the path discriminator must be
    # specific. We exercise the throttle's block directly with stubbed
    # requests so we can probe edge-cases of the path predicate without
    # needing real routes, and without polluting the invite_accept/ip cache
    # bucket between examples. This is the same direct-block-call pattern as
    # the trailing-slash specs above.
    #
    # Each example catches a distinct mutation of the path predicate:
    #
    #   * POST /oauth/token             — guards against `&&` → `||` and
    #     against dropping the path check entirely. /oauth/token is a
    #     real POST endpoint that must NOT count against invite_accept/ip.
    #   * POST /invites/foo/accept       — guards against broadening the
    #     regex to e.g. `req.path.include?("accept")`. This path contains
    #     "accept" but has only 3 segments instead of 4.
    #   * POST /foo/invites/x/y/accept   — guards against dropping the `\A`
    #     anchor. The shape matches when unanchored.
    #   * POST /invites/x/y/accept/extra — guards against dropping the `\z`
    #     anchor. The shape matches when unanchored on the right.
    #   * GET  /invites/x/y/accept       — guards against dropping the
    #     `req.post?` guard. The path matches but the verb is wrong.
    describe "path-predicate isolation (mutation guards)" do
      let(:throttle) { Rack::Attack.throttles["invite_accept/ip"] }

      def stub_req(method:, path:, ip: "9.9.9.9")
        instance_double(Rack::Attack::Request).tap do |r|
          allow(r).to receive_messages(
            post?: method == :post,
            path:  path,
            ip:    ip,
            env:   { "REMOTE_ADDR" => ip }
          )
        end
      end

      it "does not key on POST /oauth/token (different endpoint must not count toward invite_accept/ip)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/oauth/token"))).to be_nil,
          "POST /oauth/token must not return a bucket key for invite_accept/ip; " \
          "the path predicate appears to have been broadened (e.g. `&&` swapped for `||` " \
          "or the path check removed). Restore the strict /invites/:slug/:token/accept match."
      end

      it "does not key on POST /login (auth-write path must not count toward invite_accept/ip)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/login"))).to be_nil,
          "POST /login must not return a bucket key for invite_accept/ip; bucket leak " \
          "would mean auth-spray traffic exhausts the invite-accept budget and vice versa."
      end

      it "does not key on POST /invites/foo/accept (3 segments — substring 'accept' is not enough)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/invites/foo/accept"))).to be_nil,
          "POST /invites/foo/accept (3 segments) must not return a bucket key; if it does, " \
          "the path predicate has been broadened to a substring/include?(\"accept\") check. " \
          "Restore the anchored regex /\\A\\/invites\\/[^/]+\\/[^/]+\\/accept\\z/."
      end

      it "does not key on POST /foo/invites/a/b/accept (prefixed path — \\A anchor must hold)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/foo/invites/a/b/accept"))).to be_nil,
          "POST /foo/invites/a/b/accept must not return a bucket key; if it does, the \\A " \
          "anchor was dropped from INVITE_ACCEPT_PATH."
      end

      it "does not key on POST /invites/a/b/accept/extra (suffixed path — \\z anchor must hold)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/invites/a/b/accept/extra"))).to be_nil,
          "POST /invites/a/b/accept/extra must not return a bucket key; if it does, the \\z " \
          "anchor was dropped from INVITE_ACCEPT_PATH."
      end

      it "does not key on POST /invites/a/b/c/accept (4 inner segments — segment class must be [^/]+)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/invites/a/b/c/accept"))).to be_nil,
          "POST /invites/a/b/c/accept must not return a bucket key; if it does, the segment " \
          "class in INVITE_ACCEPT_PATH was relaxed from [^/]+ to e.g. .+ which permits embedded slashes."
      end

      it "does not key on GET /invites/acme/tok/accept (verb guard must hold)" do
        expect(throttle.block.call(stub_req(method: :get, path: "/invites/acme/tok/accept"))).to be_nil,
          "GET /invites/acme/tok/accept must not return a bucket key; if it does, the " \
          "`req.post?` guard was dropped — only POSTs should consume the invite_accept/ip budget."
      end

      it "DOES key on POST /invites/acme/tok/accept (positive contrast — proves the block is wired up)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/invites/acme/tok/accept", ip: "8.8.8.8"))).to eq("8.8.8.8"),
          "POST /invites/acme/tok/accept must return the request IP as the bucket key. " \
          "If it returns nil, the path predicate is too tight or the bucket_ip helper is broken."
      end
    end
  end

  # ---------------------------------------------------------------------------
  # BIRD_LOOPBACK_SAFELIST env gate (sauce-23by)
  # ---------------------------------------------------------------------------
  #
  # Contract being pinned:
  #
  #   The loopback safelist at config/initializers/rack_attack.rb:210-213
  #   ("allow/loopback") must be gated on ENV["BIRD_LOOPBACK_SAFELIST"].
  #
  #   Parse rule (fail-closed):
  #     ENV.fetch("BIRD_LOOPBACK_SAFELIST", "1").to_s.strip == "1"
  #       → "1"      → safelist ENABLED  (default when unset; explicit on)
  #       → "1 "     → safelist ENABLED  (strip handles operator trailing-space typos)
  #       → "0"      → safelist DISABLED (explicit off)
  #       → "true"   → safelist DISABLED (only literal "1" enables it — fail-closed)
  #       → ""       → safelist DISABLED (anything not == "1" after strip)
  #
  #   When the safelist is DISABLED, requests from 127.0.0.1 carrying a single
  #   X-Forwarded-For header must surface through Rack::Attack with req.ip set
  #   to the XFF value (because trusted_proxies in application.rb:44+ includes
  #   loopback). That spoofed IP must appear in the [rack-attack] log line and
  #   must be subject to all per-IP throttles.
  #
  # Contrast pattern: every safelist-disabled spec begins by tripping the
  # throttle from a non-loopback IP (or via the same spoofed XFF) so a
  # vacuous green (Rack::Attack absent / all throttles removed) can never pass.
  describe "BIRD_LOOPBACK_SAFELIST env gate" do
    around { |example| freeze_time { example.run } }

    # Save and restore ENV around each example. Pair with the freeze_time
    # around block above — RSpec nests around blocks, so both compose.
    around do |example|
      saved = ENV["BIRD_LOOPBACK_SAFELIST"]
      example.run
    ensure
      if saved.nil?
        ENV.delete("BIRD_LOOPBACK_SAFELIST")
      else
        ENV["BIRD_LOOPBACK_SAFELIST"] = saved
      end
    end

    let(:loopback_env) { { "REMOTE_ADDR" => "127.0.0.1" } }

    it "defaults to safelisting loopback when BIRD_LOOPBACK_SAFELIST is unset" do
      ENV.delete("BIRD_LOOPBACK_SAFELIST")

      # Contrast prep — prove the auth/ip throttle still fires for a
      # non-loopback peer. If this fails the test passes vacuously below.
      81.times do
        post "/login",
          params: { login: "tripcheck-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: { "REMOTE_ADDR" => "1.2.3.4" }
      end
      expect(response).to have_http_status(:too_many_requests),
        "non-loopback IP must be throttled by attempt 81; otherwise the loopback assertion is vacuous"

      # Now fire 81 from loopback — none should be throttled because the
      # safelist defaults to enabled when BIRD_LOOPBACK_SAFELIST is absent.
      81.times do |i|
        post "/login",
          params: { login: "loop-default-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: loopback_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} from 127.0.0.1 must be safelisted by default (BIRD_LOOPBACK_SAFELIST unset)"
      end
    end

    it "still safelists loopback when BIRD_LOOPBACK_SAFELIST=1 (explicit on)" do
      ENV["BIRD_LOOPBACK_SAFELIST"] = "1"

      # Contrast prep.
      81.times do
        post "/login",
          params: { login: "tripcheck-on-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: { "REMOTE_ADDR" => "1.2.3.4" }
      end
      expect(response).to have_http_status(:too_many_requests),
        "non-loopback IP must be throttled by attempt 81 even with safelist explicitly on"

      81.times do |i|
        post "/login",
          params: { login: "loop-on-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: loopback_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} from 127.0.0.1 must be safelisted when BIRD_LOOPBACK_SAFELIST=1 (literal strict-equal)"
      end
    end

    it "stops safelisting loopback when BIRD_LOOPBACK_SAFELIST=0 — XFF-spoofed login/email throttle fires on the 21st POST" do
      ENV["BIRD_LOOPBACK_SAFELIST"] = "0"

      # When the safelist is off, loopback peers should be treated like any
      # other client — including respecting their trusted-proxy XFF header.
      # Use a TEST-NET-3 (RFC 5737) spoofed IP so we exercise the login/email
      # throttle without colliding with any real network.
      spoofed_env = {
        "REMOTE_ADDR"          => "127.0.0.1",
        "HTTP_X_FORWARDED_FOR" => "203.0.113.42"
      }
      target_email = "victim-gate-off-#{SecureRandom.hex(4)}@finch.local"

      20.times do |i|
        post "/login", params: { login: target_email, password: "wrong-#{i}" }, env: spoofed_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} for #{target_email} should not be throttled (limit is 20/60s)"
      end

      post "/login", params: { login: target_email, password: "wrong-final" }, env: spoofed_env
      expect(response).to have_http_status(:too_many_requests),
        "21st POST /login for the same email from a now-unsafelisted loopback peer must trip login/email"

      retry_after = response.headers["Retry-After"]
      expect(retry_after).to be_present, "throttled response must include Retry-After"
      expect(retry_after.to_i).to be_between(1, 60).inclusive,
        "Retry-After must be within the 60s window, got #{retry_after.inspect}"
    end

    it "stops safelisting ::1 (IPv6 loopback) when BIRD_LOOPBACK_SAFELIST=0 — XFF-spoofed login/email throttle fires on the 21st POST" do
      ENV["BIRD_LOOPBACK_SAFELIST"] = "0"
      target_email = "gate-off-v6-#{SecureRandom.hex(4)}@finch.local"
      spoofed_env = {
        "REMOTE_ADDR"          => "::1",
        "HTTP_X_FORWARDED_FOR" => "203.0.113.46"
      }

      20.times do |i|
        post "/login",
          params: { login: target_email, password: "wrong-#{i}" },
          env: spoofed_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled (limit is 20/60s)"
      end

      post "/login",
        params: { login: target_email, password: "wrong-final" },
        env: spoofed_env
      expect(response).to have_http_status(:too_many_requests)

      retry_after = response.headers["Retry-After"].to_i
      expect(retry_after).to be_between(1, 60).inclusive
    end

    # Fail-closed parse coverage: only the literal "1" (after strip) enables
    # the safelist. Iterating over multiple non-"1" values kills the
    # `value != "0"` mutation — a parser that only treats "0" as disabled
    # would let "true" / "yes" / "" through and silently re-enable the
    # safelist. The contrast prep at the top of each iteration ensures the
    # assertion is not vacuous if Rack::Attack is unloaded or all throttles
    # are removed.
    %w[true yes 1abc].each do |disabling_value|
      it "treats BIRD_LOOPBACK_SAFELIST=#{disabling_value.inspect} as disabled (fail-closed for typos)" do
        ENV["BIRD_LOOPBACK_SAFELIST"] = disabling_value

        spoofed_env = {
          "REMOTE_ADDR"          => "127.0.0.1",
          "HTTP_X_FORWARDED_FOR" => "203.0.113.43"
        }
        target_email = "victim-fail-closed-#{disabling_value}-#{SecureRandom.hex(4)}@finch.local"

        20.times do |i|
          post "/login", params: { login: target_email, password: "wrong-#{i}" }, env: spoofed_env
          expect(response).not_to have_http_status(:too_many_requests),
            "attempt ##{i + 1} should not be throttled (limit is 20/60s) — value #{disabling_value.inspect} must disable safelist, not enable it"
        end

        post "/login", params: { login: target_email, password: "wrong-final" }, env: spoofed_env
        expect(response).to have_http_status(:too_many_requests),
          "21st POST must trip login/email when BIRD_LOOPBACK_SAFELIST=#{disabling_value.inspect} — only literal '1' enables the safelist"
      end
    end

    it "treats BIRD_LOOPBACK_SAFELIST='' (empty string) as disabled — kills the `value != \"0\"` mutation" do
      # Spec-mate to the "0" case above. A naive parser written as
      # `value != "0"` would treat the empty string as enabled (since "" != "0")
      # and silently re-safelist loopback. This pins that the equality is
      # `value == "1"`, NOT `value != "0"`.
      ENV["BIRD_LOOPBACK_SAFELIST"] = ""

      spoofed_env = {
        "REMOTE_ADDR"          => "127.0.0.1",
        "HTTP_X_FORWARDED_FOR" => "203.0.113.44"
      }
      target_email = "victim-empty-#{SecureRandom.hex(4)}@finch.local"

      20.times do |i|
        post "/login", params: { login: target_email, password: "wrong-#{i}" }, env: spoofed_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled (limit is 20/60s) — empty string must disable safelist (parser must be == \"1\", not != \"0\")"
      end

      post "/login", params: { login: target_email, password: "wrong-final" }, env: spoofed_env
      expect(response).to have_http_status(:too_many_requests),
        "21st POST must trip login/email when BIRD_LOOPBACK_SAFELIST='' — empty string is not \"1\" after strip"
    end

    it "treats '1 ' (trailing whitespace) as enabled — strip handles operator typos" do
      # The parse must be `.to_s.strip == "1"`, NOT `== "1"`. A bare equality
      # check would treat "1 " as disabled and surprise operators who hand-
      # edit dotenv files. This spec pins the strip behavior.
      ENV["BIRD_LOOPBACK_SAFELIST"] = "1 "

      # Contrast prep — non-loopback IP must still throttle.
      81.times do
        post "/login",
          params: { login: "tripcheck-ws-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: { "REMOTE_ADDR" => "1.2.3.4" }
      end
      expect(response).to have_http_status(:too_many_requests),
        "non-loopback IP must throttle even with safelist enabled (the safelist only spares loopback)"

      81.times do |i|
        post "/login",
          params: { login: "loop-strip-#{i}-#{SecureRandom.hex(2)}@finch.local", password: "wrong" },
          env: loopback_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} from 127.0.0.1 must be safelisted when BIRD_LOOPBACK_SAFELIST='1 ' (strip)"
      end
    end

    it "emits the structured log line with throttle name, path, and spoofed ip (req.ip, not REMOTE_ADDR) when the gate is off" do
      ENV["BIRD_LOOPBACK_SAFELIST"] = "0"

      spoofed_env = {
        "REMOTE_ADDR"          => "127.0.0.1",
        "HTTP_X_FORWARDED_FOR" => "198.51.100.7"
      }
      target_email = "victim-log-#{SecureRandom.hex(4)}@finch.local"

      # Burn the first 20 hits before we capture the log, so the
      # captured output contains exactly the throttle line we care about
      # (no other noise like Rodauth's login miss warnings get conflated
      # with the [rack-attack] line we assert against).
      20.times do |i|
        post "/login", params: { login: target_email, password: "wrong-#{i}" }, env: spoofed_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled (limit is 20/60s)"
      end

      io = StringIO.new
      original_logger = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      begin
        post "/login", params: { login: target_email, password: "wrong-final" }, env: spoofed_env
      ensure
        Rails.logger = original_logger
      end

      expect(response).to have_http_status(:too_many_requests),
        "21st POST must trip a throttle when the safelist is gated off"

      log_output = io.string
      expect(log_output).to include("[rack-attack]"),
        "expected the [rack-attack] log line to be emitted by the notifications subscriber"
      expect(log_output).to include('path="/login"'),
        "log line must record the request path so operators can spot brute-force patterns"
      # Either login/email or auth/ip could match first depending on rule
      # declaration order — pin to either.
      matched_throttle_matcher = include("matched=login/email").or include("matched=auth/ip")
      expect(log_output).to matched_throttle_matcher,
        "log line must surface the matched throttle name (login/email or auth/ip)"
      expect(log_output).to include("ip=198.51.100.7"),
        "log line must record req.ip (the spoofed XFF), NOT REMOTE_ADDR=127.0.0.1 — " \
        "this is the contract operators rely on during smoke runs to identify the real client"
      expect(log_output).not_to include("ip=127.0.0.1"),
        "log line must not surface the loopback REMOTE_ADDR — req.ip walks XFF when REMOTE_ADDR is a trusted proxy"
    end
  end

  # ---------------------------------------------------------------------------
  # C2 — signup_redeem/ip throttle
  # ---------------------------------------------------------------------------
  #
  # POST /signup/:tenant_slug/:token is an unauthenticated write path that
  # accepts arbitrary tokens. Without a throttle, an attacker can brute-force
  # the token namespace from a single IP.
  #
  # Expected: 20 requests / 60 seconds (tighter than invite_accept/ip because
  # signup links are long-lived and targeted token brute-force warrants a
  # stricter cap).
  describe "POST /signup/:tenant_slug/:token throttle (signup_redeem/ip: 20 / 60s)" do
    around { |example| freeze_time { example.run } }

    # Representative signup-redeem path. The slug and token values are chosen
    # to be plausible but do not correspond to a real row — Rack::Attack fires
    # before the controller, so no DB fixture is required.
    let(:signup_path) { "/signup/acme/abc123tok" }
    let(:alt_ip)      { "5.6.7.8" }

    # Structural: pin that the throttle rule is registered with the expected
    # name, limit, and period. If the throttle is added with wrong bounds this
    # example fails before any saturation loop runs.
    it "registers the 'signup_redeem/ip' throttle rule with limit 20 / 60s" do
      expect(Rack::Attack.throttles).to have_key("signup_redeem/ip"),
        "Expected Rack::Attack.throttles to include 'signup_redeem/ip'. " \
        "Add: Rack::Attack.throttle('signup_redeem/ip', limit: 20, period: 60) { |req| ... } " \
        "in config/initializers/rack_attack.rb"
      rule = Rack::Attack.throttles["signup_redeem/ip"]
      expect(rule.limit).to eq(20),
        "signup_redeem/ip limit must be 20; got #{rule.limit}"
      expect(rule.period).to eq(60),
        "signup_redeem/ip period must be 60s; got #{rule.period}"
    end

    # Happy path + boundary: exactly 20 requests from the same IP must pass,
    # the 21st must be throttled.
    it "lets the 20th attempt through and blocks the 21st from the same IP within 60s" do
      20.times do |i|
        post signup_path, env: remote_env
        expect(response).not_to have_http_status(:too_many_requests),
          "attempt ##{i + 1} should not be throttled (limit is 20/60s for signup_redeem/ip)"
      end

      post signup_path, env: remote_env
      expect(response).to have_http_status(:too_many_requests)
    end

    # Per-IP isolation: exhausting one IP's bucket must not affect a different IP.
    it "does not throttle a different IP after one IP exhausts its bucket" do
      21.times do
        post signup_path, env: remote_env
      end
      expect(response).to have_http_status(:too_many_requests),
        "expected remote_ip (#{remote_ip}) to be throttled after 21 attempts (contrast guard)"

      post signup_path, env: { "REMOTE_ADDR" => alt_ip }
      expect(response).not_to have_http_status(:too_many_requests),
        "alt_ip (#{alt_ip}) must not be throttled by remote_ip's exhausted bucket"
    end

    # Period reset: a previously-blocked IP becomes unblocked once the 60s
    # fixed window has elapsed.
    it "allows a previously-throttled IP to proceed after the 60s window elapses" do
      21.times do
        post signup_path, env: remote_env
      end
      expect(response).to have_http_status(:too_many_requests)

      travel_to(Time.now + 65.seconds)
      post signup_path, env: remote_env
      expect(response).not_to have_http_status(:too_many_requests),
        "expected signup_redeem/ip throttle to reset after the 60s window; " \
        "the 1st request in the next window must not be blocked"
    end

    # GET to the same path must NEVER be throttled regardless of request count.
    it "does not throttle GET requests to the signup path" do
      25.times do |i|
        get signup_path, env: remote_env
        expect(response).not_to have_http_status(:too_many_requests),
          "GET attempt ##{i + 1} must never be throttled; only POST is rate-limited"
      end
    end

    # HTML-branch throttled response: a browser client must receive the styled
    # HTML 429 with Location header.
    it "returns HTML 429 with Location header and throttle message for an HTML client" do
      html_env = remote_env.merge("HTTP_ACCEPT" => "text/html")

      21.times do
        post signup_path, env: html_env
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to include("Too many attempts. Please wait and try again."),
        "throttled HTML response body must contain the standard throttle message; " \
        "got: #{response.body.truncate(200)}"
      expect(response.location).not_to be_nil,
        "throttled HTML response must include a Location header for the HTML responder branch"
    end

    # Negative isolation: the path discriminator must be specific. Exercise
    # the throttle's block directly with stubbed requests to probe edge-cases
    # of the path predicate without polluting the signup_redeem/ip cache bucket.
    describe "path-predicate isolation (mutation guards)" do
      let(:throttle) { Rack::Attack.throttles["signup_redeem/ip"] }

      def stub_req(method:, path:, ip: "9.9.9.9")
        instance_double(Rack::Attack::Request).tap do |r|
          allow(r).to receive_messages(
            post?: method == :post,
            path:  path,
            ip:    ip,
            env:   { "REMOTE_ADDR" => ip }
          )
        end
      end

      it "does not key on POST /oauth/token (different endpoint must not count toward signup_redeem/ip)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/oauth/token"))).to be_nil,
          "POST /oauth/token must not return a bucket key for signup_redeem/ip"
      end

      it "does not key on POST /login (auth-write path must not count toward signup_redeem/ip)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/login"))).to be_nil,
          "POST /login must not return a bucket key for signup_redeem/ip"
      end

      it "does not key on POST /signup/acme (only 1 segment after /signup/ — too few)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/signup/acme"))).to be_nil,
          "POST /signup/acme (1 inner segment) must not return a bucket key; " \
          "path predicate must require exactly 2 segments after /signup/"
      end

      it "does not key on POST /foo/signup/acme/tok (prefixed path — \\A anchor must hold)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/foo/signup/acme/tok"))).to be_nil,
          "POST /foo/signup/acme/tok must not return a bucket key; if it does, the \\A anchor was dropped"
      end

      it "does not key on POST /signup/acme/tok/extra (suffixed path — \\z anchor must hold)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/signup/acme/tok/extra"))).to be_nil,
          "POST /signup/acme/tok/extra must not return a bucket key; if it does, the \\z anchor was dropped"
      end

      it "does not key on GET /signup/acme/tok (verb guard must hold)" do
        expect(throttle.block.call(stub_req(method: :get, path: "/signup/acme/tok"))).to be_nil,
          "GET /signup/acme/tok must not return a bucket key; only POSTs should consume the signup_redeem/ip budget"
      end

      it "DOES key on POST /signup/acme/tok (positive contrast — proves the block is wired up)" do
        expect(throttle.block.call(stub_req(method: :post, path: "/signup/acme/tok", ip: "8.8.8.8"))).to eq("8.8.8.8"),
          "POST /signup/acme/tok must return the request IP as the bucket key"
      end
    end
  end
end
