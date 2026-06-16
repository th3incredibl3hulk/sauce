# frozen_string_literal: true

require "rails_helper"

# Stale CSRF token on rodauth form POSTs.
#
# When a user hits browser-back and resubmits a stale auth form, or
# reopens an old tab and submits, rodauth's `check_csrf` raises
# ActionController::InvalidAuthenticityToken from inside the Roda
# middleware — before any Rails action runs, so ApplicationController's
# `rescue_from` does NOT catch it. Without explicit handling this
# escapes as a raw Rails 500 page (debug stack in dev, generic 500 in
# prod).
#
# RodauthBrowser overrides `check_csrf` to rescue the exception and
# redirect to the same form's GET with a friendly flash; the GET render
# mints a fresh CSRF token, so a real attacker can't bypass the check
# — they just hit the same redirect.
RSpec.describe "Stale CSRF on rodauth form POST", type: :request do
  include FinchTenantSetup

  around do |example|
    saved = ActionController::Base.allow_forgery_protection
    begin
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end
  end

  describe "POST /login with a stale authenticity_token" do
    it "redirects to GET /login (does not 500)" do
      post "/login", params: {
        login: "x@example.com", password: "y", authenticity_token: "stale"
      }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/login")
    end

    it "flashes the session-expired message verbatim after the redirect" do
      post "/login", params: {
        login: "x@example.com", password: "y", authenticity_token: "stale"
      }
      follow_redirect!
      # Pin the exact message so a mutation that weakens the wording
      # (drops the "please try again", capitalizes differently, swaps
      # em-dash for hyphen) fails this spec.
      expect(response.body).to include(ApplicationController::SESSION_EXPIRED_MSG)
    end
  end

  describe "POST /create-account with a stale authenticity_token" do
    around do |example|
      saved_signup = ENV["BIRD_OPEN_SIGNUP"]
      ENV["BIRD_OPEN_SIGNUP"] = "1"
      example.run
    ensure
      ENV["BIRD_OPEN_SIGNUP"] = saved_signup
    end

    it "redirects to GET /create-account (does not 500)" do
      post "/create-account", params: {
        login: "y@example.com", password: "z", "password-confirm": "z",
        authenticity_token: "stale"
      }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/create-account")
    end
  end

  # The check_csrf override covers every rodauth POST uniformly. Pin
  # per-endpoint so a future rodauth upgrade that narrows or scopes the
  # override would regress to raw 500s on /change-password, etc.
  # rodauth checks CSRF before action dispatch — no sign-in needed.
  #
  # NOTE: POST-only routes (/logout, /close-account) redirect to /login
  # on stale-CSRF — see auth_stale_csrf_post_only_routes_spec.rb. Those
  # endpoints have no GET handler so redirecting to `request.path` would
  # 404.
  describe "POST /change-password with a stale authenticity_token" do
    it "redirects to GET /change-password (does not 500)" do
      post "/change-password", params: {
        password: "any", "new-password": "any", authenticity_token: "stale"
      }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/change-password")
    end
  end

  # The check_csrf override needs to fire on BOTH "wrong token" and
  # "no token at all" — the underlying ActionController::InvalidAuth-
  # enticityToken is raised in either case. A regression that narrowed
  # the rescue (e.g. only catching specific subclasses, or only
  # treating present-but-bad tokens as recoverable) would surface as
  # a raw 500 here even though the stale-token path stays green.
  describe "POST /login with the authenticity_token param entirely absent" do
    it "is handled cleanly (redirect or 422, not a 500)" do
      post "/login", params: { login: "x@example.com", password: "y" }
      expect(response.status).to be < 500
      expect(response.status).to be_in([ 302, 422 ])
    end

    it "does not surface a 500 to the browser" do
      post "/login", params: { login: "x@example.com", password: "y" }
      expect(response.status).not_to eq(500)
    end
  end
end
