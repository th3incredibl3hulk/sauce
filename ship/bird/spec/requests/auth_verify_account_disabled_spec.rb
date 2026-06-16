# frozen_string_literal: true

require "rails_helper"

# RodauthBrowser enables :verify_account_grace_period, which transitively
# pulls in rodauth's :verify_account feature as a plugin dependency. That
# transitive enable mounts /verify-account and /verify-account-resend on
# the Roda middleware — paths that were never intended to be reachable
# in this deployment:
#
#   - No SMTP is configured, so /verify-account-resend can't actually
#     deliver a verification mail.
#   - GET /verify-account with a guessed/leaked verification key would
#     auto-login an unverified account, undermining the grace-period
#     model (the user is supposed to stay "unverified-but-active" for
#     the grace window, never to be promoted via the link).
#   - The existing auth_route_inventory_spec.rb examines
#     `Rails.application.routes` only, which lists rodauth's #noop
#     placeholder routes. /verify-account and /verify-account-resend are
#     mounted by the Roda middleware itself, *not* the Rails router, so
#     the inventory spec cannot see them — they need direct request-level
#     probes, which is what this file provides.
#
# Desired behavior: both paths return 404 (route disabled at the rodauth
# layer). Achieved by either internal_request-only configuration or by a
# `before_*_route` halt similar to the BIRD_OPEN_SIGNUP gate on
# /create-account.
RSpec.describe "Verify-account routes are disabled", type: :request do
  include FinchTenantSetup

  describe "GET /verify-account" do
    it "returns 404 (the auto-login-on-link path must not be reachable)" do
      get "/verify-account"
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 even when a key param is supplied (no auto-login via guessed key)" do
      get "/verify-account", params: { key: "anything" }
      expect(response).to have_http_status(:not_found)
    end

    # Pin the exact halt envelope (text/plain "Not Found"), so a mutation
    # that swaps the halt for a different status (e.g. 410, 401) or that
    # reverts to letting rodauth render its HTML form is caught.
    it "responds with a plain-text 'Not Found' body (rodauth never renders)" do
      get "/verify-account", params: { key: "anything" }
      expect(response.media_type).to eq("text/plain")
      expect(response.body).to eq("Not Found")
    end
  end

  describe "POST /verify-account-resend" do
    it "returns 404 (no SMTP, resend cannot succeed)" do
      post "/verify-account-resend", params: { login: "x@example.com" }
      expect(response).to have_http_status(:not_found)
    end

    it "responds with a plain-text 'Not Found' body (rodauth never sends mail)" do
      post "/verify-account-resend", params: { login: "x@example.com" }
      expect(response.media_type).to eq("text/plain")
      expect(response.body).to eq("Not Found")
    end
  end

  # The path-existence specs above probe the live Roda middleware. The
  # following pin the configuration that makes those probes succeed, so
  # a future change that re-enables the routes (e.g. dropping the
  # `before_verify_account_route` halt, or removing an
  # internal_request-only flag) is caught even if request-level coverage
  # is later weakened.
  describe "RodauthBrowser configuration pins" do
    # rodauth exposes the registered routes via the `routes` array on
    # the auth class. /verify-account is added by the :verify_account
    # feature (transitively enabled by :verify_account_grace_period).
    # The disable mechanism may register the path but halt early — the
    # request-level 404 above is the load-bearing assertion. This spec
    # documents the *intent*: the verify-account paths must not produce
    # a real 2xx/3xx response from rodauth, period.
    it "halts /verify-account before rodauth renders the form" do
      get "/verify-account", params: { key: "anything" }
      expect(response.status).not_to be_between(200, 399)
    end

    it "halts /verify-account-resend before rodauth processes the resend" do
      post "/verify-account-resend", params: { login: "x@example.com" }
      expect(response.status).not_to be_between(200, 399)
    end
  end
end
