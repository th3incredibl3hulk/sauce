# frozen_string_literal: true

# McpServers authorization contract — request spec.
#
# Verifies that cross-tenant MCP server access is "not-found-shaped":
# redirect to /projects with flash "Not found." — indistinguishable from
# BrainClient::NotFound so cross-tenant probes can't enumerate tenant content.
#
# Brain is stubbed via WebMock: the stub returns a server whose tenant_id does
# NOT match the signed-in account's tenant_id. The authorize! call in
# McpServersController#update must detect this and render the 404 shape.
require "rails_helper"

RSpec.describe "McpServers authorization", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:project_id) { SecureRandom.uuid }
  # "explore" is a known server id (in KNOWN_SERVER_IDS) so the id-guard passes.
  let(:server_id)  { "explore" }

  # ---------------------------------------------------------------------------
  # PATCH /projects/:project_id/mcp_servers/:id — cross-tenant server → 404-shaped response
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:project_id/mcp_servers/:id (cross-tenant)" do
    before do
      sign_in
      # Brain returns an updated server whose tenant_id does not match the
      # signed-in account's tenant (BrainStub::DEFAULT_TENANT_ID).
      stub_brain_update_mcp_server_ok(
        project_id: project_id,
        server_id:  server_id,
        returning: {
          "server_id"   => server_id,
          "tenant_id"   => SecureRandom.uuid,   # foreign tenant
          "project_id"  => project_id,
          "active"      => true,
          "description" => "secret cross-tenant description",
          "updated_at"  => Time.current.iso8601
        }
      )
      # Post-C1: update pre-fetches the server list. Stage it with the foreign
      # tenant_id so the instance-level authorize fires before the PATCH.
      stub_brain_list_mcp_servers(
        project_id: project_id,
        returning: [ {
          "server_id"  => server_id,
          "tenant_id"  => SecureRandom.uuid,
          "project_id" => project_id,
          "active"     => true
        } ]
      )
      stub_brain_list_projects
    end

    it "redirects to /projects (not-found shape)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include("/projects")
    end

    it "sets an alert flash of 'Not found.' (indistinguishable from BrainClient::NotFound path)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      follow_redirect!
      expect(response.body).to include("Not found.")
    end

    it "does not expose the cross-tenant description in the response" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      expect(response.body).not_to include("secret cross-tenant description")
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /projects/:project_id/mcp_servers/:id — same-tenant server → 200 OK (positive case)
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:project_id/mcp_servers/:id (same-tenant)" do
    before do
      sign_in
      stub_brain_update_mcp_server_ok(
        project_id: project_id,
        server_id:  server_id,
        returning: {
          "server_id"   => server_id,
          "tenant_id"   => BrainStub::DEFAULT_TENANT_ID,   # same tenant
          "project_id"  => project_id,
          "active"      => true,
          "description" => "allowed description",
          "updated_at"  => Time.current.iso8601
        }
      )
      # Post-C1: update pre-fetches the server list before authorizing.
      stub_brain_list_mcp_servers(
        project_id: project_id,
        returning: [ {
          "server_id"  => server_id,
          "tenant_id"  => BrainStub::DEFAULT_TENANT_ID,
          "project_id" => project_id,
          "active"     => true
        } ]
      )
    end

    it "responds with 200 OK" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      expect(response).to have_http_status(:ok)
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /projects/:project_id/mcp_servers/:id — cross-tenant, no write before
  # authorize (C1 fetch-then-authorize-then-mutate fix)
  #
  # The fix pre-fetches the server list, finds the server, authorizes against
  # the fetched tenant_id, and ONLY THEN calls update_mcp_server. Specs below
  # fail on current code because McpServersController#update calls
  # update_mcp_server BEFORE any instance-level authorize!.
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:project_id/mcp_servers/:id (cross-tenant) — no write before authorize" do
    let(:foreign_tenant_id) { SecureRandom.uuid }

    before do
      sign_in
      # Stage the pre-fetch: list_mcp_servers returns the server with a
      # foreign tenant_id so the instance authorize can fire before the PATCH.
      stub_brain_list_mcp_servers(
        project_id: project_id,
        returning: [
          {
            "server_id"   => server_id,
            "tenant_id"   => foreign_tenant_id,   # foreign — triggers denial
            "project_id"  => project_id,
            "active"      => true,
            "description" => "secret cross-tenant server"
          }
        ]
      )
      # Stub update_mcp_server so that IF current (broken) code calls it,
      # WebMock satisfies the request; we then assert it was NEVER called.
      stub_brain_update_mcp_server_ok(
        project_id: project_id,
        server_id:  server_id,
        returning: {
          "server_id"   => server_id,
          "tenant_id"   => foreign_tenant_id,
          "project_id"  => project_id,
          "active"      => true,
          "description" => "secret cross-tenant server",
          "updated_at"  => Time.current.iso8601
        }
      )
    end

    it "never calls brain_client.update_mcp_server (no write before tenant check)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      # FAILS on current code: update_mcp_server (PATCH) fires before the
      # instance authorize! in McpServersController#update.
      expect(WebMock).not_to have_requested(
        :patch,
        %r{/v1/projects/#{project_id}/mcp-servers/#{server_id}}
      )
    end

    it "returns a not-found-shaped turbo-stream response" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      # render_resource_not_found for turbo_stream format issues a redirect
      # action or 303; either way the server name must not appear in the body.
      expect(response.body).not_to include("secret cross-tenant server")
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH same-tenant — regression guard asserting the pre-fetch IS called
  #
  # After the fix, McpServersController#update calls list_mcp_servers (GET)
  # before patching. This spec asserts that GET fires — current code skips it,
  # so this example fails until GREEN.
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:project_id/mcp_servers/:id (same-tenant) — pre-fetch regression guard" do
    before do
      sign_in
      stub_brain_list_mcp_servers(
        project_id: project_id,
        returning: [
          {
            "server_id"   => server_id,
            "tenant_id"   => BrainStub::DEFAULT_TENANT_ID,
            "project_id"  => project_id,
            "active"      => false,
            "description" => "my server"
          }
        ]
      )
      stub_brain_update_mcp_server_ok(
        project_id: project_id,
        server_id:  server_id,
        returning: {
          "server_id"   => server_id,
          "tenant_id"   => BrainStub::DEFAULT_TENANT_ID,
          "project_id"  => project_id,
          "active"      => true,
          "description" => "my server",
          "updated_at"  => Time.current.iso8601
        }
      )
    end

    it "fetches the server list via GET before patching (pre-fetch contract)" do
      patch "/projects/#{project_id}/mcp_servers/#{server_id}", params: { active: "1" }
      # FAILS on current code: McpServersController#update does not call
      # list_mcp_servers before update_mcp_server.
      expect(WebMock).to have_requested(
        :get,
        %r{/v1/projects/#{project_id}/mcp-servers}
      ).once
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:project_id/mcp_servers/:id — cross-tenant (finding #43)
  #
  # McpServersController#show performs list_mcp_servers then instance authorize.
  # A server that appears in the list but has a foreign tenant_id triggers
  # ActionPolicy::Unauthorized → rescue_from → render_resource_not_found
  # (303 redirect to /projects with "Not found." flash).
  # ---------------------------------------------------------------------------
  describe "GET /projects/:project_id/mcp_servers/:id (cross-tenant)" do
    let(:foreign_tenant_id) { SecureRandom.uuid }

    before do
      sign_in
      stub_brain_list_mcp_servers(
        project_id: project_id,
        returning: [
          {
            "server_id"   => server_id,
            "tenant_id"   => foreign_tenant_id,   # foreign tenant
            "project_id"  => project_id,
            "active"      => true,
            "description" => "hidden cross-tenant server"
          }
        ]
      )
      stub_brain_list_projects
    end

    it "redirects to /projects with not-found-shaped 303 (finding #43)" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response).to have_http_status(:see_other)
      expect(response.location).to include("/projects")
    end

    it "sets alert flash 'Not found.' on cross-tenant GET" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      follow_redirect!
      expect(response.body).to include("Not found.")
    end

    it "does not expose the cross-tenant server description in the response" do
      get "/projects/#{project_id}/mcp_servers/#{server_id}"
      expect(response.body).not_to include("hidden cross-tenant server")
    end
  end
end
