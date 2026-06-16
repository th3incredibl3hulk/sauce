# frozen_string_literal: true

require "rails_helper"

# Bird overrides rodauth's default login_redirect from "/" to "/projects".
# Failed auth submissions render 422 (RodauthBrowser sets login_error_status 422).
RSpec.describe "Browser login (RodauthBrowser config)", type: :request do
  include FinchTenantSetup

  let(:account_password) { "test-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: account_password) }

  describe "GET /login" do
    it "returns 200" do
      get "/login"
      expect(response).to have_http_status(:ok)
    end

    it "renders an input named 'login'" do
      get "/login"
      expect(response.body).to include('name="login"')
    end

    it "renders an input named 'password'" do
      get "/login"
      expect(response.body).to include('name="password"')
    end

    it "renders a CSRF authenticity_token input" do
      get "/login"
      expect(response.body).to include('name="authenticity_token"')
    end

    context "when already logged in" do
      before do
        post "/login", params: { login: account.email, password: account_password }
      end

      it "redirects to /projects (rodauth already_logged_in)" do
        get "/login"
        expect(response).to have_http_status(:found)
        expect(response.location).to end_with("/projects")
      end
    end
  end

  describe "POST /login" do
    context "with valid credentials" do
      it "redirects to /projects" do
        post "/login", params: { login: account.email, password: account_password }
        expect(response).to have_http_status(:found)
        expect(response.location).to end_with("/projects")
      end
    end

    context "with an unknown email" do
      it "responds with 422 Unprocessable Entity" do
        post "/login", params: { login: "ghost-#{SecureRandom.hex(4)}@finch.local", password: account_password }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the login form (response body still contains the login input)" do
        post "/login", params: { login: "ghost-#{SecureRandom.hex(4)}@finch.local", password: account_password }
        expect(response.body).to include('name="login"')
      end
    end

    context "with a wrong password for a real account" do
      it "responds with 422 Unprocessable Entity" do
        post "/login", params: { login: account.email, password: "definitely-wrong-#{SecureRandom.hex(4)}" }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "re-renders the login form (response body still contains the login input)" do
        post "/login", params: { login: account.email, password: "definitely-wrong-#{SecureRandom.hex(4)}" }
        expect(response.body).to include('name="login"')
      end
    end

    # rodauth's account_status_column gates login: only :verified accounts
    # may authenticate. After close-account flips status to :closed, even
    # a request carrying the previously-correct password must be rejected
    # — otherwise a leaked credential set could revive a deactivated account.
    # The form is re-rendered (422), not 302'd to /projects.
    context "with a closed account" do
      before do
        account.update_columns(status: Account.statuses[:closed])
      end

      it "responds with 422 Unprocessable Entity" do
        post "/login", params: { login: account.email, password: account_password }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT redirect to /projects" do
        post "/login", params: { login: account.email, password: account_password }
        expect(response.location.to_s).not_to end_with("/projects")
      end

      it "re-renders the login form (response body still contains the login input)" do
        post "/login", params: { login: account.email, password: account_password }
        expect(response.body).to include('name="login"')
      end
    end
  end
end
