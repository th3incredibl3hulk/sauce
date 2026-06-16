# frozen_string_literal: true

require "cgi"
require "webmock/rspec"

# BrainStub — declarative WebMock helpers for stubbing Bird → Brain HTTP calls.
#
# Include (or extend) in specs that need to stub Brain responses:
#
#   include BrainStub       # in a describe/context block
#   extend  BrainStub       # for module-level helpers
#
# Each helper returns the WebMock::RequestStub so callers can chain
# .with / .to_return for more precise assertions if needed.
#
# Header constraints are enforced on protected endpoints so that a regression
# in BrainClient that drops required headers fails the stub match immediately
# rather than silently returning a canned response.
module BrainStub
  DEFAULT_TENANT_ID = "5e2ef45a-d581-49d4-8c0c-9b8abd5ef784"

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  def brain_base_url
    addr = ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080")
    "http://#{addr}"
  end

  def brain_auth_headers
    secret = ENV.fetch("BIRD_BRAIN_SHARED_SECRET", "test-secret")
    { "Authorization" => "Bearer #{secret}" }
  end

  def brain_tenant_headers
    brain_auth_headers.merge("X-Finch-Tenant" => DEFAULT_TENANT_ID)
  end

  def json_response_headers
    { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => DEFAULT_TENANT_ID }
  end

  # Response headers for the unauthenticated healthz endpoint — no tenant echo.
  def healthz_response_headers
    { "Content-Type" => "application/json" }
  end

  # Brain's Project struct is {id, tenant_id, name, description, created_at, updated_at}.
  # Fill in plausible defaults when fixtures omit them so stubs match the real
  # wire shape. Bird's ensure_tenant_match pre-check (application_policy.rb)
  # reads tenant_id from instance-level authorize! sites, so it MUST be present
  # on the wire — this defaults to DEFAULT_TENANT_ID which matches the seeded
  # finch tenant. Override per-fixture when a spec needs a different value.
  def enrich_project_fixture(project)
    return project unless project.is_a?(Hash)
    {
      "tenant_id"  => DEFAULT_TENANT_ID,
      "created_at" => Time.current.iso8601,
      "updated_at" => Time.current.iso8601
    }.merge(project)
  end

  # ---------------------------------------------------------------------------
  # Stubs
  # ---------------------------------------------------------------------------

  # GET /healthz — unauthenticated, no tenant header.
  # Constrained on Authorization header only (no X-Finch-Tenant on healthz).
  def stub_brain_healthz(returning: { "status" => "ok" })
    WebMock.stub_request(:get, "#{brain_base_url}/healthz")
           .with(headers: brain_auth_headers)
           .to_return(status: 200, body: returning.to_json, headers: healthz_response_headers)
  end

  # GET /v1/projects — requires auth + tenant headers.
  def stub_brain_list_projects(returning: [])
    enriched = returning.map { |p| enrich_project_fixture(p) }
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: { "projects" => enriched }.to_json, headers: json_response_headers)
  end

  # POST /v1/projects — requires auth + tenant headers; body must include `name`.
  def stub_brain_create_project(name:, description: nil, returning:)
    body_constraint = if description
      WebMock::Matchers::HashIncludingMatcher.new("name" => name, "description" => description)
    else
      WebMock::Matchers::HashIncludingMatcher.new("name" => name)
    end
    WebMock.stub_request(:post, "#{brain_base_url}/v1/projects")
           .with(headers: brain_tenant_headers, body: body_constraint)
           .to_return(status: 201, body: enrich_project_fixture(returning).to_json, headers: json_response_headers)
  end

  # GET /v1/projects/:id — requires auth + tenant headers.
  #
  # ProjectsController#show eagerly fetches data for ALL panels regardless of
  # which tab is active (panels are kept in the DOM and toggled with .hidden,
  # so tab switching doesn't refetch). That means every project show drives:
  #   GET /v1/projects/:id/notes        — Notes panel
  #   GET /v1/projects/:id/mcp-servers  — MCP panel
  #   GET /v1/ontologies                — Overlays panel (fetch_ontologies)
  # We register default empty-list stubs for those URLs so callers can stub
  # only the project lookup and not have unrelated test flows blow up.
  # Pass `stub_list_notes: false` / `stub_list_mcp_servers: false` /
  # `stub_list_ontologies: false` to opt out (e.g. when a spec is asserting an
  # unstubbed/error path on those endpoints specifically).
  def stub_brain_get_project(id:, returning:, stub_list_notes: true, stub_list_mcp_servers: true, stub_list_projects: true, stub_list_edges: true, stub_list_ontologies: true)
    stub_brain_list_projects if stub_list_projects
    stub_brain_list_notes(project_id: id, returning: []) if stub_list_notes
    stub_brain_list_mcp_servers(project_id: id, returning: []) if stub_list_mcp_servers
    stub_brain_list_edges(project_id: id, returning: []) if stub_list_edges
    stub_brain_list_ontologies if stub_list_ontologies
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: enrich_project_fixture(returning).to_json, headers: json_response_headers)
  end

  # GET /v1/projects/:project_id/mcp-servers — requires auth + tenant headers.
  # Wire shape: {"servers": [McpServer,...]}.
  def stub_brain_list_mcp_servers(project_id:, returning: [])
    enriched = returning.map { |s| enrich_mcp_server_fixture(s) }
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: { "servers" => enriched }.to_json, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED for the given method + path.
  # Simulates Brain being completely unavailable.
  # When path: nil, uses an anchored regex matching any URL under brain_base_url.
  def stub_brain_unavailable(method: :get, path: nil)
    url = path ? "#{brain_base_url}#{path}" : /\A#{Regexp.escape(brain_base_url)}/
    WebMock.stub_request(method, url).to_raise(Errno::ECONNREFUSED)
  end

  # Stub a 400 Brain response with the canonical "invalid_request" error code,
  # which BrainClient maps to BrainClient::ValidationError.
  # Brain's error envelope is a flat {"error": ..., "code": ...} object.
  # Status is 400 to match Brain's actual handler (internal/api/projects.go
  # emits 400 for missing/invalid name, body, or tenant — never 422).
  def stub_brain_create_project_validation_error(message: "name is required")
    body = { "error" => message, "code" => "invalid_request" }.to_json
    WebMock.stub_request(:post, "#{brain_base_url}/v1/projects")
           .with(headers: brain_tenant_headers)
           .to_return(status: 400, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED for GET /v1/projects/:id.
  # Simulates Brain being unavailable when fetching a specific project.
  def stub_brain_get_project_unavailable(id:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # Stub a 404 Brain response with "not_found" envelope, which BrainClient maps
  # to BrainClient::NotFound.
  def stub_brain_get_project_not_found(id:, message: "project not found")
    body = { "error" => message, "code" => "not_found" }.to_json
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # Stub a 409 Brain response with the canonical "conflict" error code,
  # which BrainClient maps to BrainClient::Conflict. Used for duplicate
  # project name attempts (case-insensitive, scoped to tenant).
  def stub_brain_create_project_conflict(name:)
    body = { "error" => "project name already taken", "code" => "conflict" }.to_json
    WebMock.stub_request(:post, "#{brain_base_url}/v1/projects")
           .with(headers: brain_tenant_headers, body: WebMock::Matchers::HashIncludingMatcher.new("name" => name))
           .to_return(status: 409, body: body, headers: json_response_headers)
  end

  # Stub a 401 Brain response with the canonical "unauthorized" error code,
  # which BrainClient maps to BrainClient::Unauthorized.
  def stub_brain_create_project_unauthorized
    body = { "error" => "unauthorized", "code" => "unauthorized" }.to_json
    WebMock.stub_request(:post, "#{brain_base_url}/v1/projects")
           .with(headers: brain_tenant_headers)
           .to_return(status: 401, body: body, headers: json_response_headers)
  end

  # DELETE /v1/projects/:id — requires auth + tenant headers; success returns 204.
  def stub_brain_delete_project(id:, returning: nil)
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 204, body: returning.to_s, headers: json_response_headers)
  end

  # Stub a 404 Brain response on DELETE /v1/projects/:id with "not_found" envelope,
  # which BrainClient maps to BrainClient::NotFound.
  def stub_brain_delete_project_not_found(id:, message: "project not found")
    body = { "error" => message, "code" => "not_found" }.to_json
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on DELETE /v1/projects/:id.
  # Simulates Brain being unavailable when deleting a specific project.
  def stub_brain_delete_project_unavailable(id:)
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # Stub a 401 Brain response on DELETE /v1/projects/:id with "unauthorized" envelope,
  # which BrainClient maps to BrainClient::Unauthorized.
  def stub_brain_delete_project_unauthorized(id:)
    body = { "error" => "unauthorized", "code" => "unauthorized" }.to_json
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 401, body: body, headers: json_response_headers)
  end

  # PATCH /v1/projects/:id — returns 200 with the updated project on success.
  def stub_brain_update_project(id:, returning:)
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: enrich_project_fixture(returning).to_json, headers: json_response_headers)
  end

  # Stub a 404 Brain response on PATCH /v1/projects/:id with "not_found" envelope,
  # which BrainClient maps to BrainClient::NotFound.
  def stub_brain_update_project_not_found(id:, message: "project not found")
    body = { "error" => message, "code" => "not_found" }.to_json
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # Stub a 400 Brain response on PATCH /v1/projects/:id with "invalid_request" envelope,
  # which BrainClient maps to BrainClient::ValidationError.
  def stub_brain_update_project_validation_error(id:, message: "name can't be blank")
    body = { "error" => message, "code" => "invalid_request" }.to_json
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 400, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on PATCH /v1/projects/:id.
  # Simulates Brain being unavailable when updating a specific project.
  def stub_brain_update_project_unavailable(id:)
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # Stub a 409 Brain response on PATCH /v1/projects/:id with the canonical
  # "conflict" error code, which BrainClient maps to BrainClient::Conflict.
  # Constrained on the request body `name` field so it only fires when the
  # colliding name is submitted — mirrors the create-path C3 pattern from
  # stub_brain_create_project_conflict.
  def stub_brain_update_project_conflict(id:, name:)
    body = { "error" => "project name already taken", "code" => "conflict" }.to_json
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{id}")
           .with(headers: brain_tenant_headers, body: WebMock::Matchers::HashIncludingMatcher.new("name" => name))
           .to_return(status: 409, body: body, headers: json_response_headers)
  end

  # ---------------------------------------------------------------------------
  # Ontologies
  # ---------------------------------------------------------------------------

  # GET /v1/ontologies — returns an ontologies summary list.
  # Wire shape: {"ontologies": [OntologySummary,...]}.
  # ProjectsController#show calls this on every render (fetch_ontologies).
  # Default returns empty list so callers that don't care about ontologies
  # don't have to set up extra stubs.
  def stub_brain_list_ontologies(returning: [])
    WebMock.stub_request(:get, "#{brain_base_url}/v1/ontologies")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: { "ontologies" => returning }.to_json, headers: json_response_headers)
  end

  # GET /v1/ontologies/:name — returns full ontology detail.
  # Wire shape: {name, version, entity_types, edge_types}.
  def stub_brain_get_ontology(name:, returning:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/ontologies/#{CGI.escape(name)}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: returning.to_json, headers: json_response_headers)
  end

  # ---------------------------------------------------------------------------
  # Notes
  # ---------------------------------------------------------------------------

  # Brain's Note struct is {id, project_id, type, title, body, frontmatter,
  # aliases, author_type, author_id, created_at, updated_at}. Fill plausible
  # defaults so stubs match the real wire shape and downstream views that
  # read timestamps work. author_type defaults to ce:HumanAuthor (column
  # default in migrations/00003_notes.sql); author_id is null when unset.
  # tenant_id defaults to DEFAULT_TENANT_ID (matches Brain's exported wire
  # shape post-sauce-lsly Phase 3b — Note struct now emits tenant_id).
  def enrich_note_fixture(note)
    return note unless note.is_a?(Hash)
    {
      "tenant_id"   => DEFAULT_TENANT_ID,
      "frontmatter" => {},
      "aliases"     => [],
      "author_type" => "ce:HumanAuthor",
      "author_id"   => nil,
      "created_at"  => Time.current.iso8601,
      "updated_at"  => Time.current.iso8601
    }.merge(note)
  end

  # POST /v1/projects/:project_id/notes — 201 Created with the new note in
  # the body and Location header to /v1/notes/:id. Brain echoes author_type
  # (defaulting to ce:HumanAuthor) and author_id (null when unset) on every
  # response, so callers can verify what was persisted.
  def stub_brain_create_note(project_id:, returning:, expected_body: nil)
    enriched = enrich_note_fixture(returning)
    with_opts = { headers: brain_tenant_headers }
    with_opts[:body] = WebMock::Matchers::HashIncludingMatcher.new(expected_body) if expected_body
    WebMock.stub_request(:post, "#{brain_base_url}/v1/projects/#{project_id}/notes")
           .with(**with_opts)
           .to_return(
             status: 201,
             body: enriched.to_json,
             headers: json_response_headers.merge("Location" => "#{brain_base_url}/v1/notes/#{enriched['id']}")
           )
  end

  # GET /v1/projects/:project_id/notes — requires auth + tenant headers.
  # Wire shape: {"notes": [Note,...]}.
  # Accepts an optional `type:` kwarg to restrict the stub to a specific
  # `?type=` query-string filter (e.g. "ce:ConceptNote"). When omitted the
  # stub matches the bare path (no query-string constraint).
  def stub_brain_list_notes(project_id:, returning: [], type: nil)
    enriched = returning.map { |n| enrich_note_fixture(n) }
    url = if type
      "#{brain_base_url}/v1/projects/#{project_id}/notes?type=#{CGI.escape(type)}"
    else
      "#{brain_base_url}/v1/projects/#{project_id}/notes"
    end
    WebMock.stub_request(:get, url)
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: { "notes" => enriched }.to_json, headers: json_response_headers)
  end

  # GET /v1/projects/:project_id/edges — requires auth + tenant headers.
  # Wire shape: {"edges": [Edge,...]}.
  def stub_brain_list_edges(project_id:, returning: [])
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/edges")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: { "edges" => returning }.to_json, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on GET /v1/projects/:project_id/notes.
  # Simulates Brain unavailable when listing notes for a project.
  def stub_brain_list_notes_unavailable(project_id:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/notes")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # GET /v1/notes/:id — bare Note object (NOT enveloped).
  # Also stubs GET /v1/projects (empty list) by default so that specs that
  # follow a redirect to /projects after a note-level authorization denial
  # don't hit an unstubbed Brain call. Pass stub_list_projects: false to opt out.
  #
  # NotesController#show eagerly fetches overlays, edges, and all notes for the
  # project after getting the note. Register default empty-list stubs for those
  # companion URLs so callers can stub only the note lookup and not have
  # unrelated test flows blow up. Pass `stub_companions: false` to opt out.
  def stub_brain_get_note(id:, returning:, stub_list_projects: true, stub_companions: true)
    stub_brain_list_projects if stub_list_projects
    enriched = enrich_note_fixture(returning)
    if stub_companions && enriched["project_id"]
      pid = enriched["project_id"]
      stub_brain_list_notes(project_id: pid, returning: [])
      stub_brain_list_notes(project_id: pid, returning: [], type: "ce:ConceptNote")
      stub_brain_list_edges(project_id: pid, returning: [])
    end
    WebMock.stub_request(:get, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: enriched.to_json, headers: json_response_headers)
  end

  # 400 on GET /v1/notes/:id with "invalid_request" envelope → BrainClient::ValidationError.
  # Use to simulate Brain rejecting a malformed note id (e.g. non-UUID).
  def stub_brain_get_note_validation_error(id:, message: "invalid note id")
    body = { "error" => message, "code" => "invalid_request" }.to_json
    WebMock.stub_request(:get, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 400, body: body, headers: json_response_headers)
  end

  # Stub get_note to return a note whose project_id does NOT match the project
  # currently being viewed. Used to assert cross-project note scoping: the
  # controller must reject such a note (treat it as not-found).
  def stub_brain_get_note_cross_project(id:, owner_project_id:)
    note = enrich_note_fixture(
      "id"         => id,
      "project_id" => owner_project_id,
      "title"      => "Cross-Project Note",
      "type"       => "note",
      "body"       => "secret content from another project"
    )
    WebMock.stub_request(:get, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: note.to_json, headers: json_response_headers)
  end

  # 404 on GET /v1/notes/:id with "not_found" envelope → BrainClient::NotFound.
  def stub_brain_get_note_not_found(id:, message: "note not found")
    body = { "error" => message, "code" => "not_found" }.to_json
    WebMock.stub_request(:get, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # DELETE /v1/notes/:id — 204 No Content on success.
  def stub_brain_delete_note(id:)
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 204, body: "", headers: json_response_headers)
  end

  # 404 on DELETE /v1/notes/:id with "not_found" envelope → BrainClient::NotFound.
  def stub_brain_delete_note_not_found(id:, message: "note not found")
    body = { "error" => message, "code" => "not_found" }.to_json
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on DELETE /v1/notes/:id.
  def stub_brain_delete_note_unavailable(id:)
    WebMock.stub_request(:delete, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # ---------------------------------------------------------------------------
  # Notes — PUT/replace_note for the click-to-edit save flow
  # ---------------------------------------------------------------------------

  # PUT /v1/notes/:id — full-replace semantics. Returns the updated note.
  # Brain's contract is full-replace: callers must send title and body together.
  #
  # NotesController#update re-fetches overlays, edges, and all notes after the
  # replace. Auto-stubs those companion URLs when project_id is present in the
  # returning fixture (same pattern as stub_brain_get_note).
  def stub_brain_replace_note(id:, returning:)
    enriched = enrich_note_fixture(returning)
    if enriched["project_id"]
      pid = enriched["project_id"]
      stub_brain_list_notes(project_id: pid, returning: [])
      stub_brain_list_notes(project_id: pid, returning: [], type: "ce:ConceptNote")
      stub_brain_list_edges(project_id: pid, returning: [])
    end
    WebMock.stub_request(:put, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 200, body: enriched.to_json, headers: json_response_headers)
  end

  # 404 on PUT /v1/notes/:id → BrainClient::NotFound.
  def stub_brain_replace_note_not_found(id:, message: "note not found")
    body = { "error" => message, "code" => "not_found" }.to_json
    WebMock.stub_request(:put, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # 400 on PUT /v1/notes/:id with "invalid_request" envelope → BrainClient::ValidationError.
  def stub_brain_replace_note_validation_error(id:, message: "title is required")
    body = { "error" => message, "code" => "invalid_request" }.to_json
    WebMock.stub_request(:put, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 400, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on PUT /v1/notes/:id.
  def stub_brain_replace_note_unavailable(id:)
    WebMock.stub_request(:put, "#{brain_base_url}/v1/notes/#{id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # ---------------------------------------------------------------------------
  # MCP Logs
  # ---------------------------------------------------------------------------

  # Brain's MCPCallLogEntry struct now carries tenant_id (sauce-lsly Phase 3b
  # added it via JOIN through projects). MCPCallLogDetail inherits via struct
  # embedding. Stub defaults tenant_id to DEFAULT_TENANT_ID so authorize!
  # in McpLogsController#show passes ensure_tenant_match.
  def enrich_mcp_log_fixture(log)
    return log unless log.is_a?(Hash)
    {
      "tenant_id"  => DEFAULT_TENANT_ID,
      "created_at" => Time.current.iso8601
    }.merge(log)
  end

  # GET /v1/projects/:project_id/mcp-logs/:id — returns the log detail.
  def stub_brain_get_mcp_log(project_id:, log_id:, returning:, status: 200)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}")
           .with(headers: brain_tenant_headers)
           .to_return(
             status:  status,
             body:    enrich_mcp_log_fixture(returning).to_json,
             headers: json_response_headers
           )
  end

  # 404 on GET /v1/projects/:project_id/mcp-logs/:id → BrainClient::NotFound.
  def stub_brain_get_mcp_log_not_found(project_id:, log_id:)
    body = { "error" => "log not found", "code" => "not_found" }.to_json
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on GET /v1/projects/:project_id/mcp-logs/:id.
  def stub_brain_get_mcp_log_unavailable(project_id:, log_id:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # 404 on GET /v1/projects/:project_id/mcp-logs (project not found).
  def stub_brain_list_mcp_logs_project_not_found(project_id:)
    body = { "error" => { "code" => "not_found", "message" => "project not found" } }.to_json
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs")
           .with(headers: brain_tenant_headers)
           .to_return(status: 404, body: body, headers: json_response_headers)
  end

  # Raise Errno::ECONNREFUSED on GET /v1/projects/:project_id/mcp-logs.
  def stub_brain_list_mcp_logs_unavailable(project_id:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # 400 ValidationError on GET /v1/projects/:project_id/mcp-logs/:id.
  def stub_brain_get_mcp_log_invalid_request(project_id:, log_id:)
    body = { "error" => { "code" => "invalid_request", "message" => "log_id must be a UUID" } }.to_json
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-logs/#{log_id}")
           .with(headers: brain_tenant_headers)
           .to_return(status: 400, body: body, headers: json_response_headers)
  end

  # ---------------------------------------------------------------------------
  # MCP Servers
  # ---------------------------------------------------------------------------

  # Brain's MCPServerEntry/MCPServerDetail structs now carry tenant_id
  # (sauce-lsly Phase 3b added it via JOIN through projects). Stub defaults
  # tenant_id to DEFAULT_TENANT_ID so authorize! in McpServersController
  # show/update passes ensure_tenant_match.
  def enrich_mcp_server_fixture(server)
    return server unless server.is_a?(Hash)
    {
      "tenant_id"  => DEFAULT_TENANT_ID,
      "updated_at" => Time.current.iso8601
    }.merge(server)
  end

  # Raise Errno::ECONNREFUSED on GET /v1/projects/:project_id/mcp-servers.
  def stub_brain_list_mcp_servers_unavailable(project_id:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # 404 on GET /v1/projects/:project_id/mcp-servers (project not found).
  def stub_brain_list_mcp_servers_project_not_found(project_id:)
    WebMock.stub_request(:get, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers")
           .with(headers: brain_tenant_headers)
           .to_return(
             status:  404,
             body:    { "error" => { "code" => "not_found", "message" => "project not found" } }.to_json,
             headers: json_response_headers
           )
  end

  # PATCH /v1/projects/:project_id/mcp-servers/:id — successful update.
  def stub_brain_update_mcp_server_ok(project_id:, server_id:, returning:)
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers/#{server_id}")
           .with(headers: brain_tenant_headers)
           .to_return(
             status:  200,
             body:    enrich_mcp_server_fixture(returning).to_json,
             headers: json_response_headers
           )
  end

  # 422 on PATCH /v1/projects/:project_id/mcp-servers/:id (validation error).
  def stub_brain_update_mcp_server_validation_error(project_id:, server_id:, message: "description too long")
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers/#{server_id}")
           .with(headers: brain_tenant_headers)
           .to_return(
             status:  422,
             body:    { "error" => { "code" => "invalid_request", "message" => message } }.to_json,
             headers: json_response_headers
           )
  end

  # Raise Errno::ECONNREFUSED on PATCH /v1/projects/:project_id/mcp-servers/:id.
  def stub_brain_update_mcp_server_unavailable(project_id:, server_id:)
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers/#{server_id}")
           .with(headers: brain_tenant_headers)
           .to_raise(Errno::ECONNREFUSED)
  end

  # 404 on PATCH /v1/projects/:project_id/mcp-servers/:id (server not found).
  def stub_brain_update_mcp_server_not_found(project_id:, server_id:)
    WebMock.stub_request(:patch, "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers/#{server_id}")
           .with(headers: brain_tenant_headers)
           .to_return(
             status:  404,
             body:    { "error" => { "code" => "not_found", "message" => "mcp server not found" } }.to_json,
             headers: json_response_headers
           )
  end
end
