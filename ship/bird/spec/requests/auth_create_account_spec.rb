# frozen_string_literal: true

require "rails_helper"

# /create-account is gated by ENV["BIRD_OPEN_SIGNUP"] == "1".
# When the flag is off, rodauth doesn't mount the route at all → 404.
RSpec.describe "Browser create-account (RodauthBrowser config)", type: :request do
  include FinchTenantSetup

  let(:new_email)    { "new-#{SecureRandom.hex(4)}@finch.local" }
  let(:new_password) { "fresh-pw-#{SecureRandom.hex(4)}" }

  context "when BIRD_OPEN_SIGNUP=1 (signup enabled)" do
    around do |example|
      saved = ENV["BIRD_OPEN_SIGNUP"]
      ENV["BIRD_OPEN_SIGNUP"] = "1"
      example.run
    ensure
      ENV["BIRD_OPEN_SIGNUP"] = saved
    end

    describe "GET /create-account" do
      it "returns 200" do
        get "/create-account"
        expect(response).to have_http_status(:ok)
      end

      it "renders a 'login' (email) input" do
        get "/create-account"
        expect(response.body).to include('name="login"')
      end

      it "renders a 'password' input" do
        get "/create-account"
        expect(response.body).to include('name="password"')
      end

      it "renders a 'password-confirm' input (rodauth's confirmation field)" do
        get "/create-account"
        expect(response.body).to match(/name="password[-_]confirm"/)
      end

      it "renders a CSRF authenticity_token input" do
        get "/create-account"
        expect(response.body).to include('name="authenticity_token"')
      end
    end

    describe "POST /create-account with valid params" do
      it "creates the account" do
        expect {
          post "/create-account", params: {
            login: new_email, "password" => new_password, "password-confirm" => new_password
          }
        }.to change { Account.where(email: new_email).count }.by(1)
      end

      it "redirects to /projects on success" do
        post "/create-account", params: {
          login: new_email, "password" => new_password, "password-confirm" => new_password
        }
        expect(response).to have_http_status(:found)
        expect(response.location).to end_with("/projects")
      end
    end

    describe "POST /create-account with mismatched password_confirmation" do
      it "does NOT create the account" do
        expect {
          post "/create-account", params: {
            login: new_email, "password" => new_password, "password-confirm" => "totally-different-#{SecureRandom.hex(4)}"
          }
        }.not_to change(Account, :count)
      end

      it "responds with 422 Unprocessable Entity" do
        post "/create-account", params: {
          login: new_email, "password" => new_password, "password-confirm" => "totally-different-#{SecureRandom.hex(4)}"
        }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  context "when BIRD_OPEN_SIGNUP is unset (signup disabled — default)" do
    around do |example|
      saved = ENV.delete("BIRD_OPEN_SIGNUP")
      example.run
    ensure
      ENV["BIRD_OPEN_SIGNUP"] = saved if saved
    end

    describe "GET /create-account" do
      it "returns 404 Not Found (route not mounted)" do
        get "/create-account"
        expect(response).to have_http_status(:not_found)
      end
    end

    describe "POST /create-account" do
      it "does NOT create an account" do
        expect {
          post "/create-account", params: {
            login: new_email, "password" => new_password, "password-confirm" => new_password
          }
        }.not_to change(Account, :count)
      end

      it "responds with 404 Not Found" do
        post "/create-account", params: {
          login: new_email, "password" => new_password, "password-confirm" => new_password
        }
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
