# frozen_string_literal: true

require "rails_helper"

# Remember-me cookie config: HttpOnly, Secure in production, SameSite=Lax,
# extend_remember_deadline true. Closing the account purges the remember key
# so a subsequent request with the stale cookie does NOT auto-login.
RSpec.describe "Browser remember cookie (RodauthBrowser config)", type: :request do
  include FinchTenantSetup

  let(:account_password) { "rem-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: account_password) }

  describe "successful login with remember=true" do
    before do
      post "/login", params: {
        login: account.email, password: account_password, remember: "remember"
      }
    end

    it "sets a _remember (or remember) cookie" do
      remember_cookie = response.cookies.keys.find { |k| k.match?(/remember/i) }
      expect(remember_cookie).not_to be_nil,
        "expected a cookie with 'remember' in its name; got: #{response.cookies.keys.inspect}"
    end

    it "the remember cookie is HttpOnly" do
      header = response.headers["Set-Cookie"].to_s
      remember_line = header.split(/, (?=[^ ]+=)/).find { |c| c.match?(/remember/i) }
      expect(remember_line).to be_truthy, "no remember cookie in Set-Cookie: #{header.inspect}"
      expect(remember_line.downcase).to include("httponly")
    end

    it "the remember cookie has SameSite=Lax" do
      header = response.headers["Set-Cookie"].to_s
      remember_line = header.split(/, (?=[^ ]+=)/).find { |c| c.match?(/remember/i) }
      expect(remember_line).to be_truthy
      expect(remember_line).to match(/SameSite=Lax/i)
    end

    it "the remember cookie is NOT Secure in the test env (Rails.env.test?)" do
      # secure: Rails.env.production? → false in the test environment
      header = response.headers["Set-Cookie"].to_s
      remember_line = header.split(/, (?=[^ ]+=)/).find { |c| c.match?(/remember/i) }
      expect(remember_line).to be_truthy
      expect(remember_line.downcase).not_to include("; secure")
    end
  end

  describe "closing the account purges remember keys" do
    it "removes any account_remember_keys row for the closed account" do
      post "/login", params: {
        login: account.email, password: account_password, remember: "remember"
      }
      # close the account
      post "/close-account", params: { "password" => account_password }

      remaining = ActiveRecord::Base.connection.exec_query(
        "SELECT COUNT(*) AS n FROM account_remember_keys WHERE id = #{account.id.to_i}"
      ).first["n"]
      expect(remaining.to_i).to eq(0)
    end

    # End-to-end mutation guard for the after_close_account hook. A regression
    # that drops `remove_remember_key` would leave the row in
    # account_remember_keys; the cookie carrying the still-valid key would
    # then auto-authenticate the next request — restoring access to a closed
    # account from any stale browser. We assert the user-visible contract
    # (the cookie does NOT auto-login) rather than just the DB side-effect.
    it "a stale remember cookie cannot re-authenticate after the account is closed" do
      post "/login", params: {
        login: account.email, password: account_password, remember: "remember"
      }

      remember_cookie_name = response.cookies.keys.find { |k| k.match?(/remember/i) }
      expect(remember_cookie_name).not_to be_nil
      stale_remember_value = response.cookies[remember_cookie_name]
      expect(stale_remember_value).to be_present

      # Close the account in the same session — purges the remember key row.
      post "/close-account", params: { "password" => account_password }

      # Fresh client: no Rails session cookie, only the stale remember cookie.
      # `open_session` gives an isolated cookie jar so we can prove the
      # remember cookie alone is not enough to satisfy require_account.
      fresh = open_session
      fresh.cookies[remember_cookie_name] = stale_remember_value
      # Stub /v1/projects so if auth (incorrectly) succeeded we'd see a 200
      # render — making the failure obvious instead of a generic 500.
      stub_request(:get, %r{/v1/projects}).to_return(
        status: 200, body: { "projects" => [] }.to_json,
        headers: { "Content-Type" => "application/json" }
      )

      fresh.get "/projects"
      expect(fresh.response).to have_http_status(:found)
      expect(fresh.response.location.to_s).to include("/login")
    end
  end
end
