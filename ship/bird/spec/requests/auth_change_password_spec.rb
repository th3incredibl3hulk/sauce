# frozen_string_literal: true

require "rails_helper"

# rodauth's change_password params: "password" (current) and "new-password" (new).
# Some configs rename these — update params here if RodauthBrowser is ever remapped.
RSpec.describe "Browser change-password (RodauthBrowser config)", type: :request do
  include FinchTenantSetup

  let(:current_password) { "current-pw-#{SecureRandom.hex(4)}" }
  let!(:account)         { create(:account, password: current_password) }

  describe "GET /change-password" do
    context "when not logged in" do
      it "redirects to /login" do
        get "/change-password"
        expect(response).to have_http_status(:found)
        expect(response.location).to include("/login")
      end
    end

    context "when logged in" do
      before do
        post "/login", params: { login: account.email, password: current_password }
      end

      it "returns 200" do
        get "/change-password"
        expect(response).to have_http_status(:ok)
      end

      it "renders a CSRF authenticity_token input" do
        get "/change-password"
        expect(response.body).to include('name="authenticity_token"')
      end
    end
  end

  describe "POST /change-password" do
    # require_account guards mutating change-password the same way it guards
    # the form GET. A regression that left the POST handler reachable while
    # anonymous would let an attacker submit a password change against
    # whichever account id the rodauth session decoded to (in the worst case,
    # nil — surfacing as a 500). Pin the redirect contract directly.
    context "when not logged in" do
      it "redirects to /login (does not process the password change)" do
        post "/change-password", params: {
          "password" => "any", "new-password" => "new-pw-#{SecureRandom.hex(4)}"
        }
        expect(response).to have_http_status(:found)
        expect(response.location.to_s).to include("/login")
      end
    end
  end

  describe "POST /change-password with valid current + new password" do
    let(:new_password) { "new-pw-#{SecureRandom.hex(4)}" }

    before do
      post "/login", params: { login: account.email, password: current_password }
    end

    it "responds 302 (redirect on success)" do
      post "/change-password", params: {
        "password" => current_password, "new-password" => new_password
      }
      expect(response).to have_http_status(:found)
    end

    it "actually changes the password (old creds no longer log in after re-login)" do
      post "/change-password", params: {
        "password" => current_password, "new-password" => new_password
      }
      post "/logout"
      post "/login", params: { login: account.email, password: current_password }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "the new password works after change + re-login" do
      post "/change-password", params: {
        "password" => current_password, "new-password" => new_password
      }
      post "/logout"
      post "/login", params: { login: account.email, password: new_password }
      expect(response).to have_http_status(:found)
      expect(response.location).to end_with("/projects")
    end
  end

  describe "POST /change-password with the wrong current password" do
    before do
      post "/login", params: { login: account.email, password: current_password }
    end

    it "responds with 422 Unprocessable Entity" do
      post "/change-password", params: {
        "password" => "wrong-#{SecureRandom.hex(4)}", "new-password" => "new-pw-#{SecureRandom.hex(4)}"
      }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "does NOT change the password (existing creds still log in to /projects)" do
      post "/change-password", params: {
        "password" => "wrong-#{SecureRandom.hex(4)}", "new-password" => "new-pw-#{SecureRandom.hex(4)}"
      }
      post "/logout"
      post "/login", params: { login: account.email, password: current_password }
      # Must redirect AND must redirect to /projects (404 fails this).
      expect(response).to have_http_status(:found)
      expect(response.location.to_s).to end_with("/projects")
    end
  end
end
