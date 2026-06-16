# frozen_string_literal: true

# SourceDocuments authorization contract — request spec.
#
# Verifies that uploading to a cross-tenant project_id is "not-found-shaped":
# redirect to /projects with alert flash — indistinguishable from
# BrainClient::NotFound so cross-tenant project probes can't enumerate content.
#
# The authorize! in SourceDocumentsController fires on the parent BrainResource::Project.
# Brain is stubbed to return a project whose tenant_id != the signed-in tenant.
require "rails_helper"

RSpec.describe "SourceDocuments authorization", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:project_id) { SecureRandom.uuid }

  # ---------------------------------------------------------------------------
  # POST /projects/:project_id/notes/upload — cross-tenant project → 404-shaped
  # ---------------------------------------------------------------------------
  describe "POST /projects/:project_id/notes/upload (cross-tenant project)" do
    before do
      sign_in
      # Brain returns a project whose tenant_id does not match the signed-in tenant.
      stub_brain_get_project(
        id:        project_id,
        returning: {
          "id"        => project_id,
          "tenant_id" => SecureRandom.uuid,   # foreign tenant
          "name"      => "Secret Project"
        }
      )
    end

    it "redirects to the projects list (not-found shape, not to the project itself)" do
      post "/projects/#{project_id}/notes/upload",
           params: { files: [] }
      expect(response).to have_http_status(:redirect)
      # Must redirect to /projects (list), not /projects/:id (the foreign project).
      # Matching /projects with optional trailing slash or query string, but NOT
      # /projects/<uuid> which would confirm the project exists to the attacker.
      expect(response.location).to match(%r{/projects(\z|\?|/\z)})
    end

    it "sets a flash alert (not-found signal, not 403)" do
      post "/projects/#{project_id}/notes/upload",
           params: { files: [] }
      follow_redirect!
      # The alert message must match the not-found path — "Not found." —
      # so cross-tenant probes cannot distinguish from "project doesn't exist".
      expect(response.body).to include("Not found.")
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects/:project_id/notes/upload — same-tenant project
  # (verify authorize! doesn't block legitimate uploads)
  # ---------------------------------------------------------------------------
  describe "POST /projects/:project_id/notes/upload (same-tenant project, no files)" do
    before do
      sign_in
      stub_brain_get_project(
        id:        project_id,
        returning: {
          "id"        => project_id,
          "tenant_id" => BrainStub::DEFAULT_TENANT_ID,   # same tenant
          "name"      => "My Project"
        }
      )
    end

    it "does not redirect with a not-found alert (authorize! passes)" do
      post "/projects/#{project_id}/notes/upload",
           params: { files: [] }
      # With no files, we expect the controller to proceed past authorize!
      # and handle the empty-batch case normally (redirect or 200, not 404-shape).
      # The key assertion: no "Not found." flash.
      if response.redirect?
        follow_redirect!
        expect(response.body).not_to include("Not found.")
      else
        expect(response).not_to have_http_status(:not_found)
      end
    end
  end
end
