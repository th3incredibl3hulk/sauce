# frozen_string_literal: true

# Projects authorization contract — request spec.
#
# Verifies that cross-tenant project access is "not-found-shaped":
# redirect to /projects with flash "Not found." — indistinguishable from
# BrainClient::NotFound so cross-tenant probes can't enumerate tenant content.
require "rails_helper"

RSpec.describe "Projects authorization", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:project_id) { SecureRandom.uuid }

  # ---------------------------------------------------------------------------
  # GET /projects/:id — cross-tenant project → 404-shaped response
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id (cross-tenant)" do
    before do
      sign_in
      # Brain returns a project whose tenant_id does not match the signed-in tenant.
      stub_brain_get_project(
        id:       project_id,
        returning: {
          "id"        => project_id,
          "tenant_id" => SecureRandom.uuid,   # foreign tenant
          "name"      => "Secret cross-tenant project"
        }
      )
    end

    it "redirects to /projects (not-found shape)" do
      get "/projects/#{project_id}"
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include("/projects")
    end

    it "sets an alert flash of 'Not found.'" do
      get "/projects/#{project_id}"
      follow_redirect!
      expect(response.body).to include("Not found.")
    end

    it "does not expose the project name in the response" do
      get "/projects/#{project_id}"
      expect(response.body).not_to include("Secret cross-tenant project")
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id — same-tenant project → 200 OK (positive case)
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id (same-tenant)" do
    before do
      sign_in
      stub_brain_get_project(
        id:       project_id,
        returning: {
          "id"        => project_id,
          "tenant_id" => BrainStub::DEFAULT_TENANT_ID,   # same tenant
          "name"      => "My Allowed Project"
        }
      )
    end

    it "responds with 200 OK" do
      get "/projects/#{project_id}"
      expect(response).to have_http_status(:ok)
    end
  end
end
