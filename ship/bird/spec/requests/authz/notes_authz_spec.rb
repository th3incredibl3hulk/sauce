# frozen_string_literal: true

# Notes authorization contract — request spec.
#
# Verifies that cross-tenant note access is "not-found-shaped":
# redirect to /projects with flash "Not found." — indistinguishable from
# BrainClient::NotFound so cross-tenant probes can't enumerate tenant content.
#
# Brain is stubbed via WebMock: the stub returns a note whose tenant_id does
# NOT match the signed-in account's tenant_id. The authorize! call in
# NotesController must detect this and render the 404 shape.
require "rails_helper"

RSpec.describe "Notes authorization", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:note_id)      { SecureRandom.uuid }
  let(:project_id)   { SecureRandom.uuid }

  # ---------------------------------------------------------------------------
  # GET /notes/:id — cross-tenant note → 404-shaped response
  # ---------------------------------------------------------------------------
  describe "GET /notes/:id (cross-tenant)" do
    before do
      sign_in
      # Brain returns a note whose tenant_id does not match the signed-in
      # account's tenant (BrainStub::DEFAULT_TENANT_ID).
      stub_brain_get_note(
        id:        note_id,
        returning: {
          "id"         => note_id,
          "project_id" => project_id,
          "tenant_id"  => SecureRandom.uuid,   # foreign tenant
          "title"      => "Secret cross-tenant note",
          "type"       => "note",
          "body"       => "hidden content"
        }
      )
    end

    it "redirects to /projects (not-found shape)" do
      get "/notes/#{note_id}"
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include("/projects")
    end

    it "sets an alert flash of 'Not found.' (indistinguishable from BrainClient::NotFound path)" do
      get "/notes/#{note_id}"
      follow_redirect!
      expect(response.body).to include("Not found.")
    end

    it "does not expose the note title or body in the response" do
      get "/notes/#{note_id}"
      expect(response.body).not_to include("Secret cross-tenant note")
      expect(response.body).not_to include("hidden content")
    end
  end

  # ---------------------------------------------------------------------------
  # GET /notes/:id — same-tenant note → 200 OK (positive case)
  # ---------------------------------------------------------------------------
  describe "GET /notes/:id (same-tenant)" do
    before do
      sign_in
      stub_brain_get_note(
        id:        note_id,
        returning: {
          "id"         => note_id,
          "project_id" => project_id,
          "tenant_id"  => BrainStub::DEFAULT_TENANT_ID,   # same tenant
          "title"      => "My Allowed Note",
          "type"       => "note",
          "body"       => "allowed content"
        }
      )
    end

    it "responds with 200 OK" do
      get "/notes/#{note_id}"
      expect(response).to have_http_status(:ok)
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /notes/:id — cross-tenant note → authorize before mutate (C1)
  #
  # The fix (fetch-then-authorize-then-mutate) must ensure that
  # brain_client.replace_note is never invoked when the fetched note belongs
  # to a foreign tenant. Specs below fail on the current code because
  # NotesController#update calls replace_note BEFORE the instance-level
  # authorize!, meaning the PUT reaches Brain even for cross-tenant notes.
  # ---------------------------------------------------------------------------
  describe "PATCH /notes/:id (cross-tenant) — no write before authorize" do
    let(:foreign_tenant_id) { SecureRandom.uuid }

    before do
      sign_in
      # The fix pre-fetches the note before mutating. Stage a cross-tenant
      # note on GET so the instance authorize can fire before the PUT.
      stub_brain_get_note(
        id:        note_id,
        returning: {
          "id"         => note_id,
          "project_id" => project_id,
          "tenant_id"  => foreign_tenant_id,   # foreign tenant — triggers denial
          "title"      => "Secret note",
          "type"       => "note",
          "body"       => "secret body"
        }
      )
      # Stub replace_note so that IF the current (broken) code calls it,
      # WebMock satisfies the request. We then assert it was NEVER called.
      stub_brain_replace_note(
        id:        note_id,
        returning: {
          "id"         => note_id,
          "project_id" => project_id,
          "tenant_id"  => foreign_tenant_id,
          "title"      => "Secret note",
          "type"       => "note",
          "body"       => "secret body"
        }
      )
    end

    it "never calls brain_client.replace_note (no write before tenant check)" do
      patch "/notes/#{note_id}", params: { note: { title: "Pwned", body: "evil" } }
      # FAILS on current code: replace_note (PUT) fires before the instance
      # authorize! in NotesController#update.
      expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{note_id}})
    end

    it "returns 303 redirect to /projects (not-found shape)" do
      patch "/notes/#{note_id}", params: { note: { title: "Pwned", body: "evil" } }
      expect(response).to have_http_status(:see_other)
      expect(response.location).to include("/projects")
    end

    it "sets alert flash 'Not found.' (indistinguishable from BrainClient::NotFound path)" do
      patch "/notes/#{note_id}", params: { note: { title: "Pwned", body: "evil" } }
      follow_redirect!
      expect(response.body).to include("Not found.")
    end

    it "does not expose the cross-tenant note content in the response body" do
      patch "/notes/#{note_id}", params: { note: { title: "Pwned", body: "evil" } }
      expect(response.body).not_to include("Secret note")
      expect(response.body).not_to include("secret body")
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /notes/:id — same-tenant note → 200 OK (regression guard)
  #
  # Verifies the happy path still works after the fetch-before-mutate fix.
  # The fix adds a GET /v1/notes/:id call before the PUT, so both are
  # exercised here. This spec asserts that get_note WAS called — current
  # code does NOT call get_note in update, so this fails until GREEN.
  # ---------------------------------------------------------------------------
  describe "PATCH /notes/:id (same-tenant) — happy path regression guard" do
    before do
      sign_in
      stub_brain_get_note(
        id:        note_id,
        returning: {
          "id"         => note_id,
          "project_id" => project_id,
          "tenant_id"  => BrainStub::DEFAULT_TENANT_ID,   # same tenant
          "title"      => "My Note",
          "type"       => "note",
          "body"       => "original body"
        }
      )
      stub_brain_replace_note(
        id:        note_id,
        returning: {
          "id"         => note_id,
          "project_id" => project_id,
          "tenant_id"  => BrainStub::DEFAULT_TENANT_ID,
          "title"      => "Updated Title",
          "type"       => "note",
          "body"       => "updated body"
        }
      )
    end

    it "renders 200 OK after a same-tenant update" do
      patch "/notes/#{note_id}", params: { note: { title: "Updated Title", body: "updated body" } }
      expect(response).to have_http_status(:ok)
    end

    it "fetches the note via GET before replacing it (pre-fetch contract)" do
      patch "/notes/#{note_id}", params: { note: { title: "Updated Title", body: "updated body" } }
      # FAILS on current code: NotesController#update calls replace_note
      # directly without a prior get_note call.
      expect(WebMock).to have_requested(:get, %r{/v1/notes/#{note_id}}).once
    end
  end

  # ---------------------------------------------------------------------------
  # DELETE /notes/:id — current posture: class-level authorize only (C1 scope note)
  #
  # destroy relies on Brain's X-Finch-Tenant scoping for cross-tenant
  # isolation (Phase-0 trust posture per ADR-005). No instance-level
  # fetch-before-delete is required for destroy. These specs assert the
  # existing class-level-only behavior so a future change that accidentally
  # introduces a broken pre-fetch is caught immediately.
  # ---------------------------------------------------------------------------
  describe "DELETE /notes/:id (same-tenant) — class-level authorize passes" do
    before do
      sign_in
      stub_brain_delete_note(id: note_id)
      stub_brain_list_projects
    end

    it "redirects after a successful delete" do
      delete "/notes/#{note_id}", params: { project_id: project_id }
      expect(response).to have_http_status(:see_other)
    end

    it "does NOT call GET /v1/notes/:id before deleting (no pre-fetch required for destroy)" do
      delete "/notes/#{note_id}", params: { project_id: project_id }
      expect(WebMock).not_to have_requested(:get, %r{/v1/notes/#{note_id}})
    end
  end
end
