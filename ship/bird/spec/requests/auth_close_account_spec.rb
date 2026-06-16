# frozen_string_literal: true

require "rails_helper"

# rodauth's close_account confirmation param is "password" (current password).
# The account row is NOT deleted — status flips to :closed and password_hash is nulled.
RSpec.describe "Browser close-account (RodauthBrowser config)", type: :request do
  include FinchTenantSetup

  let(:account_password) { "close-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: account_password) }

  describe "POST /close-account while logged in" do
    before do
      post "/login", params: { login: account.email, password: account_password }
    end

    it "marks the account as :closed" do
      post "/close-account", params: { "password" => account_password }
      expect(account.reload.status).to eq("closed")
    end

    it "responds with 302 (redirect on success)" do
      post "/close-account", params: { "password" => account_password }
      expect(response).to have_http_status(:found)
    end

    it "subsequent login attempts re-render the login form (do NOT 302 to /projects)" do
      post "/close-account", params: { "password" => account_password }
      post "/login", params: { login: account.email, password: account_password }
      # The closed-account login must not 302 to /projects. The login form is
      # re-rendered (status 422 with rodauth defaults) — assert positively
      # by inspecting the form re-render rather than just !redirect.
      expect(response.body).to include('name="login"')
      expect(response.location.to_s).not_to end_with("/projects")
    end

    # Pins the ordering contract: rodauth's clear_session runs after our
    # after_close_account hook, so the submitting session is immediately
    # invalidated. A rodauth upgrade that reorders this chain would otherwise
    # leave a closed-account session able to read /projects.
    it "the still-active session can no longer reach an authenticated route" do
      post "/close-account", params: { "password" => account_password }
      get "/projects"
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to match(%r{/login})
    end

    # Negative-path coverage: submitting close-account with an incorrect
    # current password must be rejected. The 422 status mirrors the rest of
    # the rodauth form failure surface (login_error_status / invalid_password_
    # error_status). The account row must remain :verified — a regression
    # that closed accounts on bad-password input would silently destroy
    # working accounts the moment a stale tab/refresh resubmitted.
    context "with the wrong confirmation password" do
      it "responds with 422 Unprocessable Entity" do
        post "/close-account", params: { "password" => "wrong-#{SecureRandom.hex(4)}" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT mark the account as :closed (status remains :verified)" do
        post "/close-account", params: { "password" => "wrong-#{SecureRandom.hex(4)}" }
        expect(account.reload.status).to eq("verified")
      end
    end
  end
end
