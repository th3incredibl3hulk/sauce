# frozen_string_literal: true

require "rails_helper"

# Bird wires logout_redirect to "/login" (rodauth's default is "/").
RSpec.describe "Browser logout (RodauthBrowser config)", type: :request do
  include FinchTenantSetup

  let(:account_password) { "test-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: account_password) }

  describe "POST /logout while logged in" do
    before do
      post "/login", params: { login: account.email, password: account_password }
    end

    it "redirects to /login" do
      post "/logout"
      expect(response).to have_http_status(:found)
      expect(response.location).to end_with("/login")
    end

    it "ends the session — a subsequent GET /projects bounces to /login" do
      post "/logout"
      get "/projects"
      expect(response).to have_http_status(:found)
      expect(response.location).to include("/login")
    end
  end

  describe "POST /logout when NOT logged in" do
    it "does not raise / 500 (graceful)" do
      expect { post "/logout" }.not_to raise_error
      expect(response.status).to be < 500
    end
  end
end
