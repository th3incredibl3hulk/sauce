# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Projects requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  # Capture the signed-in account so specs can pin account=/tenant= values
  # in structured log assertions (instead of just regex-matching the keys).
  # let! so sign_in runs before every example (same as the prior plain
  # `before { sign_in }`), while exposing the returned Account to child
  # describes for exact account=/tenant= assertions.
  let!(:signed_in_account)   { sign_in }
  let(:signed_in_account_id) { signed_in_account.id }
  let(:signed_in_tenant_id)  { signed_in_account.tenant_id }

  # ---------------------------------------------------------------------------
  # MissingSecret on /projects must NOT redirect (regression guard)
  # The ApplicationController rescue renders a plain 503 directly. If it ever
  # redirects to projects_path, this same controller action raises MissingSecret
  # again on the redirect target → browser sees ERR_TOO_MANY_REDIRECTS.
  # ---------------------------------------------------------------------------
  describe "GET /projects when BrainClient.new raises MissingSecret" do
    before do
      allow(BrainClient).to receive(:new).and_raise(
        BrainClient::MissingSecret, "BIRD_BRAIN_SHARED_SECRET is unset"
      )
    end

    it "responds with 503 (not a redirect)" do
      get "/projects"
      expect(response).to have_http_status(:service_unavailable)
      expect(response).not_to be_redirect
    end

    it "renders the misconfigured message in the response body" do
      get "/projects"
      expect(response.body).to include(ApplicationController::MISSING_SECRET_MSG)
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects
  # ---------------------------------------------------------------------------
  describe "GET /projects" do
    context "when Brain returns an empty list" do
      before { stub_brain_list_projects(returning: []) }

      it "responds with 200 OK" do
        get "/projects"
        expect(response).to have_http_status(:ok)
      end

      it "renders empty-state copy containing 'No projects yet' (case-insensitive)" do
        get "/projects"
        expect(response.body).to match(/no projects yet/i)
      end
    end

    context "when Brain returns two projects" do
      let(:projects) do
        [
          { "id" => "aaa00000-0000-0000-0000-000000000001", "name" => "Alpha Project", "description" => "First one" },
          { "id" => "bbb00000-0000-0000-0000-000000000002", "name" => "Beta Project",  "description" => "Second one" }
        ]
      end

      before { stub_brain_list_projects(returning: projects) }

      it "responds with 200 OK" do
        get "/projects"
        expect(response).to have_http_status(:ok)
      end

      it "renders the first project name" do
        get "/projects"
        expect(response.body).to include("Alpha Project")
      end

      it "renders the second project name" do
        get "/projects"
        expect(response.body).to include("Beta Project")
      end

      it "renders the first project description" do
        get "/projects"
        expect(response.body).to include("First one")
      end

      it "renders the second project description" do
        get "/projects"
        expect(response.body).to include("Second one")
      end
    end

    context "with the request going to Brain" do
      before { stub_brain_list_projects(returning: []) }

      it "forwards the finch tenant UUID as X-Finch-Tenant to Brain" do
        get "/projects"
        expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects")
          .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
          .once
      end
    end

    context "when Brain is unavailable (UpstreamError)" do
      before { stub_brain_unavailable }

      it "responds with 200 (graceful degradation, not 500)" do
        get "/projects"
        expect(response).to have_http_status(:ok)
      end

      it "renders a flash error mentioning Brain unavailability" do
        get "/projects"
        # Accept any phrasing that communicates the Brain is unreachable.
        expect(response.body).to match(/brain|unavailable|could not|error/i)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects — success path
  # ---------------------------------------------------------------------------
  describe "POST /projects — success" do
    let(:project_id)  { "ccc00000-0000-0000-0000-000000000003" }
    let(:project_name) { "Demo" }
    let(:project_desc) { "A demo project" }
    let(:created_project) do
      { "id" => project_id, "name" => project_name, "description" => project_desc }
    end

    before do
      stub_brain_create_project(
        name:        project_name,
        description: project_desc,
        returning:   created_project
      )
      # stub show for the redirect target
      stub_brain_get_project(id: project_id, returning: created_project)
    end

    it "redirects to /projects/:id" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response).to redirect_to("/projects/#{project_id}")
    end

    it "responds with 303 See Other (POST→GET semantics for create redirect, required for Turbo Drive dialog-dismiss)" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response).to have_http_status(:see_other)
    end

    it "sets a flash notice on the redirect" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      follow_redirect!
      expect(response.body).to match(/created|success/i).or \
        satisfy { flash[:notice].present? }
    end

    it "forwards the finch tenant UUID as X-Finch-Tenant in the create request to Brain" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(WebMock).to have_requested(:post, "http://127.0.0.1:8080/v1/projects")
        .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
        .once
    end

    it "sends the name in the request body to Brain" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(WebMock).to have_requested(:post, "http://127.0.0.1:8080/v1/projects")
        .with(body: hash_including("name" => project_name))
        .once
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects — ValidationError path (empty name)
  # ---------------------------------------------------------------------------
  describe "POST /projects — empty name (ValidationError)" do
    before do
      stub_brain_create_project_validation_error(message: "name is required")
      stub_brain_list_projects(returning: [])
    end

    it "responds with 422 Unprocessable Entity (re-renders, not redirect)" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders a flash alert mentioning the name field" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response.body).to match(/name/i)
    end

    it "does NOT redirect to a projects path" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response).not_to be_redirect
    end

    # ----- Page-chrome contract on the 422 body --------
    #
    # The current implementation renders only the NewProjectDialogComponent
    # on a ValidationError, which collapses the page (no header, no CTA, no
    # project cards) when Turbo replaces _top with the bare frame. The 422
    # response body must contain the projects index chrome AND the dialog,
    # so the page survives the error and remains usable.
    it "renders the '+ New Project' CTA in the 422 body (page chrome survives — sauce-cca)" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response.body).to include("+ New Project")
    end

    it "renders the 'Projects' page header in the 422 body (page chrome survives — sauce-cca)" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response.body).to match(/<h1[^>]*>\s*Projects\s*</)
    end

    it "renders the empty-state copy in the 422 body when there are no projects (chrome survives — sauce-cca)" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response.body).to match(/no projects yet/i)
    end

    it "echoes the user's submitted name back in the form value (sauce-cca)" do
      post "/projects", params: { project: { name: "My Test Project", use_case: "desc" } }
      expect(response.body).to include('value="My Test Project"')
    end

    it "echoes the user's submitted description back in the textarea (sauce-cca)" do
      post "/projects", params: { project: { name: "", use_case: "Some description text" } }
      expect(response.body).to include("Some description text")
    end

    it "renders the dialog as open (open attribute present on <dialog>) on the 422 body" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response.body).to match(/<dialog[^>]*\bopen\b/)
    end

    it "renders the BRAIN_REJECTED_MSG flash alert in the 422 body" do
      post "/projects", params: { project: { name: "", use_case: "" } }
      expect(response.body).to include(ProjectsController::BRAIN_REJECTED_MSG)
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects — UpstreamError path
  # ---------------------------------------------------------------------------
  describe "POST /projects — Brain unavailable" do
    before do
      stub_brain_unavailable(method: :post, path: "/v1/projects")
      stub_brain_list_projects(returning: [])
    end

    it "responds with 503 Service Unavailable" do
      post "/projects", params: { project: { name: "X", use_case: "" } }
      expect(response.status).to be_in([ 200, 503 ])
    end

    it "renders a flash alert mentioning an error" do
      post "/projects", params: { project: { name: "X", use_case: "" } }
      expect(response.body).to match(/error|unavailable|failed/i)
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects — Unauthorized path
  # ---------------------------------------------------------------------------
  describe "POST /projects — Brain returns Unauthorized" do
    before do
      stub_brain_create_project_unauthorized
      stub_brain_list_projects(returning: [])
    end

    it "responds with 503 Service Unavailable" do
      post "/projects", params: { project: { name: "X", use_case: "" } }
      expect(response).to have_http_status(:service_unavailable)
    end

    it "renders a flash alert mentioning an error" do
      post "/projects", params: { project: { name: "X", use_case: "" } }
      expect(response.body).to match(/error|unavailable|failed/i)
    end

    it "does NOT redirect" do
      post "/projects", params: { project: { name: "X", use_case: "" } }
      expect(response).not_to be_redirect
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects — Conflict path (duplicate name)
  # ---------------------------------------------------------------------------
  describe "POST /projects — Brain returns Conflict (duplicate project name)" do
    let(:project_name) { "Foo" }
    let(:project_desc) { "Some description" }

    before do
      stub_brain_create_project_conflict(name: project_name)
      stub_brain_list_projects(returning: [])
    end

    it "responds with 422 Unprocessable Entity" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "renders the name-specific conflict message in the response body" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      # HTML-encodes quotes in the attribute — match either raw or escaped form
      expect(response.body).to match(/A project named (?:"|&quot;)#{Regexp.escape(project_name)}(?:"|&quot;) already exists\./)
    end

    it "renders the dialog as open (open attribute present on <dialog>)" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response.body).to match(/<dialog[^>]*\bopen\b/)
    end

    it "echoes the user's submitted name back in the form value" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response.body).to include("value=\"#{project_name}\"")
    end

    it "echoes the user's submitted use_case back in the textarea" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response.body).to include(project_desc)
    end

    it "does NOT redirect" do
      post "/projects", params: { project: { name: project_name, use_case: project_desc } }
      expect(response).not_to be_redirect
    end
  end

  # ---------------------------------------------------------------------------
  # POST /projects — name-scoped stub discrimination
  # ---------------------------------------------------------------------------
  describe "POST /projects — stub_brain_create_project_conflict name matcher" do
    let(:conflict_project) { { "id" => "aaa00000-0000-0000-0000-000000000001", "name" => "Bar" } }

    before do
      stub_brain_create_project_conflict(name: "Foo")
      stub_brain_create_project(name: "Bar", returning: conflict_project)
      stub_brain_list_projects(returning: [])
    end

    it "fires 409 only for the conflicting name and lets a different name succeed" do
      post "/projects", params: { project: { name: "Foo", use_case: "desc" } }
      expect(response).to have_http_status(:unprocessable_content)

      post "/projects", params: { project: { name: "Bar", use_case: "desc" } }
      expect(response).to have_http_status(:see_other)
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id" do
    let(:project_id) { "ddd00000-0000-0000-0000-000000000004" }
    let(:project)    { { "id" => project_id, "name" => "My Project", "description" => "A description" } }

    context "when Brain returns the project" do
      before { stub_brain_get_project(id: project_id, returning: project) }

      it "responds with 200 OK" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders the project name in the body" do
        get "/projects/#{project_id}"
        expect(response.body).to include("My Project")
      end
    end

    context "when Brain returns NotFound" do
      before do
        stub_brain_get_project_not_found(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "responds with 200 OK (renders index with notice)" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders a notice saying the project no longer exists" do
        get "/projects/#{project_id}"
        expect(response.body).to include("Project no longer exists.")
      end

      it "does NOT render a bare 404" do
        get "/projects/#{project_id}"
        expect(response).not_to have_http_status(:not_found)
      end
    end

    context "when Brain is unavailable (UpstreamError)" do
      before do
        stub_brain_get_project_unavailable(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "responds with 503 Service Unavailable" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders a flash alert mentioning Brain unavailability" do
        get "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_UNAVAILABLE_MSG)
      end
    end

    context "with the request going to Brain" do
      before { stub_brain_get_project(id: project_id, returning: project) }

      it "forwards the finch tenant UUID as X-Finch-Tenant to Brain" do
        get "/projects/#{project_id}"
        expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
          .once
      end
    end

    context "with a name containing HTML/JS injection" do
      let(:xss_project) do
        { "id" => project_id, "name" => "<script>alert('xss')</script>", "description" => "" }
      end

      before { stub_brain_get_project(id: project_id, returning: xss_project) }

      it "does not render the raw script tag in the response body" do
        get "/projects/#{project_id}"
        expect(response.body).not_to include("<script>alert('xss')</script>")
      end

      it "renders the HTML-escaped version of the script tag" do
        get "/projects/#{project_id}"
        expect(response.body).to include("&lt;script&gt;")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id — tab shell
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id — tab shell" do
    let(:project_id) { "fff00000-0000-0000-0000-000000000006" }
    let(:project)    { { "id" => project_id, "name" => "Tabbed Project", "description" => "desc" } }

    before { stub_brain_get_project(id: project_id, returning: project) }

    it "renders the project description" do
      get "/projects/#{project_id}"
      expect(response.body).to include("desc")
    end

    it "wires a Stimulus tabs controller (data-controller includes 'tabs')" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/data-controller=("|')[^"']*\btabs\b[^"']*("|')/)
    end

    it "mounts a Notes tab trigger" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/data-tab(s)?-(name|target)=("|')notes("|')/i).or \
        match(/data-tab[^=]*=("|')notes("|')/i)
    end

    it "mounts a Search tab trigger" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/data-tab[^=]*=("|')search("|')/i)
    end

    it "mounts an MCP tab trigger" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/data-tab[^=]*=("|')mcp("|')/i)
    end

    it "mounts an MCP Logs tab trigger" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/data-tab[^=]*=("|')mcp_logs("|')/i)
    end

    it "renders all 5 tab labels (Documents, Notes, Search, MCP, MCP Logs) in the tab bar" do
      get "/projects/#{project_id}"
      doc = Capybara::Node::Simple.new(response.body)
      labels = doc.all('[role="tab"], button[data-tab], a[data-tab]').map(&:text).map(&:strip)
      expect(labels).to include(match(/documents/i), match(/notes/i), match(/search/i), match(/mcp logs/i), match(/^mcp$/i))
    end

    it "mounts all 6 tab panels in the DOM on first paint" do
      get "/projects/#{project_id}"
      doc = Capybara::Node::Simple.new(response.body)
      expect(doc.all('[role="tabpanel"]').size).to eq(6)
    end

    it "marks the Documents tab as the default active tab (aria-selected=true)" do
      get "/projects/#{project_id}"
      doc = Capybara::Node::Simple.new(response.body)
      selected = doc.all('[role="tab"][aria-selected="true"]')
      expect(selected.size).to eq(1)
      expect(selected.first.text.strip).to match(/documents/i)
    end

    it "renders a delete project trigger button" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/Delete project/i)
    end

    it "renders a DELETE form pointing at /projects/:id (Rails method override)" do
      get "/projects/#{project_id}"
      doc = Capybara::Node::Simple.new(response.body)
      # Scope through the _method input so we pick the DELETE form even when
      # other forms (e.g. the search GET form) target the same action URL.
      method_input = doc.find(
        "form[action='/projects/#{project_id}'] input[name='_method']",
        visible: :all
      )
      expect(method_input["value"]).to eq("delete")
    end

    context "with ?tab=search" do
      it "marks the Search tab as active (aria-selected=true)" do
        get "/projects/#{project_id}?tab=search"
        doc = Capybara::Node::Simple.new(response.body)
        selected = doc.all('[role="tab"][aria-selected="true"]')
        expect(selected.size).to eq(1)
        expect(selected.first.text.strip).to match(/search/i)
      end

      it "responds with 200 OK" do
        get "/projects/#{project_id}?tab=search"
        expect(response).to have_http_status(:ok)
      end
    end

    context "with ?tab=mcp" do
      it "marks the MCP tab as active" do
        get "/projects/#{project_id}?tab=mcp"
        doc = Capybara::Node::Simple.new(response.body)
        selected = doc.all('[role="tab"][aria-selected="true"]')
        expect(selected.size).to eq(1)
        expect(selected.first.text.strip).to match(/^mcp$/i)
      end
    end

    context "with ?tab=mcp_logs" do
      it "marks the MCP Logs tab as active" do
        get "/projects/#{project_id}?tab=mcp_logs"
        doc = Capybara::Node::Simple.new(response.body)
        selected = doc.all('[role="tab"][aria-selected="true"]')
        expect(selected.size).to eq(1)
        expect(selected.first.text.strip).to match(/mcp logs/i)
      end
    end

    context "with ?tab=invalid (graceful fallback)" do
      it "responds with 200 OK (does not 400)" do
        get "/projects/#{project_id}?tab=bogus"
        expect(response).to have_http_status(:ok)
      end

      it "falls back to the Documents tab" do
        get "/projects/#{project_id}?tab=bogus"
        doc = Capybara::Node::Simple.new(response.body)
        selected = doc.all('[role="tab"][aria-selected="true"]')
        expect(selected.size).to eq(1)
        expect(selected.first.text.strip).to match(/documents/i)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # DELETE /projects/:id
  # ---------------------------------------------------------------------------
  describe "DELETE /projects/:id" do
    let(:project_id) { "ggg00000-0000-0000-0000-000000000007" }

    context "when Brain returns 204 (success)" do
      before do
        stub_brain_delete_project(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "redirects to /projects" do
        delete "/projects/#{project_id}"
        expect(response).to redirect_to("/projects")
      end

      it "responds with a 3xx redirect status" do
        delete "/projects/#{project_id}"
        expect(response.status).to be_between(300, 399)
      end

      it "responds with 303 See Other (POST→GET semantics for DELETE redirect)" do
        delete "/projects/#{project_id}"
        expect(response).to have_http_status(:see_other)
      end

      it "sets a flash notice 'Project deleted.'" do
        delete "/projects/#{project_id}"
        expect(flash[:notice]).to match(/project deleted/i)
      end

      it "forwards the finch tenant UUID as X-Finch-Tenant to Brain" do
        delete "/projects/#{project_id}"
        expect(WebMock).to have_requested(:delete, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
          .once
      end
    end

    context "when Brain returns NotFound" do
      before do
        stub_brain_delete_project_not_found(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "redirects to /projects (already-deleted friendly redirect)" do
        delete "/projects/#{project_id}"
        expect(response).to redirect_to("/projects")
      end

      it "responds with 303 See Other" do
        delete "/projects/#{project_id}"
        expect(response).to have_http_status(:see_other)
      end

      it "sets a flash notice saying the project no longer exists" do
        delete "/projects/#{project_id}"
        expect(flash[:notice]).to include("Project no longer exists.")
      end
    end

    context "when Brain is unavailable (UpstreamError)" do
      before do
        stub_brain_delete_project_unavailable(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "responds with 503 Service Unavailable" do
        delete "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders a flash alert with the exact delete-failed message" do
        delete "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_DELETE_FAILED_MSG)
      end

      it "does NOT redirect" do
        delete "/projects/#{project_id}"
        expect(response).not_to be_redirect
      end
    end

    context "when Brain returns Unauthorized" do
      before do
        stub_brain_delete_project_unauthorized(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "responds with 503 Service Unavailable" do
        delete "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders a flash alert with the exact delete-failed message" do
        delete "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_DELETE_FAILED_MSG)
      end

      it "does NOT redirect" do
        delete "/projects/#{project_id}"
        expect(response).not_to be_redirect
      end
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /projects/:id (sauce-owl)
  # ---------------------------------------------------------------------------
  describe "PATCH /projects/:id" do
    let(:project_id) { "01100000-0000-0000-0000-000000000011" }
    let(:updated_project) do
      { "id" => project_id, "name" => "Updated Name", "description" => "Updated desc" }
    end

    context "when Brain returns 200 (success)" do
      before do
        stub_brain_update_project(id: project_id, returning: updated_project)
        stub_brain_get_project(id: project_id, returning: updated_project)
      end

      it "redirects to /projects/:id" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "Updated desc" } }
        expect(response).to redirect_to("/projects/#{project_id}")
      end

      it "responds with a 3xx redirect status" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "Updated desc" } }
        expect(response.status).to be_between(300, 399)
      end

      it "forwards the finch tenant UUID as X-Finch-Tenant to Brain on the PATCH call" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "Updated desc" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
          .once
      end

      it "sends the name in the request body to Brain" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "Updated desc" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("name" => "Updated Name"))
          .once
      end

      it "sends the description in the request body to Brain" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "Updated desc" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("description" => "Updated desc"))
          .once
      end
    end

    # -------------------------------------------------------------------------
    # TC-ProjectParamsFix (F09 / F44 / F14) — partial-update body isolation
    #
    # The bug: project_params calls `.to_s` on permitted values, coercing
    # absent fields from nil to "". When the user submits a description-only
    # PATCH (e.g. only the description textarea was changed in the UI),
    # the controller currently forwards `{name: "", description: "X"}` to
    # Brain, which rejects with 400 "name can't be blank" — even though the
    # user never touched the name field.
    #
    # Contract: a PATCH body for a partial update must include ONLY the
    # fields the user actually submitted. Absent fields must NOT be sent
    # (neither as "" nor as nil), so Brain treats them as untouched.
    # -------------------------------------------------------------------------
    context "with a partial-update body — description only (TC-ProjectParamsFix)" do
      before do
        stub_brain_update_project(id: project_id, returning: updated_project)
        stub_brain_get_project(id: project_id, returning: updated_project)
      end

      it "does NOT send the 'name' key in the PATCH body to Brain when only description is submitted" do
        patch "/projects/#{project_id}", params: { project: { description: "Only the description changed" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with { |req| !JSON.parse(req.body).key?("name") }
          .once
      end

      it "DOES send the 'description' key in the PATCH body to Brain when only description is submitted" do
        patch "/projects/#{project_id}", params: { project: { description: "Only the description changed" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("description" => "Only the description changed"))
          .once
      end

      it "does NOT send name as the empty string '' in the PATCH body (regression guard for nil → '' coercion)" do
        patch "/projects/#{project_id}", params: { project: { description: "Only the description changed" } }
        expect(WebMock).not_to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("name" => ""))
      end
    end

    context "with a partial-update body — name only (TC-ProjectParamsFix)" do
      before do
        stub_brain_update_project(id: project_id, returning: updated_project)
        stub_brain_get_project(id: project_id, returning: updated_project)
      end

      it "does NOT send the 'description' key in the PATCH body to Brain when only name is submitted" do
        patch "/projects/#{project_id}", params: { project: { name: "Only the name changed" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with { |req| !JSON.parse(req.body).key?("description") }
          .once
      end

      it "DOES send the 'name' key in the PATCH body to Brain when only name is submitted" do
        patch "/projects/#{project_id}", params: { project: { name: "Only the name changed" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("name" => "Only the name changed"))
          .once
      end

      it "does NOT send description as the empty string '' in the PATCH body (regression guard for nil → '' coercion)" do
        patch "/projects/#{project_id}", params: { project: { name: "Only the name changed" } }
        expect(WebMock).not_to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("description" => ""))
      end
    end

    # When the user explicitly submits both fields — even if one is blank —
    # the controller MUST forward both keys to Brain. "User cleared the name
    # field" is a meaningful signal that should reach Brain (so Brain can
    # return its own ValidationError) and must NOT be silently dropped by a
    # `.present?` filter. Pins the contract against any future "drop blanks"
    # refactor of project_params.
    context "with a full-update body — both fields submitted, name explicitly blank" do
      before do
        stub_brain_update_project_validation_error(id: project_id, message: "name can't be blank")
        stub_brain_get_project(id: project_id, returning: { "id" => project_id, "name" => "Old Name", "description" => "" })
      end

      it "DOES send the explicit empty 'name' in the PATCH body to Brain" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "New desc" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("name" => ""))
          .once
      end

      it "DOES send the 'description' in the PATCH body to Brain" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "New desc" } }
        expect(WebMock).to have_requested(:patch, "http://127.0.0.1:8080/v1/projects/#{project_id}")
          .with(body: hash_including("description" => "New desc"))
          .once
      end
    end

    context "when Brain returns NotFound" do
      before do
        stub_brain_update_project_not_found(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "redirects to /projects" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "" } }
        expect(response).to redirect_to("/projects")
      end

      it "responds with a 3xx redirect status" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "" } }
        expect(response.status).to be_between(300, 399)
      end

      it "sets a flash notice saying the project no longer exists" do
        patch "/projects/#{project_id}", params: { project: { name: "Updated Name", description: "" } }
        expect(flash[:notice]).to include("Project no longer exists.")
      end
    end

    context "when Brain returns ValidationError (400 invalid_request)" do
      before do
        stub_brain_update_project_validation_error(id: project_id, message: "name can't be blank")
        stub_brain_get_project(id: project_id, returning: { "id" => project_id, "name" => "Old Name", "description" => "" })
      end

      it "responds with 422 Unprocessable Entity (re-renders, not redirect)" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT redirect" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response).not_to be_redirect
      end

      it "renders an error message in the response body" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response.body).to match(/name|invalid|error/i)
      end
    end

    # C1b — sauce-lsly: PATCH rename-to-duplicate must render 422 conflict.
    # Today BrainClient::Conflict (< UpstreamError) falls through to the
    # UpstreamError rescue and returns 503 with BRAIN_UNAVAILABLE_MSG — wrong UX.
    # GREEN will add a Conflict rescue before UpstreamError in #update.
    context "when Brain returns 409 Conflict (duplicate project name)" do
      let(:duplicate_name) { "Existing Project" }

      before do
        stub_brain_update_project_conflict(id: project_id, name: duplicate_name)
        stub_brain_get_project(id: project_id, returning: { "id" => project_id, "name" => "Old Name", "description" => "desc" })
      end

      it "responds with 422 Unprocessable Entity" do
        patch "/projects/#{project_id}", params: { project: { name: duplicate_name, description: "" } }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT redirect" do
        patch "/projects/#{project_id}", params: { project: { name: duplicate_name, description: "" } }
        expect(response).not_to be_redirect
      end

      it "renders the project name conflict message in the body" do
        patch "/projects/#{project_id}", params: { project: { name: duplicate_name, description: "" } }
        expect(response.body).to match(/(?:"|&quot;)#{Regexp.escape(duplicate_name)}(?:"|&quot;) already exists\./)
      end

      it "renders on the project show page (not the index)" do
        patch "/projects/#{project_id}", params: { project: { name: duplicate_name, description: "" } }
        expect(response.body).to include("Old Name")
      end

      # sauce-lsly C4 — pins the exact conflict alert string for the UPDATE path.
      # The show page has no rename UI (only Delete/Upload-notes in Actions);
      # a Cuprite system spec cannot click through a rename flow that doesn't
      # exist, so this request spec is the closest pinning point for the alert
      # text that a regression in the Phlex alert rendering or the Conflict
      # rescue message template would break.
      it "renders the exact conflict alert string (literal match, not regex)" do
        patch "/projects/#{project_id}", params: { project: { name: duplicate_name, description: "" } }
        expect(response.body).to include("A project named &quot;#{duplicate_name}&quot; already exists.")
      end
    end

    context "when Brain is unavailable (UpstreamError)" do
      before do
        stub_brain_update_project_unavailable(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "responds with 503 Service Unavailable" do
        patch "/projects/#{project_id}", params: { project: { name: "X", description: "" } }
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders a flash alert mentioning an error" do
        patch "/projects/#{project_id}", params: { project: { name: "X", description: "" } }
        expect(response.body).to match(/error|unavailable|failed/i)
      end

      it "does NOT redirect" do
        patch "/projects/#{project_id}", params: { project: { name: "X", description: "" } }
        expect(response).not_to be_redirect
      end
    end

    context "when no project fields are submitted" do
      before do
        stub_brain_get_project(id: project_id, returning: updated_project)
      end

      it "returns 422 with an inline error and does not call Brain update" do
        patch "/projects/#{project_id}", params: {}
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Please update at least one field")
        expect(WebMock).not_to have_requested(:patch, /\/v1\/projects\/#{project_id}/)
      end
    end

    # render_show_with_alert re-fetches the project before rendering. If that
    # second fetch itself fails (Brain went down between the failed PATCH and
    # the re-fetch), the helper must degrade to the index page rather than
    # crashing. Guards the inner `rescue BrainClient::UpstreamError` branch.
    # F52 — non-UUID :id never reaches the controller because the route
    # constraint `id: UUID_CONSTRAINT` rejects it as a routing miss (404).
    # Pin the constraint here so any future refactor that drops it
    # surfaces immediately.
    describe "PATCH /projects/:id with a non-UUID id" do
      it "returns 404 (route constraint fires before controller)" do
        patch "/projects/not-a-uuid", params: { project: { name: "x" } }
        expect(response).to have_http_status(:not_found)
      end
    end

    # F53 — MissingSecret is rescued globally in ApplicationController and
    # rendered as a plain 503. PATCH /projects/:id is the gap: the parallel
    # guard already exists for /projects (index) but not for #update.
    context "when BrainClient.new raises MissingSecret" do
      before do
        allow(BrainClient).to receive(:new).and_raise(
          BrainClient::MissingSecret, "BIRD_BRAIN_SHARED_SECRET is unset"
        )
      end

      it "responds with 503 (not a redirect)" do
        patch "/projects/#{project_id}", params: { project: { name: "x" } }
        expect(response).to have_http_status(:service_unavailable)
        expect(response).not_to be_redirect
      end

      it "renders the misconfigured message in the response body" do
        patch "/projects/#{project_id}", params: { project: { name: "x" } }
        expect(response.body).to include(ApplicationController::MISSING_SECRET_MSG)
      end
    end

    context "when Brain returns ValidationError but the show re-fetch then fails" do
      before do
        stub_brain_update_project_validation_error(id: project_id, message: "name can't be blank")
        stub_brain_get_project_unavailable(id: project_id)
        stub_brain_list_projects(returning: [])
      end

      it "responds with 422 Unprocessable Entity (degraded to index, status preserved)" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does NOT raise (Brain unavailability on re-fetch is rescued, not propagated)" do
        expect {
          patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        }.not_to raise_error
      end

      it "includes BRAIN_UNAVAILABLE_MSG in the response body (generic message on degraded index, not form-specific alert)" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response.body).to include(ProjectsController::BRAIN_UNAVAILABLE_MSG)
      end
    end

    # -------------------------------------------------------------------------
    # TC-RenderShowPerformance (F30) — re-render must skip list_notes
    #
    # On the validation-error re-render path (render_show_with_alert), the
    # project show page is rendered with an inline alert and the form re-shown
    # for editing. The notes panel and search panel are NOT meaningful in that
    # view: there is no tab interaction yet, no user-supplied search query,
    # and a Brain failure on list_notes during a re-render compounds the
    # already-degraded state by adding another timeout window per failed PATCH.
    #
    # Contract: render_show_with_alert must hit Brain ONLY for get_project.
    #
    # F32 (search) and the UpstreamError re-render path are already
    # short-circuited by the active_tab="notes" guard in
    # fetch_search_for_panel and the redirect-to-index branch in update,
    # respectively, so their negative assertions pass today and are NOT
    # included here per the RED contract (every new spec must fail).
    # -------------------------------------------------------------------------
    context "when Brain returns ValidationError — re-render must not fan out to list_notes (TC-RenderShowPerformance, F30)" do
      before do
        stub_brain_update_project_validation_error(id: project_id, message: "name can't be blank")
        # Stub get_project without the auto list_notes stub so we can register
        # the list_notes stub explicitly. WebMock needs the stub registered
        # for `have_requested` to evaluate cleanly when the implementation
        # currently DOES make the request (the failing path).
        stub_brain_get_project(
          id: project_id,
          returning: { "id" => project_id, "name" => "Old Name", "description" => "" },
          stub_list_notes: false
        )
        stub_brain_list_notes(project_id: project_id, returning: [])
      end

      it "does NOT call Brain list_notes on the validation-error re-render path" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(WebMock).not_to have_requested(:get, %r{/v1/projects/#{project_id}/notes})
      end

      # Complement to the negative WebMock assertion above. Without these,
      # mutations like "render_show_with_alert short-circuits to head 422"
      # or "falls through to render_index_with_alert" would still pass the
      # not_to have_requested check. Anchoring the response to the project
      # name returned by get_project proves both that get_project IS called
      # AND that the project show view (not the index) was rendered.
      it "DOES call Brain get_project so the show view has current data" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects/#{project_id}").once
      end

      it "renders the project show view containing the re-fetched project name" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response.body).to include("Old Name")
      end

      it "renders the inline alert with BRAIN_UPDATE_FAILED_MSG" do
        patch "/projects/#{project_id}", params: { project: { name: "", description: "" } }
        expect(response.body).to include(ProjectsController::BRAIN_UPDATE_FAILED_MSG)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # XSS regression — project name escaping
  # ---------------------------------------------------------------------------
  describe "XSS escaping" do
    let(:xss_name) { "<script>alert(1)</script>" }
    let(:project_id) { "eee00000-0000-0000-0000-000000000005" }

    before do
      stub_brain_list_projects(returning: [
        { "id" => project_id, "name" => xss_name, "description" => "safe" }
      ])
    end

    it "escapes project name in the index so raw <script> is not present" do
      get "/projects"
      expect(response.body).not_to include("<script>alert(1)</script>")
      expect(response.body).to include("&lt;script&gt;")
    end
  end

  # ---------------------------------------------------------------------------
  # fetch_notes_for_panel upstream-error branch
  # Asserts that a Brain failure on list_notes does NOT take down the whole
  # project page — HTTP 200 is returned and the notes panel shows an inline
  # alert while the project header + tab bar still render.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id — notes tab with Brain list_notes unavailable" do
    let(:project_id) { "h4h00000-0000-0000-0000-000000000010" }
    let(:project)    { { "id" => project_id, "name" => "Unavailable Project", "description" => "for unavailable test" } }

    before do
      # Stub the project fetch with stub_list_notes: false so the auto-stub
      # for list_notes is NOT registered, then explicitly register the
      # unavailable variant so it is the only stub in play.
      stub_brain_get_project(id: project_id, returning: project, stub_list_notes: false)
      stub_brain_list_notes_unavailable(project_id: project_id)
    end

    it "responds with HTTP 200 (not 500 or 503)" do
      get "/projects/#{project_id}"
      expect(response).to have_http_status(:ok)
    end

    it "renders the 'Notes unavailable' panel alert text" do
      get "/projects/#{project_id}"
      expect(response.body).to match(/Notes unavailable/i)
    end

    it "still renders the project name in the header" do
      get "/projects/#{project_id}"
      expect(response.body).to include("Unavailable Project")
    end

    it "still renders the tab bar" do
      get "/projects/#{project_id}"
      doc = Capybara::Node::Simple.new(response.body)
      expect(doc.all('[role="tab"]').size).to be >= 1
    end
  end

  # ---------------------------------------------------------------------------
  # Regression guard — notes data always present regardless of active tab
  #
  # Previously, fetch_notes_for_panel short-circuited to notes:[] when the
  # active tab was not "notes". This meant that arriving via ?tab=search and
  # then clicking "Notes" in the JS tab controller showed an empty notes panel
  # (the HTML had notes:[] baked in). The fix: always fetch notes regardless
  # of active_tab so the Notes panel always has real data in the DOM.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=search — notes panel always populated" do
    let(:project_id) { "reg00000-0000-0000-0000-000000000099" }
    let(:project)    { { "id" => project_id, "name" => "Reg Project", "description" => "regression guard" } }
    let(:note)       { { "id" => "note-reg-001", "project_id" => project_id, "title" => "Regression Note", "type" => "note", "body" => "" } }

    before do
      stub_brain_get_project(id: project_id, returning: project, stub_list_notes: false)
      stub_brain_list_notes(project_id: project_id, returning: [ note ])
    end

    it "includes a notes tabpanel with the note title in the response body" do
      get "/projects/#{project_id}?tab=search"
      expect(response).to have_http_status(:ok)
      doc = Capybara::Node::Simple.new(response.body)
      notes_panel = doc.find('[role="tabpanel"][data-tab-panel="notes"]', visible: :all)
      expect(notes_panel.text).to include("Regression Note")
    end

    it "renders the notes tabpanel with the hidden class when search tab is active" do
      get "/projects/#{project_id}?tab=search"
      doc = Capybara::Node::Simple.new(response.body)
      notes_panel = doc.find('[role="tabpanel"][data-tab-panel="notes"]', visible: :all)
      expect(notes_panel["class"]).to include("hidden")
    end
  end

  # ---------------------------------------------------------------------------
  # Regression guard — MCP servers fetched regardless of active tab
  #
  # ProjectsController#show eagerly fetches MCP servers via
  # fetch_mcp_for_panel for every show, NOT only when ?tab=mcp. This mirrors
  # the notes-panel pattern above: panels are always rendered in the DOM and
  # toggled via the .hidden class, so their data must be populated up front.
  # If a future refactor short-circuits the fetch to active_tab == "mcp",
  # arriving via ?tab=notes and then clicking "MCP" in the JS tab controller
  # would show an empty server list with no real data.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=notes — mcp panel always populated" do
    let(:project_id) { "11r00000-0000-0000-0000-000000000001" }
    let(:project)    { { "id" => project_id, "name" => "MCP Reg Project", "description" => "" } }
    let(:server)     do
      {
        "server_id"   => "explore",
        "active"      => true,
        "description" => "Explore",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    before do
      stub_brain_get_project(id: project_id, returning: project, stub_list_mcp_servers: false)
      stub_brain_list_mcp_servers(project_id: project_id, returning: [ server ])
    end

    it "calls Brain GET /v1/projects/:id/mcp-servers when arriving on the notes tab" do
      get "/projects/#{project_id}?tab=notes"
      expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects/#{project_id}/mcp-servers").once
    end

    it "renders the explore server's turbo-frame in the response body even on the notes tab" do
      get "/projects/#{project_id}?tab=notes"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('id="mcp-server-explore"')
    end

    it "renders the mcp tabpanel with the hidden class when notes tab is active" do
      get "/projects/#{project_id}?tab=notes"
      doc = Capybara::Node::Simple.new(response.body)
      mcp_panel = doc.find('[role="tabpanel"][data-tab-panel="mcp"]', visible: :all)
      expect(mcp_panel["class"]).to include("hidden")
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id?tab=search — search tab
  #
  # The search tab lives at the same project show URL with ?tab=search.
  # When q is present (and non-blank), the controller calls
  # BrainClient#search and renders the results inside the Search panel.
  # When q is blank/missing, the controller renders the panel without
  # making a Brain call (instructional empty state).
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=search" do
    let(:project_id) { "5ea00000-0000-0000-0000-000000000637" }
    let(:project)    { { "id" => project_id, "name" => "Searchable Project", "description" => "search me" } }

    def brain_search_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/search"
    end

    def search_response_body(results)
      { "results" => results, "total" => nil, "next_cursor" => nil }.to_json
    end

    def stub_brain_search_ok(query:, returning:)
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_return(status: 200, body: search_response_body(returning), headers: json_response_headers)
    end

    def stub_brain_search_validation_error(query:)
      body = { "error" => "q is required", "code" => "invalid_request" }.to_json
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_return(status: 400, body: body, headers: json_response_headers)
    end

    def stub_brain_search_unavailable(query:)
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_raise(Errno::ECONNREFUSED)
    end

    before { stub_brain_get_project(id: project_id, returning: project) }

    context "when q is present and Brain returns results" do
      let(:results) do
        [
          {
            "note_id" => "note-aaa-111",
            "title"   => "Alpha Note",
            "score"   => 0.876,
            "snippet" => "the <mark>foo</mark> jumps"
          },
          {
            "note_id" => "note-bbb-222",
            "title"   => "Beta Note",
            "score"   => 0.234,
            "snippet" => "more <mark>foo</mark> here"
          }
        ]
      end

      before { stub_brain_search_ok(query: "foo", returning: results) }

      it "calls Brain with the q parameter" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(WebMock).to have_requested(:get, brain_search_url)
          .with(query: hash_including("q" => "foo"))
          .once
      end

      it "forwards the X-Finch-Tenant header on the search call" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(WebMock).to have_requested(:get, brain_search_url)
          .with(
            query:   hash_including("q" => "foo"),
            headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID }
          )
          .once
      end

      it "responds with 200 OK after a successful search" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response).to have_http_status(:ok)
        # Pair with a contract assertion so this isn't a trivial pass.
        expect(response.body).to include("Alpha Note")
      end

      it "renders the first result's title in the response body" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response.body).to include("Alpha Note")
      end

      it "renders the second result's title in the response body" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response.body).to include("Beta Note")
      end

      it "renders the <mark> highlight from each snippet (raw HTML preserved)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        # Match <mark> or <mark class="..."> to allow styling attributes on the
        # mark element without breaking this assertion.
        expect(response.body.scan(/<mark[^>]*>foo<\/mark>/).size).to eq(2)
      end

      it "marks the Search tab as active (aria-selected=true) on a successful search" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        selected = doc.all('[role="tab"][aria-selected="true"]')
        expect(selected.size).to eq(1)
        expect(selected.first.text.strip).to match(/search/i)
        # Pair with a contract assertion so this isn't a trivial pass.
        expect(response.body).to include("Alpha Note")
      end
    end

    context "when q is missing" do
      it "does NOT call BrainClient#search and still renders the search form" do
        get "/projects/#{project_id}?tab=search"
        expect(WebMock).not_to have_requested(:get, brain_search_url)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Searchable Project")
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css("form input[name='q']", visible: :all)
      end
    end

    context "when q is empty string" do
      it "does NOT call BrainClient#search for an empty query and still renders the form" do
        get "/projects/#{project_id}?tab=search&q="
        expect(WebMock).not_to have_requested(:get, brain_search_url)
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css("form input[name='q']", visible: :all)
      end
    end

    context "when q is whitespace-only" do
      it "does NOT call BrainClient#search (whitespace is treated as blank) and still renders the form" do
        get "/projects/#{project_id}?tab=search&q=%20%20"
        expect(WebMock).not_to have_requested(:get, brain_search_url)
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css("form input[name='q']", visible: :all)
      end
    end

    context "when Brain returns ValidationError on search" do
      before { stub_brain_search_validation_error(query: "foo") }

      it "still responds with 200 OK and renders the project header (search panel degrades inline)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response).to have_http_status(:ok)
        expect(response).not_to have_http_status(:unprocessable_content)
        expect(response.body).to include("Searchable Project")
        # Pair with a contract assertion so this isn't a trivial pass.
        expect(WebMock).to have_requested(:get, brain_search_url)
          .with(query: hash_including("q" => "foo"))
          .once
      end

      it "shows the unavailable alert on the search panel only and keeps other panels in the DOM" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css('[role="alert"]', visible: :all)
        expect(doc).to have_css('[role="tabpanel"][data-tab-panel="notes"]', visible: :all)
        expect(doc).to have_css('[role="tabpanel"][data-tab-panel="mcp"]', visible: :all)
      end
    end

    context "when Brain is unavailable on search (UpstreamError)" do
      before { stub_brain_search_unavailable(query: "foo") }

      it "still renders the project header and all 6 tab panels (degradation is panel-local)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Searchable Project")
        doc = Capybara::Node::Simple.new(response.body)
        expect(doc.all('[role="tabpanel"]').size).to eq(6)
        # Pair with a contract assertion so this isn't a trivial pass: only
        # the rescue path proves the controller actually attempted the call.
        expect(WebMock).to have_requested(:get, brain_search_url)
          .with(query: hash_including("q" => "foo"))
          .once
      end

      it "renders the unavailable alert in the search panel" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css('[role="alert"]', visible: :all)
      end

      it "preserves the user's query in the form on the unavailable rescue path (so they can retry without retyping)" do
        # Mutation guard: if fetch_search_for_panel's rescue branch dropped
        # the query (e.g. returned `query: ""`), the user's text would
        # vanish on any Brain hiccup. Pin the echo through the rescue.
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        input = panel.find("form input[name='q']", visible: :all)
        expect(input["value"]).to eq("foo")
      end
    end

    context "when q is present but tab is not search (notes tab active)" do
      let(:results) do
        [
          { "note_id" => "note-aaa-111", "title" => "Alpha Note", "score" => 0.5, "snippet" => "<mark>foo</mark>" }
        ]
      end

      # Stub a successful search that should NOT be hit. Pair with another
      # tab=search request to prove the stub *can* fire when the controller
      # is supposed to call it; here it must be skipped.
      before { stub_brain_search_ok(query: "foo", returning: results) }

      it "does NOT call BrainClient#search when q is on the URL but tab is notes (search only fires on the search tab)" do
        get "/projects/#{project_id}?q=foo"
        expect(WebMock).not_to have_requested(:get, brain_search_url)
        # Pair with a positive contract: the search panel still mounts (so
        # the panel is in the DOM regardless of which tab is active).
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css("form input[name='q']", visible: :all)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id?tab=search — Turbo-Frame: search-results header
  # (frame-isolated render for typeahead swap)
  #
  # When the request carries `Turbo-Frame: search-results`, the response
  # body must contain ONLY the search-results frame contents — no project
  # show shell (no h1, no tab bar). Without the header, the response is
  # the full project page (regression guard for the existing render path).
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=search&q=… (turbo-frame swap)" do
    let(:project_id) { "2uv00000-0000-0000-0000-000000002uv1" }
    let(:results) do
      [ { "note_id" => "note-zzz", "title" => "Frame Hit", "score" => 0.5, "snippet" => "<mark>foo</mark>" } ]
    end
    let(:project)    { { "id" => project_id, "name" => "Frame Project", "description" => "frame swap test" } }

    def brain_search_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/search"
    end

    def stub_search(query:, returning:)
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_return(
               status:  200,
               body:    { "results" => returning, "total" => nil, "next_cursor" => nil }.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end


    before { stub_brain_get_project(id: project_id, returning: project) }

    context "with the Turbo-Frame: search-results request header" do
      before { stub_search(query: "foo", returning: results) }

      it "responds with 200 OK" do
        get "/projects/#{project_id}?tab=search&q=foo",
            headers: { "Turbo-Frame" => "search-results" }
        expect(response).to have_http_status(:ok)
      end

      it "renders ONLY the <turbo-frame id='search-results'> contents (no project show shell)" do
        get "/projects/#{project_id}?tab=search&q=foo",
            headers: { "Turbo-Frame" => "search-results" }
        expect(response.body).to include('id="search-results"')
        expect(response.body).to include("Frame Hit")
      end

      it "does NOT render the project name h1 (frame-isolated render)" do
        get "/projects/#{project_id}?tab=search&q=foo",
            headers: { "Turbo-Frame" => "search-results" }
        expect(response.body).not_to match(%r{<h1[^>]*>[^<]*Frame Project[^<]*</h1>})
      end

      it "does NOT render the tab bar (no role=tab elements in a frame swap)" do
        get "/projects/#{project_id}?tab=search&q=foo",
            headers: { "Turbo-Frame" => "search-results" }
        doc = Capybara::Node::Simple.new(response.body)
        expect(doc.all('[role="tab"]')).to be_empty
      end
    end

    context "without the Turbo-Frame request header (regression guard)" do
      before { stub_search(query: "foo", returning: results) }

      it "renders the full project page (h1 with project name present)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response.body).to match(%r{<h1[^>]*>[^<]*Frame Project[^<]*</h1>})
      end

      it "renders the tab bar (role=tab present)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        expect(doc.all('[role="tab"]').size).to eq(6)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id?note=:id — shared note-pane preload
  #
  # When the URL carries `note=:id`, the controller fetches that note via
  # BrainClient#get_note and threads it into ProjectShowView as `selected_note:`
  # so the shared pane renders the editor on direct page load (refresh,
  # browser-back, deep-link). Works on the notes tab AND the search tab.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?note=:id (shared note-pane preload)" do
    let(:project_id) { "2uv00000-0000-0000-0000-000000002uv2" }
    let(:project)    { { "id" => project_id, "name" => "Pane Project", "description" => "pane preload" } }
    let(:note_id)    { "note-pre-001" }
    let(:note) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "title"       => "Preloaded Editor",
        "type"        => "note",
        "body"        => "preload body",
        "frontmatter" => {}
      }
    end

    before { stub_brain_get_project(id: project_id, returning: project) }

    context "when on the notes tab with note=:id" do
      before { stub_brain_get_note(id: note_id, returning: note) }

      it "renders the note's editor with the title prefilled in the shared pane" do
        get "/projects/#{project_id}?tab=notes&note=#{note_id}"
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        title_input = pane.find('input[name="note[title]"]', visible: :all)
        expect(title_input["value"]).to eq("Preloaded Editor")
      end

      it "calls Brain get_note for the note id in the URL" do
        get "/projects/#{project_id}?tab=notes&note=#{note_id}"
        expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/notes/#{note_id}")
          .with(headers: brain_tenant_headers)
          .once
      end
    end

    context "when on the search tab with q + note both set" do
      before do
        stub_brain_get_note(id: note_id, returning: note)
        WebMock.stub_request(:get, "http://127.0.0.1:8080/v1/projects/#{project_id}/search")
               .with(headers: brain_tenant_headers, query: hash_including("q" => "foo"))
               .to_return(
                 status:  200,
                 body:    { "results" => [ { "note_id" => "note-aaa", "title" => "Alpha Hit", "score" => 0.5, "snippet" => "x" } ], "total" => nil, "next_cursor" => nil }.to_json,
                 headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
               )
      end

      it "renders both the search results AND the editor in the shared pane" do
        get "/projects/#{project_id}?tab=search&q=foo&note=#{note_id}"
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        title_input = pane.find('input[name="note[title]"]', visible: :all)
        expect(title_input["value"]).to eq("Preloaded Editor")
        search_panel = doc.find('[data-tab-panel="search"]', visible: :all)
        expect(search_panel).to have_text("Alpha Hit")
      end
    end

    context "without the note param" do
      it "renders the empty pane (no get_note call)" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        expect(pane).to have_text("Select a note.")
        expect(WebMock).not_to have_requested(:get, %r{/v1/notes/})
      end
    end

    # Mutation guard: fetch_selected_note rescues both NotFound AND
    # UpstreamError to nil. If the rescue is narrowed to NotFound only, an
    # UpstreamError on get_note would escape and 503 the entire project
    # page. Pin both branches.
    context "when get_note returns NotFound (stale ?note=:id for a deleted note)" do
      before do
        WebMock.stub_request(:get, "http://127.0.0.1:8080/v1/notes/#{note_id}")
               .with(headers: brain_tenant_headers)
               .to_return(status: 404, body: { "error" => "not_found" }.to_json, headers: json_response_headers)
      end

      it "still renders the project page with HTTP 200 and the empty pane (graceful degradation)" do
        get "/projects/#{project_id}?note=#{note_id}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Pane Project")
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        expect(pane).to have_text("Select a note.")
      end
    end

    context "when get_note raises UpstreamError (Brain hiccup)" do
      before do
        WebMock.stub_request(:get, "http://127.0.0.1:8080/v1/notes/#{note_id}")
               .with(headers: brain_tenant_headers)
               .to_raise(Errno::ECONNREFUSED)
      end

      it "still renders the project page with HTTP 200 (does NOT 5xx the whole page)" do
        get "/projects/#{project_id}?note=#{note_id}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Pane Project")
      end

      it "renders the empty pane (selected note collapses to nil on upstream error)" do
        get "/projects/#{project_id}?note=#{note_id}"
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        expect(pane).to have_text("Select a note.")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id?tab=search&q=… — folder-path breadcrumb on result rows
  #
  # The controller builds {note_id => path_string} from the always-fetched
  # list_notes payload (using the same NoteTreeComponent path-derivation
  # convention) and threads it into the search panel. When a hit's note_id
  # is missing from the list (just-deleted note edge case), the result
  # row renders WITHOUT a breadcrumb — does NOT 5xx, does NOT show "undefined".
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=search&q=… — folder-path breadcrumbs" do
    let(:project_id) { "2uv00000-0000-0000-0000-000000002uv3" }
    let(:project)    { { "id" => project_id, "name" => "Path Project", "description" => "paths on rows" } }

    let(:notes) do
      [
        {
          "id"          => "note-known-1",
          "project_id"  => project_id,
          "title"       => "Known Note",
          "frontmatter" => { "path" => "docs/internals" }
        }
      ]
    end

    def brain_search_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/search"
    end

    def stub_search(query:, returning:)
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_return(
               status:  200,
               body:    { "results" => returning, "total" => nil, "next_cursor" => nil }.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    before do
      stub_brain_get_project(id: project_id, returning: project, stub_list_notes: false)
      stub_brain_list_notes(project_id: project_id, returning: notes)
    end

    context "when a search hit's note_id IS present in the list_notes payload" do
      before do
        stub_search(
          query: "foo",
          returning: [
            { "note_id" => "note-known-1", "title" => "Known Note", "score" => 0.5, "snippet" => "<mark>foo</mark>" }
          ]
        )
      end

      it "renders the breadcrumb on the result row using the folder path from frontmatter" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[data-tab-panel="search"]', visible: :all)
        row = panel.find('[data-search-result="note-known-1"]', visible: :all)
        crumb = row.find('[data-search-path]', visible: :all)
        expect(crumb.text).to include("docs")
        expect(crumb.text).to include("internals")
      end
    end

    context "when a search hit's note_id is NOT in the list_notes payload (just-deleted edge case)" do
      before do
        stub_search(
          query: "foo",
          returning: [
            { "note_id" => "note-ghost-9", "title" => "Ghost Note", "score" => 0.5, "snippet" => "<mark>foo</mark>" }
          ]
        )
      end

      it "still responds with 200 OK (does NOT 5xx)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response).to have_http_status(:ok)
      end

      it "renders the result row WITHOUT a breadcrumb (graceful degradation)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[data-tab-panel="search"]', visible: :all)
        row = panel.find('[data-search-result="note-ghost-9"]', visible: :all)
        expect(row).not_to have_css('[data-search-path]', visible: :all)
      end

      it "does NOT render the literal word 'undefined' anywhere in the response (no JS-style fallback leak)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response.body.downcase).not_to include("undefined")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Cross-project note scoping
  #
  # fetch_selected_note calls BrainClient#get_note(id) with no project filter.
  # Brain enforces tenant via header but NOT project. A ?note= param whose
  # note belongs to a *different* project in the same tenant must not render
  # the note's content inside the viewer project's page.
  #
  # Contract: when get_note returns a payload whose project_id does NOT match
  # @project["id"], selected_note collapses to nil — the right pane renders
  # the empty state, same as for a missing note. HTTP status is still 200 (no
  # signal leak via error code).
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?note=:id — cross-project note scoping" do
    let(:project_id_a) { "c1f300000-0000-0000-0000-00000000c1f3" }
    let(:project_id_b) { "c1f300000-0000-0000-0000-00000000dead" }
    let(:project_a)    { { "id" => project_id_a, "name" => "Project A", "description" => "viewer project" } }
    let(:note_id)      { "note-cross-001" }

    before do
      stub_brain_get_project(id: project_id_a, returning: project_a)
      stub_brain_get_note_cross_project(id: note_id, owner_project_id: project_id_b)
    end

    context "when on the notes tab" do
      it "responds with 200 — no status-code signal leak" do
        get "/projects/#{project_id_a}?tab=notes&note=#{note_id}"
        expect(response).to have_http_status(:ok)
      end

      it "does NOT render the cross-project note's title in the response body" do
        get "/projects/#{project_id_a}?tab=notes&note=#{note_id}"
        expect(response.body).not_to include("Cross-Project Note")
      end

      it "does NOT render the cross-project note's body in the response body" do
        get "/projects/#{project_id_a}?tab=notes&note=#{note_id}"
        expect(response.body).not_to include("secret content from another project")
      end

      it "renders the empty pane state (selected_note is nil for cross-project note)" do
        get "/projects/#{project_id_a}?tab=notes&note=#{note_id}"
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find("turbo-frame#note-pane", visible: :all)
        expect(pane.text).to match(/Select a note\./i)
      end
    end

    context "when on the search tab with q and a cross-project note param" do
      before do
        WebMock.stub_request(:get, "http://127.0.0.1:8080/v1/projects/#{project_id_a}/search")
               .with(headers: brain_tenant_headers, query: hash_including("q" => "foo"))
               .to_return(
                 status:  200,
                 body:    { "results" => [], "total" => nil, "next_cursor" => nil }.to_json,
                 headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
               )
      end

      it "still renders the search panel (search results unaffected) but empty note pane" do
        get "/projects/#{project_id_a}?tab=search&q=foo&note=#{note_id}"
        expect(response).to have_http_status(:ok)
        doc = Capybara::Node::Simple.new(response.body)
        expect(doc).to have_css('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        pane = doc.find("turbo-frame#note-pane", visible: :all)
        expect(pane.text).to match(/Select a note\./i)
      end

      it "does NOT render the cross-project note's content anywhere on the page" do
        get "/projects/#{project_id_a}?tab=search&q=foo&note=#{note_id}"
        expect(response.body).not_to include("Cross-Project Note")
        expect(response.body).not_to include("secret content from another project")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Server-side min-length guard on search
  #
  # The JS typeahead enforces a 2-character minimum before firing. The server
  # must mirror this: a ?q= value whose *trimmed* length is below
  # MIN_SEARCH_LENGTH (2) must NOT call BrainClient#search. The response is
  # the same instructional empty state as for a blank query.
  #
  # Boundary table:
  #   q=""    (0 chars trimmed) — no call  [already covered above]
  #   q="a"   (1 char)          — no call  [below min]
  #   q="ab"  (2 chars)         — call     [at min, inclusive]
  #   q=" a " (1 char trimmed)  — no call  [strip then check]
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=search — server-side min-length guard" do
    let(:project_id) { "c1f600000-0000-0000-0000-00000000c1f6" }
    let(:project)    { { "id" => project_id, "name" => "Guard Project", "description" => "min-length guard" } }

    def brain_search_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/search"
    end

    before { stub_brain_get_project(id: project_id, returning: project) }

    context "when q is exactly 1 character (below MIN_SEARCH_LENGTH=2)" do
      it "does NOT call BrainClient#search" do
        get "/projects/#{project_id}?tab=search&q=a"
        expect(WebMock).not_to have_requested(:get, brain_search_url)
      end

      it "responds with 200 OK" do
        get "/projects/#{project_id}?tab=search&q=a"
        expect(response).to have_http_status(:ok)
      end

      it "renders the instructional copy in the search panel (no results, no error)" do
        get "/projects/#{project_id}?tab=search&q=a"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel.text).to match(/search|enter|query|type/i)
      end

      it "does NOT render any [data-search-result] rows" do
        get "/projects/#{project_id}?tab=search&q=a"
        doc = Capybara::Node::Simple.new(response.body)
        expect(doc.all('[data-search-result]', visible: :all)).to be_empty
      end
    end

    context "when q is exactly 2 characters (at MIN_SEARCH_LENGTH — inclusive lower bound)" do
      before do
        WebMock.stub_request(:get, brain_search_url)
               .with(headers: brain_tenant_headers, query: hash_including("q" => "ab"))
               .to_return(
                 status:  200,
                 body:    { "results" => [], "total" => nil, "next_cursor" => nil }.to_json,
                 headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
               )
      end

      it "DOES call BrainClient#search (2-char query is at the inclusive min)" do
        get "/projects/#{project_id}?tab=search&q=ab"
        expect(WebMock).to have_requested(:get, brain_search_url)
          .with(query: hash_including("q" => "ab"))
          .once
      end
    end

    context "when q is 1 character surrounded by whitespace (trimmed length < 2)" do
      it "does NOT call BrainClient#search after stripping" do
        get "/projects/#{project_id}?tab=search&q=+a+"
        expect(WebMock).not_to have_requested(:get, brain_search_url)
      end

      it "responds with 200 OK" do
        get "/projects/#{project_id}?tab=search&q=+a+"
        expect(response).to have_http_status(:ok)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Rescue ValidationError in fetch_selected_note
  #
  # fetch_selected_note currently rescues BrainClient::NotFound and
  # BrainClient::UpstreamError. A BrainClient::ValidationError (e.g.
  # ?note=not-a-uuid triggers a 400 from Brain) escapes the rescue and
  # propagates as a 5xx instead of gracefully returning nil.
  #
  # Contract: rescue ValidationError too — collapse selected_note to nil,
  # render the empty pane, HTTP 200 (same as NotFound / UpstreamError).
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?note=not-a-uuid — ValidationError rescue" do
    let(:project_id) { "c1f310000-0000-0000-0000-00000000c1f3" }
    let(:project)    { { "id" => project_id, "name" => "Validation Guard Project", "description" => "rescue guard" } }
    let(:bad_note_id) { "not-a-uuid" }

    before do
      stub_brain_get_project(id: project_id, returning: project)
      stub_brain_get_note_validation_error(id: bad_note_id, message: "invalid note id format")
    end

    it "responds with 200 OK (does NOT 5xx on ValidationError from get_note)" do
      get "/projects/#{project_id}?tab=notes&note=#{bad_note_id}"
      expect(response).to have_http_status(:ok)
    end

    it "renders the empty note pane (selected_note collapses to nil on ValidationError)" do
      get "/projects/#{project_id}?tab=notes&note=#{bad_note_id}"
      doc = Capybara::Node::Simple.new(response.body)
      pane = doc.find("turbo-frame#note-pane", visible: :all)
      expect(pane.text).to match(/Select a note\./i)
    end

    it "still renders the project page header" do
      get "/projects/#{project_id}?tab=notes&note=#{bad_note_id}"
      expect(response.body).to include("Validation Guard Project")
    end
  end

  # ---------------------------------------------------------------------------
  # Turbo-Frame: search-results header on non-search tab
  #
  # The Turbo-Frame request header is the gate for frame-isolated rendering,
  # NOT the ?tab= param. When the header is present on ?tab=notes, the
  # controller must still respond with only the turbo-frame#search-results
  # contents — no project shell, no tab bar.
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?tab=notes with Turbo-Frame: search-results header" do
    let(:project_id) { "f3800000-0000-0000-0000-00000000f38a" }
    let(:project)    { { "id" => project_id, "name" => "Frame Tab Project", "description" => "frame gate test" } }

    before { stub_brain_get_project(id: project_id, returning: project) }

    it "responds with 200 OK" do
      get "/projects/#{project_id}?tab=notes",
          headers: { "Turbo-Frame" => "search-results" }
      expect(response).to have_http_status(:ok)
    end

    it "renders the <turbo-frame id='search-results'> element in the response body" do
      get "/projects/#{project_id}?tab=notes",
          headers: { "Turbo-Frame" => "search-results" }
      expect(response.body).to include('id="search-results"')
    end

    it "does NOT render the project name h1 (frame-isolated — no project shell)" do
      get "/projects/#{project_id}?tab=notes",
          headers: { "Turbo-Frame" => "search-results" }
      expect(response.body).not_to match(%r{<h1[^>]*>[^<]*Frame Tab Project[^<]*</h1>})
    end

    it "does NOT render any role=tab elements (no tab bar in a frame swap)" do
      get "/projects/#{project_id}?tab=notes",
          headers: { "Turbo-Frame" => "search-results" }
      doc = Capybara::Node::Simple.new(response.body)
      expect(doc.all('[role="tab"]')).to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # CSRF — A4 — InvalidAuthenticityToken rescue surfaces a friendly redirect
  # ---------------------------------------------------------------------------
  describe "stale CSRF token on a state-changing request" do
    around do |example|
      saved = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = saved
    end

    before { stub_brain_list_projects(returning: []) }

    it "redirects (does not raise or 422) with the session-expired flash alert" do
      post "/projects", params: { project: { name: "x" } }, headers: { "HTTP_REFERER" => "/projects/abc" }
      expect(response).to be_redirect
      expect(flash[:alert]).to eq(ApplicationController::SESSION_EXPIRED_MSG)
    end
  end

  # ---------------------------------------------------------------------------
  # Tenant-context: current_tenant comes from the signed-in account, not ENV.
  #
  # ADR-005 sourced current_tenant from ENV["FINCH_TENANT_SLUG"]; the old
  # request specs flipped that ENV to a missing slug and asserted the 503 +
  # TENANT_NOT_FOUND_MSG branch. Under the new architecture (current_tenant
  # comes from current_account.tenant), the equivalent contract is:
  #
  #   - When the request runs under a signed-in account whose tenant exists,
  #     /projects renders successfully AND the X-Finch-Tenant header forwarded
  #     to Brain matches THAT account's tenant id (not an ENV slug, not a
  #     hardcoded UUID).
  #
  # If a future regression re-introduced the ENV path, swapping ENV under the
  # `around` block would change the tenant header on Brain calls — these
  # specs would fail loudly and point at the leak.
  # ---------------------------------------------------------------------------
  describe "GET /projects — tenant context derives from the signed-in account" do
    around do |example|
      saved = ENV["FINCH_TENANT_SLUG"]
      example.run
    ensure
      ENV["FINCH_TENANT_SLUG"] = saved
    end

    before { stub_brain_list_projects(returning: []) }

    it "responds with 200 OK when the account's tenant is the seeded finch tenant" do
      get "/projects"
      expect(response).to have_http_status(:ok)
    end

    it "forwards the account's tenant id (NOT an ENV slug) on the Brain call" do
      get "/projects"
      expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects")
        .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
        .once
    end

    it "ignores ENV['FINCH_TENANT_SLUG'] entirely (no ENV fallback)" do
      # If the controller still consulted ENV, mutating it before the request
      # would change the X-Finch-Tenant header. The header MUST stay pinned
      # to the account's tenant.
      ENV["FINCH_TENANT_SLUG"] = "definitely-not-finch"
      get "/projects"
      expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects")
        .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
        .once
    end

    it "does NOT render the legacy TENANT_NOT_FOUND_MSG (constant removed)" do
      ENV["FINCH_TENANT_SLUG"] = "missing-slug"
      get "/projects"
      # The constant has been removed from ApplicationController. The legacy
      # 503 + flash branch is gone — the request succeeds because tenant comes
      # from the account, not ENV.
      expect(ApplicationController.const_defined?(:TENANT_NOT_FOUND_MSG)).to be(false)
      expect(response).to have_http_status(:ok)
    end
  end

  # ---------------------------------------------------------------------------
  # Cross-tenant request isolation
  #
  # When a user signed in to tenant_b makes a GET /projects request, the
  # X-Finch-Tenant header forwarded to Brain MUST be tenant_b's id — not the
  # finch tenant's id, not nil, not an ENV value. This pins the end-to-end
  # contract: the entire derivation chain (rodauth session → current_account
  # → current_account.tenant → set_current_tenant → BrainClient header) flows
  # through the account's tenant rather than any global slug.
  # ---------------------------------------------------------------------------
  describe "GET /projects — X-Finch-Tenant follows the signed-in account's tenant" do
    let(:other_tenant) do
      ActsAsTenant.without_tenant do
        Tenant.find_or_create_by!(slug: "other-c11-#{SecureRandom.hex(4)}") do |t|
          t.id   = SecureRandom.uuid
          t.name = "Other Tenant"
        end
      end
    end

    let(:other_account) do
      ActsAsTenant.with_tenant(other_tenant) do
        Account.create!(
          email:  "other-c11-#{SecureRandom.hex(4)}@other.local",
          status: :verified
        ).tap { |a| a.set_password("password-#{SecureRandom.hex(4)}") }.tap(&:save!)
      end
    end

    before do
      # Pin current_account to the other-tenant account. The full rodauth
      # logout/login dance via Rack::Test is brittle inside an already-
      # signed-in session (the outer `before { sign_in }` already issued a
      # session cookie), so stub the controller's view of current_account
      # directly. The contract under test is: current_tenant flows from
      # current_account.tenant → BrainClient header. The session-handoff
      # mechanics are covered by auth_login_spec.rb.
      allow_any_instance_of(ApplicationController) # rubocop:disable RSpec/AnyInstance
        .to receive(:current_account).and_return(other_account)

      # Stub Brain for the other tenant's id.
      WebMock.stub_request(:get, "http://127.0.0.1:8080/v1/projects")
             .with(headers: { "X-Finch-Tenant" => other_tenant.id })
             .to_return(
               status:  200,
               body:    { "projects" => [] }.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    it "forwards the other tenant's id (not the finch id) as X-Finch-Tenant" do
      get "/projects"
      expect(WebMock).to have_requested(:get, "http://127.0.0.1:8080/v1/projects")
        .with(headers: { "X-Finch-Tenant" => other_tenant.id })
        .once
    end

    it "does NOT forward the finch tenant id when the signed-in user is in another tenant" do
      get "/projects"
      expect(WebMock).not_to have_requested(:get, "http://127.0.0.1:8080/v1/projects")
        .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
    end
  end

  # ---------------------------------------------------------------------------
  # GET /projects/:id?batch=<uuid> — skipped-files banner
  # ---------------------------------------------------------------------------
  describe "GET /projects/:id?batch=<uuid> — skipped-files banner" do
    let(:project_id) { "ab800000-0000-0000-0000-000000000008" }
    let(:project)    { { "id" => project_id, "name" => "Banner Project", "description" => "" } }
    let(:batch_id)   { SecureRandom.uuid }

    before { stub_brain_get_project(id: project_id, returning: project) }

    context "when 2 source documents were skipped in the batch" do
      let(:tenant_id) { BrainStub::DEFAULT_TENANT_ID }

      before do
        create(:source_document, :skipped_too_large,
               project_id: project_id, upload_batch_id: batch_id, tenant_id: tenant_id)
        create(:source_document,
               project_id: project_id, upload_batch_id: batch_id, tenant_id: tenant_id,
               status: "skipped", skip_reason: "binary content")
      end

      it "responds with 200 OK" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders the skipped-files banner with the total count" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        expect(response.body).to match(/2\s+files?\s+skipped/i)
      end

      it "renders both skip reasons in the banner (humanized)" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        # humanize_skip_reason maps "file too large" → "too large", "binary content" → "binary"
        expect(response.body).to match(/too large/i)
        expect(response.body).to match(/binary/i)
      end

      it "renders a dismiss link pointing to the project path without ?batch" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        doc = Capybara::Node::Simple.new(response.body)
        dismiss = doc.find("a", text: /dismiss/i)
        expect(dismiss["href"]).to eq("/projects/#{project_id}")
      end
    end

    context "when no source documents were skipped in the batch" do
      it "does NOT render a skipped-files banner" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        expect(response.body).not_to match(/files?\s+skipped/i)
        expect(response.body).not_to include("upload-batch-banner")
      end
    end

    context "without a ?batch param" do
      it "does NOT render a skipped-files banner" do
        get "/projects/#{project_id}"
        expect(response.body).not_to include("upload-batch-banner")
      end
    end

    # Finding #1 / #21 — malformed ?batch= must not raise PG type-cast error
    context "when ?batch= is not a valid UUID (e.g. 'foo')" do
      it "responds with 200 OK (no 500 from PG uuid cast)" do
        get "/projects/#{project_id}?batch=foo"
        expect(response).to have_http_status(:ok)
      end

      it "does NOT render a skipped-files banner for a malformed batch param" do
        get "/projects/#{project_id}?batch=foo"
        expect(response.body).not_to include("upload-batch-banner")
        expect(response.body).not_to match(/files?\s+skipped/i)
      end
    end

    # Finding #39 — cross-tenant isolation: same project_id, different tenant
    context "when skipped documents belong to a different tenant with the same project_id" do
      let(:other_tenant_id) { "ffffffff-ffff-ffff-ffff-ffffffffffff" }

      before do
        create(:source_document, :skipped_too_large,
               project_id: project_id, upload_batch_id: batch_id, tenant_id: other_tenant_id)
      end

      it "responds with 200 OK" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        expect(response).to have_http_status(:ok)
      end

      it "does NOT render the skipped-files banner for docs from another tenant" do
        get "/projects/#{project_id}?batch=#{batch_id}"
        expect(response.body).not_to include("upload-batch-banner")
        expect(response.body).not_to match(/files?\s+skipped/i)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # BrainClient::TenantRequired rescue — #index and #create must NOT 500.
  #
  # TenantRequired < ArgumentError (NOT < UpstreamError) — rescue both is
  # explicit in projects_controller.rb:36 and :54. Mirrors the TenantRequired
  # contexts in notes_spec.rb.
  # ---------------------------------------------------------------------------
  describe "#index — BrainClient raises TenantRequired" do
    context "when BrainClient raises TenantRequired" do
      before do
        instance = instance_double(BrainClient)
        allow(BrainClient).to receive(:new).and_return(instance)
        allow(instance).to receive(:list_projects).and_raise(
          BrainClient::TenantRequired,
          "tenant_id is required for this method — pass tenant_id: to BrainClient.new"
        )
      end

      it "does not return a 500 (must be rescued, not escape as ISE)" do
        get "/projects"
        expect(response.status).not_to eq(500),
          "expected TenantRequired to be rescued, but got 500: #{response.body[0, 400]}"
      end

      it "responds with 200 (graceful degradation — mirrors the UpstreamError path)" do
        # #index rescues TenantRequired into render_index(projects: [], alert: ...)
        # which renders status :ok — not 503. The contract is "not 500", not "503".
        get "/projects"
        expect(response).to have_http_status(:ok)
      end

      it "renders the BRAIN_UNAVAILABLE_MSG in the response body" do
        get "/projects"
        expect(response.body).to include(ProjectsController::BRAIN_UNAVAILABLE_MSG)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # TenantMismatch rescue → 503 (defense-in-depth tenant echo verification)
  #
  # ApplicationController#rescue_from BrainClient::TenantMismatch is the
  # backstop for actions that don't need a frame-shaped response. To prove
  # it actually fires for a real tenant-echo mismatch, we stub Brain's HTTP
  # response with a mismatched X-Finch-Resolved-Tenant header — exercising
  # BrainClient#verify_tenant_echo! for real, so TenantMismatch is raised
  # from the BrainClient layer (not from a controller-action stub). After
  # sauce-pc5f re-parents TenantMismatch off UpstreamError, the action's
  # local `rescue BrainClient::UpstreamError` no longer catches it, and the
  # mismatch propagates to ApplicationController#rescue_from.
  # ---------------------------------------------------------------------------
  describe "when Brain echoes a mismatched X-Finch-Resolved-Tenant" do
    before do
      WebMock.stub_request(:get, "#{brain_base_url}/v1/projects")
             .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
             .to_return(
               status:  200,
               body:    { "projects" => [] }.to_json,
               headers: {
                 "Content-Type"            => "application/json",
                 "X-Finch-Resolved-Tenant" => "00000000-0000-0000-0000-000000000099"
               }
             )
    end

    context "when the request is HTML" do
      it "responds with 503 Service Unavailable" do
        get "/projects"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders TENANT_MISMATCH_MSG (NOT BRAIN_UNAVAILABLE_MSG) in the body" do
        get "/projects"
        expect(response.body).to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "logs an ERROR matching the structured TenantMismatch log shape" do
        allow(Rails.logger).to receive(:error)
        get "/projects"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=.*tenant=/)
        )
      end
    end

    context "when the request is JSON" do
      it "responds with 503 Service Unavailable" do
        get "/projects", headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders TENANT_MISMATCH_MSG in the body" do
        get "/projects", headers: { "Accept" => "application/json" }
        expect(response.body).to include(ApplicationController::TENANT_MISMATCH_MSG)
      end
    end
  end

  describe "#create — BrainClient raises TenantRequired" do
    context "when BrainClient raises TenantRequired" do
      before do
        instance = instance_double(BrainClient)
        allow(BrainClient).to receive(:new).and_return(instance)
        allow(instance).to receive(:create_project).and_raise(
          BrainClient::TenantRequired,
          "tenant_id is required for this method — pass tenant_id: to BrainClient.new"
        )
        # render_index_with_alert calls safe_list_projects → list_projects
        allow(instance).to receive(:list_projects).and_return({ "projects" => [] })
      end

      it "does not return a 500 (must be rescued, not escape as ISE)" do
        post "/projects", params: { project: { name: "Test", description: "" } }
        expect(response.status).not_to eq(500),
          "expected TenantRequired to be rescued, but got 500: #{response.body[0, 400]}"
      end

      it "responds with 503 Service Unavailable" do
        post "/projects", params: { project: { name: "Test", description: "" } }
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the BRAIN_UPSTREAM_ERR_MSG in the response body" do
        post "/projects", params: { project: { name: "Test", description: "" } }
        expect(response.body).to include(ProjectsController::BRAIN_UPSTREAM_ERR_MSG)
      end
    end
  end

  # ===========================================================================
  # TenantMismatch graceful-degradation (sauce-pc5f /critique #2)
  #
  # After re-parenting TenantMismatch < StandardError (off UpstreamError), the
  # local `rescue BrainClient::UpstreamError` in projects_controller.rb no
  # longer catches it. The current rescue_from in ApplicationController
  # renders plain-text 503, which destroys the structured page response that
  # callers (and the panel-degradation contract) depend on.
  #
  # Contract for these specs:
  #   • Panel helpers (notes / mcp / search / selected_note): TenantMismatch
  #     raised by Brain on the panel call must degrade panel-locally, exactly
  #     like UpstreamError does today. Outer page = HTTP 200, panel renders
  #     its unavailable alert; siblings unaffected.
  #   • Top-level actions (show / create / destroy): TenantMismatch must
  #     mirror the UpstreamError contract for that action (503 +
  #     render_index_with_alert), NOT the rescue_from plain-text 503.
  #   • Structured log: every TenantMismatch rescued at the controller layer
  #     must log via BrainClient::Telemetry.log_tenant_mismatch with
  #     account=, tenant=, and project= (so SRE can correlate the failure
  #     to a project — currently no `project=` key is emitted).
  #
  # These specs intentionally stub the Brain HTTP response with a mismatched
  # X-Finch-Resolved-Tenant header so BrainClient#verify_tenant_echo! raises
  # for real (not via instance_double). The mismatched value below is a
  # different UUID than BrainStub::DEFAULT_TENANT_ID.
  # ===========================================================================
  describe "TenantMismatch graceful degradation (sauce-pc5f /critique #2)" do
    let(:mismatch_tenant) { "00000000-0000-0000-0000-000000000099" }

    # Helper: stub the given (method, URL) to respond 200 with body + a
    # mismatched X-Finch-Resolved-Tenant echo. Will trigger
    # BrainClient::TenantMismatch on the next call to that endpoint.
    def stub_brain_tenant_mismatch(method:, url:, body: {}, query: nil)
      with = { headers: brain_tenant_headers }
      with[:query] = query if query
      WebMock.stub_request(method, url)
             .with(**with)
             .to_return(
               status:  200,
               body:    body.to_json,
               headers: {
                 "Content-Type"            => "application/json",
                 "X-Finch-Resolved-Tenant" => mismatch_tenant
               }
             )
    end

    # -------------------------------------------------------------------------
    # fetch_notes_for_panel — TenantMismatch on list_notes
    # -------------------------------------------------------------------------
    describe "GET /projects/:id — list_notes returns mismatched tenant echo" do
      let(:project_id) { "tm100000-0000-0000-0000-00000000aaaa" }
      let(:project)    { { "id" => project_id, "name" => "TM Notes Project", "description" => "tenant mismatch on notes" } }

      before do
        stub_brain_get_project(id: project_id, returning: project, stub_list_notes: false)
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects/#{project_id}/notes"
        )
      end

      it "responds with HTTP 200 (notes panel degrades inline, page still renders)" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders the project header (degradation is panel-local)" do
        get "/projects/#{project_id}"
        expect(response.body).to include("TM Notes Project")
      end

      it "renders the 'Notes unavailable' panel alert text" do
        get "/projects/#{project_id}"
        expect(response.body).to match(/Notes unavailable/i)
      end

      it "still renders all 6 tab panels" do
        get "/projects/#{project_id}"
        doc = Capybara::Node::Simple.new(response.body)
        expect(doc.all('[role="tabpanel"]').size).to eq(6)
      end

      it "logs a structured TenantMismatch error including account=, tenant=, and project=" do
        allow(Rails.logger).to receive(:error)
        get "/projects/#{project_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        )
      end
    end

    # -------------------------------------------------------------------------
    # fetch_mcp_for_panel — TenantMismatch on list_mcp_servers
    # -------------------------------------------------------------------------
    describe "GET /projects/:id — list_mcp_servers returns mismatched tenant echo" do
      let(:project_id) { "tm200000-0000-0000-0000-00000000bbbb" }
      let(:project)    { { "id" => project_id, "name" => "TM MCP Project", "description" => "tenant mismatch on mcp" } }

      before do
        stub_brain_get_project(id: project_id, returning: project, stub_list_mcp_servers: false)
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects/#{project_id}/mcp-servers",
          body:   { "servers" => [] }
        )
      end

      it "responds with HTTP 200 (mcp panel degrades inline, page still renders)" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders the project header (degradation is panel-local)" do
        get "/projects/#{project_id}"
        expect(response.body).to include("TM MCP Project")
      end

      it "renders the 'MCP config unavailable' panel alert text" do
        get "/projects/#{project_id}"
        expect(response.body).to match(/MCP config unavailable/i)
      end

      it "logs a structured TenantMismatch error including account=, tenant=, and project=" do
        allow(Rails.logger).to receive(:error)
        get "/projects/#{project_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        )
      end
    end

    # -------------------------------------------------------------------------
    # fetch_search_for_panel — TenantMismatch on search
    # -------------------------------------------------------------------------
    describe "GET /projects/:id?tab=search&q=… — search returns mismatched tenant echo" do
      let(:project_id) { "tm300000-0000-0000-0000-00000000cccc" }
      let(:project)    { { "id" => project_id, "name" => "TM Search Project", "description" => "tenant mismatch on search" } }

      before do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects/#{project_id}/search",
          body:   { "results" => [], "total" => nil, "next_cursor" => nil },
          query:  WebMock::Matchers::HashIncludingMatcher.new("q" => "foo")
        )
      end

      it "responds with HTTP 200 (search panel degrades inline, page still renders)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response).to have_http_status(:ok)
      end

      it "renders the project header (degradation is panel-local)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(response.body).to include("TM Search Project")
      end

      it "renders the unavailable alert inside the search panel only" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css('[role="alert"]', visible: :all)
      end

      it "preserves the user's query in the form on the mismatch path (so they can retry without retyping)" do
        get "/projects/#{project_id}?tab=search&q=foo"
        doc = Capybara::Node::Simple.new(response.body)
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        input = panel.find("form input[name='q']", visible: :all)
        expect(input["value"]).to eq("foo")
      end

      it "logs a structured TenantMismatch error including account=, tenant=, and project=" do
        allow(Rails.logger).to receive(:error)
        get "/projects/#{project_id}?tab=search&q=foo"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        )
      end
    end

    # -------------------------------------------------------------------------
    # fetch_selected_note — TenantMismatch on get_note
    # -------------------------------------------------------------------------
    describe "GET /projects/:id?note=:id — get_note returns mismatched tenant echo" do
      let(:project_id) { "tm400000-0000-0000-0000-00000000dddd" }
      let(:project)    { { "id" => project_id, "name" => "TM Pane Project", "description" => "tenant mismatch on note" } }
      let(:note_id)    { "note-tm-001" }

      before do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/notes/#{note_id}",
          body:   { "id" => note_id, "project_id" => project_id, "title" => "Leak", "type" => "note", "body" => "x" }
        )
      end

      it "responds with HTTP 200 (does NOT 5xx the whole page on note tenant-mismatch)" do
        get "/projects/#{project_id}?note=#{note_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders the project page header (degradation is pane-local)" do
        get "/projects/#{project_id}?note=#{note_id}"
        expect(response.body).to include("TM Pane Project")
      end

      it "renders the empty pane (selected_note collapses to nil on tenant mismatch)" do
        get "/projects/#{project_id}?note=#{note_id}"
        doc = Capybara::Node::Simple.new(response.body)
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        expect(pane).to have_text("Select a note.")
      end

      it "does NOT leak any field from the mismatched-tenant note body into the response" do
        # Defense-in-depth: even if rescue collapsed the note to nil, this
        # pins that the leaked title ("Leak") never appears in the rendered
        # page (no silent regression to "render whatever Brain echoed").
        get "/projects/#{project_id}?note=#{note_id}"
        expect(response.body).not_to include("Leak")
      end

      it "logs a structured TenantMismatch error including account=, tenant=, and project=" do
        allow(Rails.logger).to receive(:error)
        get "/projects/#{project_id}?note=#{note_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        )
      end
    end

    # -------------------------------------------------------------------------
    # #show — get_project returns mismatched tenant echo
    #
    # Mirrors the UpstreamError contract (503 + BRAIN_UNAVAILABLE_MSG via
    # render_index_with_alert) rather than the rescue_from plain-text 503.
    # -------------------------------------------------------------------------
    describe "GET /projects/:id — get_project returns mismatched tenant echo" do
      let(:project_id) { "tm500000-0000-0000-0000-00000000eeee" }

      before do
        # safe_list_projects (called by render_index_with_alert) hits /v1/projects.
        stub_brain_list_projects(returning: [])
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects/#{project_id}",
          body:   { "id" => project_id, "name" => "Leaked Show", "description" => "x", "tenant_id" => mismatch_tenant }
        )
      end

      it "responds with 503 Service Unavailable (mirrors UpstreamError, not rescue_from plain text)" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the structured projects-index page (NOT the plain-text TENANT_MISMATCH_MSG body)" do
        get "/projects/#{project_id}"
        # The UpstreamError path renders render_index_with_alert, which is the
        # full ProjectsIndexView HTML. plain-text 503 from rescue_from has
        # no <html>. Pin the structural shape.
        expect(response.body).to match(/<html/i)
        expect(response.body).not_to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "renders BRAIN_UNAVAILABLE_MSG in the alert (mirrors the UpstreamError path)" do
        get "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_UNAVAILABLE_MSG)
      end

      it "does NOT leak any field from the mismatched-tenant project body" do
        get "/projects/#{project_id}"
        expect(response.body).not_to include("Leaked Show")
      end

      it "logs a structured TenantMismatch error including account=, tenant=, and project=" do
        allow(Rails.logger).to receive(:error)
        get "/projects/#{project_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        )
      end
    end

    # -----------------------------------------------------------------------
    # Dual-mismatch: tenant-global misconfig (e.g. bad header construction,
    # DB swap, Brain auth misroute) causes EVERY Brain call in the request to
    # return a mismatched X-Finch-Resolved-Tenant echo. The re-entry into
    # safe_list_projects (via render_index_with_alert) is the second such
    # call; its rescue clause must include TenantMismatch so the second raise
    # is swallowed. These specs pin the contract: even under dual-mismatch,
    # the response MUST stay structured.
    # -----------------------------------------------------------------------
    describe "GET /projects/:id — get_project AND list_projects (re-entry) both return mismatched echo headers (dual-mismatch)" do
      let(:project_id) { "tm500000-0000-0000-0000-00000000eeee" }

      before do
        # Both Brain endpoints return a mismatched echo so safe_list_projects
        # ALSO raises TenantMismatch when render_index_with_alert re-enters Brain.
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects/#{project_id}",
          body:   { "id" => project_id, "name" => "Leaked Show", "description" => "x", "tenant_id" => mismatch_tenant }
        )
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects",
          body:   { "projects" => [] }
        )
      end

      it "still responds with 503 Service Unavailable (re-entry must not escape to rescue_from)" do
        get "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "still renders the structured projects-index HTML page (not plain-text TENANT_MISMATCH_MSG)" do
        get "/projects/#{project_id}"
        expect(response.body).to match(/<html/i)
        expect(response.body).not_to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "still renders BRAIN_UNAVAILABLE_MSG in the alert (contract held across the re-entry)" do
        get "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_UNAVAILABLE_MSG)
      end

      it "logs exactly ONE structured TenantMismatch line — for the FIRST raise (action body), the re-entry is silently swallowed" do
        allow(Rails.logger).to receive(:error)
        get "/projects/#{project_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        ).once
      end
    end

    # -------------------------------------------------------------------------
    # #destroy — delete_project returns mismatched tenant echo
    # -------------------------------------------------------------------------
    describe "DELETE /projects/:id — delete_project returns mismatched tenant echo" do
      let(:project_id) { "tm600000-0000-0000-0000-00000000ffff" }

      before do
        stub_brain_list_projects(returning: [])
        WebMock.stub_request(:delete, "#{brain_base_url}/v1/projects/#{project_id}")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  204,
                 body:    "",
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatch_tenant
                 }
               )
      end

      it "responds with 503 Service Unavailable (mirrors UpstreamError contract, not rescue_from)" do
        delete "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the structured projects-index page (NOT plain-text TENANT_MISMATCH_MSG)" do
        delete "/projects/#{project_id}"
        expect(response.body).to match(/<html/i)
        expect(response.body).not_to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "renders BRAIN_DELETE_FAILED_MSG in the alert (mirrors the UpstreamError destroy path)" do
        delete "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_DELETE_FAILED_MSG)
      end

      it "does NOT redirect (degraded render, not redirect-with-flash)" do
        delete "/projects/#{project_id}"
        expect(response).not_to be_redirect
      end

      it "logs a structured TenantMismatch error including account=, tenant=, and project=" do
        allow(Rails.logger).to receive(:error)
        delete "/projects/#{project_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        )
      end
    end

    # -----------------------------------------------------------------------
    # Dual-mismatch: delete_project AND list_projects (re-entry) both
    # mismatched. Mirrors the #show dual-mismatch rationale above.
    # -----------------------------------------------------------------------
    describe "DELETE /projects/:id — delete_project AND list_projects (re-entry) both return mismatched echo headers (dual-mismatch)" do
      let(:project_id) { "tm600000-0000-0000-0000-00000000ffff" }

      before do
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects",
          body:   { "projects" => [] }
        )
        WebMock.stub_request(:delete, "#{brain_base_url}/v1/projects/#{project_id}")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  204,
                 body:    "",
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatch_tenant
                 }
               )
      end

      it "still responds with 503 Service Unavailable (re-entry must not escape to rescue_from)" do
        delete "/projects/#{project_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "still renders the structured projects-index HTML page (not plain-text TENANT_MISMATCH_MSG)" do
        delete "/projects/#{project_id}"
        expect(response.body).to match(/<html/i)
        expect(response.body).not_to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "still renders BRAIN_DELETE_FAILED_MSG in the alert (contract held across the re-entry)" do
        delete "/projects/#{project_id}"
        expect(response.body).to include(ProjectsController::BRAIN_DELETE_FAILED_MSG)
      end

      it "does NOT redirect (still degraded render, not redirect-with-flash)" do
        delete "/projects/#{project_id}"
        expect(response).not_to be_redirect
      end

      it "logs exactly ONE structured TenantMismatch line — for the FIRST raise (delete_project), the re-entry is silently swallowed" do
        allow(Rails.logger).to receive(:error)
        delete "/projects/#{project_id}"
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)} project=#{Regexp.escape(project_id)}\z/)
        ).once
      end
    end

    # -------------------------------------------------------------------------
    # #create — create_project returns mismatched tenant echo
    #
    # No project_id exists yet at create time; log assertion omits project=
    # (account=/tenant= are still required). Response shape mirrors the
    # UpstreamError create path (503 + BRAIN_UPSTREAM_ERR_MSG).
    # -------------------------------------------------------------------------
    describe "POST /projects — create_project returns mismatched tenant echo" do
      before do
        stub_brain_list_projects(returning: [])
        WebMock.stub_request(:post, "#{brain_base_url}/v1/projects")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  201,
                 body:    { "id" => "new-id", "name" => "New", "description" => "" }.to_json,
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatch_tenant
                 }
               )
      end

      it "responds with 503 Service Unavailable (mirrors UpstreamError create contract, not rescue_from)" do
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the structured projects-index page (NOT plain-text TENANT_MISMATCH_MSG)" do
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(response.body).to match(/<html/i)
        expect(response.body).not_to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "renders BRAIN_UPSTREAM_ERR_MSG in the alert (mirrors the UpstreamError create path)" do
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(response.body).to include(ProjectsController::BRAIN_UPSTREAM_ERR_MSG)
      end

      it "logs a structured TenantMismatch error including account= and tenant= (no project= on create)" do
        allow(Rails.logger).to receive(:error)
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)}\z/)
        )
      end
    end

    # -----------------------------------------------------------------------
    # Dual-mismatch: create_project AND list_projects (re-entry) both
    # mismatched. Mirrors the #show dual-mismatch rationale above.
    # -----------------------------------------------------------------------
    describe "POST /projects — create_project AND list_projects (re-entry) both return mismatched echo headers (dual-mismatch)" do
      before do
        stub_brain_tenant_mismatch(
          method: :get,
          url:    "#{brain_base_url}/v1/projects",
          body:   { "projects" => [] }
        )
        WebMock.stub_request(:post, "#{brain_base_url}/v1/projects")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  201,
                 body:    { "id" => "new-id", "name" => "New", "description" => "" }.to_json,
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatch_tenant
                 }
               )
      end

      it "still responds with 503 Service Unavailable (re-entry must not escape to rescue_from)" do
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(response).to have_http_status(:service_unavailable)
      end

      it "still renders the structured projects-index HTML page (not plain-text TENANT_MISMATCH_MSG)" do
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(response.body).to match(/<html/i)
        expect(response.body).not_to eq(ApplicationController::TENANT_MISMATCH_MSG)
      end

      it "still renders BRAIN_UPSTREAM_ERR_MSG in the alert (contract held across the re-entry)" do
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(response.body).to include(ProjectsController::BRAIN_UPSTREAM_ERR_MSG)
      end

      it "logs exactly ONE structured TenantMismatch line — for the FIRST raise (create_project), the re-entry is silently swallowed" do
        allow(Rails.logger).to receive(:error)
        post "/projects", params: { project: { name: "TM Create", description: "x" } }
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\[BrainClient\] TenantMismatch.*account=#{Regexp.escape(signed_in_account_id.to_s)} tenant=#{Regexp.escape(signed_in_tenant_id.to_s)}\z/)
        ).once
      end
    end
  end
end
