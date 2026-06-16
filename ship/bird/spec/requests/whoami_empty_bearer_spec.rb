# frozen_string_literal: true

require "rails_helper"

# `Authorization: Bearer ` (trailing space, empty token) must be rejected
# cleanly. A string-prefix check ("starts with 'Bearer '") could let an
# empty token reach rodauth's lookup and blow up with 5xx instead of 401.
RSpec.describe "GET /v1/whoami with empty Bearer token", type: :request do
  context "with Authorization: Bearer<space> (empty token)" do
    before do
      get "/v1/whoami", headers: { "Authorization" => "Bearer " }
    end

    it "responds with 401 Unauthorized" do
      expect(response).to have_http_status(:unauthorized)
    end

    it "does NOT respond with 5xx (the empty bearer must not crash the auth layer)" do
      expect(response.status).to be < 500
    end

    it "returns a JSON error body (same shape as missing-header path)" do
      expect(response.media_type).to eq("application/json")
      body = JSON.parse(response.body)
      expect(body).to have_key("error")
    end

    it "does NOT return a whoami payload" do
      body = JSON.parse(response.body)
      expect(body).not_to have_key("client_id")
    end
  end

  context "with Authorization: Bearer<space><space><space> (whitespace-only token)" do
    before do
      get "/v1/whoami", headers: { "Authorization" => "Bearer    " }
    end

    it "responds with 401 Unauthorized" do
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
