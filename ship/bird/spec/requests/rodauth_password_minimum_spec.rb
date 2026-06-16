# frozen_string_literal: true

require "rails_helper"

# sauce-qome C7 — MED #14: Rodauth web routes must enforce a 12-character
# password minimum at the Rodauth layer, not just via the AR model validator.
#
# Target route: POST /change-password
# Rationale: /create-account requires BIRD_OPEN_SIGNUP=1 and is off by default.
# /change-password is always mounted and exercises the same RodauthBrowser
# `password_minimum_length` config surface. If the floor is enforced here it
# is enforced on both routes (they share the same Rodauth configuration object).
#
# These specs FAIL on current code because `password_minimum_length` is not
# configured in RodauthBrowser — Rodauth defaults to 6, so an 11-char new
# password is accepted instead of being rejected.
RSpec.describe "Rodauth /change-password enforces 12-character minimum (sauce-qome C7)", type: :request do
  include FinchTenantSetup

  let(:current_password) { "current-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: current_password) }

  before do
    post "/login", params: { login: account.email, password: current_password }
  end

  describe "POST /change-password with an 11-character new password (just below the 12-char floor)" do
    let(:short_password) { "a" * 11 }

    it "does NOT change the password (account password_hash is unchanged in the DB)" do
      hash_before = account.reload.password_hash
      post "/change-password", params: {
        "password" => current_password, "new-password" => short_password
      }
      # When the change is rejected the password_hash must remain identical.
      # A hash change here would prove Rodauth accepted the short password.
      expect(account.reload.password_hash).to eq(hash_before)
    end

    it "responds with 422 Unprocessable Entity (re-renders form with error)" do
      post "/change-password", params: {
        "password" => current_password, "new-password" => short_password
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders an error message referencing the password length requirement" do
      post "/change-password", params: {
        "password" => current_password, "new-password" => short_password
      }
      expect(response.body).to match(/password.{0,80}(too short|minimum|at least 12|must be)/i)
    end
  end

  describe "POST /change-password with a 12-character new password (at the floor)" do
    let(:boundary_password) { "b" * 12 }

    it "accepts the change and redirects to /projects" do
      password_hash_before = account.reload.password_hash
      post "/change-password", params: {
        "password" => current_password, "new-password" => boundary_password
      }
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/projects")
      expect(account.reload.password_hash).not_to eq(password_hash_before)
    end
  end

  describe "POST /create-account with an 11-character password (when open signup is enabled)" do
    # Explicit logout so `already_logged_in` redirect does not mask the password
    # validation — the `before` block above logs in as account.
    before { post "/logout" }

    around do |example|
      saved = ENV["BIRD_OPEN_SIGNUP"]
      ENV["BIRD_OPEN_SIGNUP"] = "1"
      example.run
    ensure
      ENV["BIRD_OPEN_SIGNUP"] = saved
    end

    let(:new_email)        { "signup-#{SecureRandom.hex(4)}@finch.local" }
    let(:short_password)   { "a" * 11 }

    it "does NOT create an account" do
      expect {
        post "/create-account", params: {
          login: new_email, "password" => short_password, "password-confirm" => short_password
        }
      }.not_to change(Account, :count)
    end

    it "responds with 422 Unprocessable Entity" do
      post "/create-account", params: {
        login: new_email, "password" => short_password, "password-confirm" => short_password
      }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end
end
