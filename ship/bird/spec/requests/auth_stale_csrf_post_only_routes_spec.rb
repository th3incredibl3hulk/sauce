# frozen_string_literal: true

require "rails_helper"

# Stale-CSRF on POST-only rodauth routes (logout, close-account).
#
# `RodauthBrowser#check_csrf` rescues ActionController::InvalidAuthenticity-
# Token and redirects to `request.path` — i.e. the GET of the same path.
# That works for /login, /create-account, and /change-password (which
# render forms on GET), but it is a bug for the POST-only routes:
#
#   - `:logout` only registers POST /logout — there is no GET /logout
#     handler, so the redirect lands on a 404 (or worse: a stale flash
#     attached to a page rodauth no longer renders).
#   - `:close_account` only registers POST /close-account — same problem.
#
# Desired behavior: when stale-CSRF fires on a route that has no GET
# counterpart, redirect to `/login` instead. There's no sensible form to
# re-render, and bouncing the user to the login screen is the least
# surprising UX (and is consistent with the close_account_redirect /
# logout_redirect destinations rodauth uses on success).
#
# NOTE: There is partial pre-existing coverage in
# spec/requests/auth_stale_csrf_spec.rb that asserts the *current* (broken)
# redirect — to `/logout` and `/close-account`. Those examples conflict
# with this contract and must be removed during the GREEN pass.
RSpec.describe "Stale CSRF on POST-only rodauth routes", type: :request do
  include FinchTenantSetup

  around do |example|
    saved = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = saved
  end

  describe "POST /logout with a stale authenticity_token" do
    it "redirects to /login (not back to /logout, which has no GET handler)" do
      post "/logout", params: { authenticity_token: "stale" }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/login")
    end

    it "does not redirect to /logout (the broken redirect-to-self destination)" do
      post "/logout", params: { authenticity_token: "stale" }
      expect(response.location.to_s).not_to end_with("/logout")
    end
  end

  describe "POST /close-account with a stale authenticity_token" do
    it "redirects to /login (not back to /close-account, which 404s on GET)" do
      post "/close-account", params: {
        password: "any", authenticity_token: "stale"
      }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/login")
    end

    it "does not redirect to /close-account (the broken redirect-to-self destination)" do
      post "/close-account", params: {
        password: "any", authenticity_token: "stale"
      }
      expect(response.location.to_s).not_to end_with("/close-account")
    end

    it "the redirect target renders successfully (no 404, no further redirect chain)" do
      post "/close-account", params: {
        password: "any", authenticity_token: "stale"
      }
      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it "flashes the session-expired message verbatim after the redirect" do
      post "/close-account", params: {
        password: "any", authenticity_token: "stale"
      }
      follow_redirect!
      # Pin the exact message so a mutation that weakens the wording
      # passes this spec only if it preserves the full constant.
      expect(response.body).to include(ApplicationController::SESSION_EXPIRED_MSG)
    end
  end
end
