# frozen_string_literal: true

# MCP tab system spec.
#
# Capybara-guarded so the default suite doesn't abort if capybara is absent
# (mirrors notes_tab_spec.rb and search_tab_spec.rb).
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "MCP tab system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "MCP tab UI", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    let(:project_id) { "5ea00000-0000-0000-0000-0000000011aa" }
    let(:explore_server_inactive) do
      {
        "server_id"   => "explore",
        "active"      => false,
        "description" => nil,
        "updated_at"  => nil
      }
    end
    let(:admin_server_active) do
      {
        "server_id"   => "admin",
        "active"      => true,
        "description" => "Admin server",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end
    let(:project) do
      { "id" => project_id, "name" => "MCP Project", "description" => "mcp test" }
    end

    # ---------------------------------------------------------------------------
    # Shared Brain stub helpers — MCP-specific (not yet in BrainStub module)
    # ---------------------------------------------------------------------------

    def brain_mcp_logs_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/mcp-logs"
    end

    # `stub_brain_list_mcp_servers(project_id:, returning:)` is provided by
    # the BrainStub module — use it directly with `project_id: project_id`.

    def stub_brain_list_mcp_logs(returning:)
      WebMock.stub_request(:get, brain_mcp_logs_url)
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    { "logs" => returning, "next_cursor" => nil }.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    # -------------------------------------------------------------------------
    # S1: MCP tab renders server rows
    # -------------------------------------------------------------------------
    describe "S1: MCP tab renders server rows" do
      it "shows the mcp tab as active and renders both server row frames" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ explore_server_inactive, admin_server_active ])

        visit "/projects/#{project_id}?tab=mcp"

        expect(page).to have_css('[role="tab"][aria-selected="true"]', text: /mcp/i)
        expect(page).to have_css('turbo-frame#mcp-server-explore')
        expect(page).to have_css('turbo-frame#mcp-server-admin')
      end

      it "each row is a link targeting the right-pane mcp-server-detail frame (master/detail refactor)" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ explore_server_inactive, admin_server_active ])

        visit "/projects/#{project_id}?tab=mcp"

        # Rows are clickable links into the detail pane — no inline form in the row.
        expect(page).to have_css(
          'turbo-frame#mcp-server-explore a[data-turbo-frame="mcp-server-detail"]',
          visible: :all
        )
        expect(page).to have_css(
          'turbo-frame#mcp-server-admin a[data-turbo-frame="mcp-server-detail"]',
          visible: :all
        )
        # Rows have NO inline form (edit form lives in the right pane).
        expect(page).not_to have_css('turbo-frame#mcp-server-explore form', visible: :all)
        expect(page).not_to have_css('turbo-frame#mcp-server-admin form',   visible: :all)
      end
    end

    # -------------------------------------------------------------------------
    # S2: Right pane shows placeholder on initial render
    # -------------------------------------------------------------------------
    describe "S2: initial render shows placeholder in the right pane" do
      it "renders the empty placeholder inside turbo-frame#mcp-server-detail on direct ?tab=mcp load" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ explore_server_inactive, admin_server_active ])

        visit "/projects/#{project_id}?tab=mcp"

        # Right pane shows the placeholder — no preload.
        within("turbo-frame#mcp-server-detail") do
          expect(page).to have_text("Select a server to configure.")
          expect(page).not_to have_css('[name="server[description]"]', visible: :all)
          expect(page).not_to have_css('input[type="checkbox"][name="server[active]"]', visible: :all)
        end
      end
    end

    # -------------------------------------------------------------------------
    # S3: Clicking a row loads that server's detail in the right pane
    # S3 and S5 interactions are covered in depth by the "MCP servers
    # master/detail UI" describe block (see bottom of file). These specs
    # assert the left→right navigation contract at the system level only.
    # -------------------------------------------------------------------------
    describe "S3: clicking a row navigates the right pane to that server" do
      it "loads the admin server detail form when the admin row is clicked" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ explore_server_inactive, admin_server_active ])

        visit "/projects/#{project_id}?tab=mcp"

        find('turbo-frame#mcp-server-admin a[data-turbo-frame="mcp-server-detail"]').click

        within("turbo-frame#mcp-server-detail") do
          expect(page).to have_field("server[description]", with: admin_server_active["description"].to_s)
        end
      end
    end

    # -------------------------------------------------------------------------
    # S4: Brain unavailable — panel shows alert
    # -------------------------------------------------------------------------
    describe "S4: Brain unavailable on list_mcp_servers" do
      it "renders an inline alert 'MCP config unavailable' inside the mcp panel" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers_unavailable(project_id: project_id)

        visit "/projects/#{project_id}?tab=mcp"

        # Project header still renders.
        expect(page).to have_content("MCP Project")

        # The panel shows the inline unavailability alert (not a full-page error).
        expect(page).to have_css(
          '[data-tab-panel="mcp"] [role="alert"]',
          text: /MCP config unavailable/i
        )
      end
    end

    # -------------------------------------------------------------------------
    # S5: Brain PATCH error — right pane shows error (left row unchanged)
    # -------------------------------------------------------------------------
    describe "S5: Brain PATCH validation error — right pane shows error" do
      it "renders an error alert in the right pane and leaves the left row intact" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ explore_server_inactive ])
        stub_brain_update_mcp_server_validation_error(project_id: project_id, server_id: "explore")

        visit "/projects/#{project_id}?tab=mcp"

        # Click the server row to load its form into the right pane.
        find('turbo-frame#mcp-server-explore a[data-turbo-frame="mcp-server-detail"]').click

        within("turbo-frame#mcp-server-detail") do
          click_on("Save")
        end

        # Error appears in the right pane (detail frame).
        expect(page).to have_css(
          'turbo-frame#mcp-server-detail [role="alert"]',
          text: /rejected|invalid|check your input/i,
          wait: 5
        )
        # Left row has no alert — only the right pane was replaced.
        expect(page).not_to have_css('turbo-frame#mcp-server-explore [role="alert"]')
      end
    end

    # -------------------------------------------------------------------------
    # S6: MCP Logs tab — empty state
    # -------------------------------------------------------------------------
    describe "S6: MCP Logs tab — empty state" do
      it "shows 'No calls yet.' when Brain returns an empty logs list" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])
        stub_brain_list_mcp_logs(returning: [])

        visit "/projects/#{project_id}?tab=mcp_logs"

        # The mcp_logs tab is active.
        expect(page).to have_css('[role="tab"][aria-selected="true"]', text: /logs/i)

        # Wait for the lazy turbo_frame to load and show the empty state.
        expect(page).to have_css(
          'turbo-frame#mcp-logs',
          text: "No calls yet.",
          wait: 5
        )
      end
    end

    # -------------------------------------------------------------------------
    # S7: MCP Logs tab — shows log rows
    # -------------------------------------------------------------------------
    describe "S7: MCP Logs tab — log row renders tool name and status badge" do
      let(:log_entry) do
        {
          "id"          => "log-abc-001",
          "server_id"   => "explore",
          "tool_name"   => "search",
          "has_error"   => false,
          "duration_ms" => 42,
          "created_at"  => "2026-01-01T10:00:00Z"
        }
      end

      it "shows the tool name 'search' and an 'OK' status badge" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])
        stub_brain_list_mcp_logs(returning: [ log_entry ])

        visit "/projects/#{project_id}?tab=mcp_logs"

        # Wait for the lazy frame to load.
        expect(page).to have_css('turbo-frame#mcp-logs table', wait: 5)

        within("turbo-frame#mcp-logs") do
          expect(page).to have_content("search")
          expect(page).to have_content("OK")
          expect(page).to have_no_content("Error")
        end
      end

      it "shows '42ms' duration for a log with duration_ms: 42" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])
        stub_brain_list_mcp_logs(returning: [ log_entry ])

        visit "/projects/#{project_id}?tab=mcp_logs"

        expect(page).to have_css('turbo-frame#mcp-logs table', wait: 5)

        within("turbo-frame#mcp-logs") do
          expect(page).to have_content("42ms")
        end
      end
    end

    # -------------------------------------------------------------------------
    # S8: MCP Logs tab — lazy frame loads on JS tab switch
    # -------------------------------------------------------------------------
    describe "S8: MCP Logs tab — lazy frame loads on JS tab switch" do
      let(:log_entry) do
        {
          "id"          => "log-abc-002",
          "server_id"   => "explore",
          "tool_name"   => "search",
          "has_error"   => false,
          "duration_ms" => 10,
          "created_at"  => "2026-01-01T10:00:00Z"
        }
      end

      it "defers the mcp-logs request until the MCP Logs tab is clicked" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])

        visit "/projects/#{project_id}?tab=mcp"

        # Stub AFTER page load so we can assert it was not called eagerly.
        stub_brain_list_mcp_logs(returning: [ log_entry ])

        click_on("MCP Logs")

        # Wait for the lazy turbo-frame to load and render the tool name.
        expect(page).to have_css('turbo-frame#mcp-logs', text: "search", wait: 5)

        # The frame must have triggered exactly one request to Brain.
        expect(WebMock).to have_requested(:get, brain_mcp_logs_url).once
      end
    end

    # -------------------------------------------------------------------------
    # S9: MCP Logs tab — clicking a row navigates the right-pane frame
    #
    # Pattern mirrors the search-results -> note-pane flow: each log row is a
    # link with data-turbo-frame="mcp-log-detail". Turbo intercepts the click
    # and replaces only #mcp-log-detail with the response from
    # GET /projects/:project_id/mcp_logs/:id.
    # -------------------------------------------------------------------------
    describe "S9: MCP Logs tab — clicking a row populates the right-pane detail frame" do
      let(:log_id)    { "log-detail-aaaa-1111" }
      let(:log_entry) do
        {
          "id"          => log_id,
          "server_id"   => "explore",
          "tool_name"   => "search_assets",
          "has_error"   => false,
          "duration_ms" => 99,
          "created_at"  => "2026-01-01T10:00:00Z"
        }
      end
      let(:log_detail) do
        {
          "id"          => log_id,
          "project_id"  => project_id,
          "server_id"   => "explore",
          "tool_name"   => "search_assets",
          "principal"   => nil,
          "duration_ms" => 99,
          "input"       => { "query" => "alpha" },
          "output"      => { "results" => [] },
          "output_size" => 17,
          "has_error"   => false,
          "error"       => nil,
          "created_at"  => "2026-01-01T10:00:00Z"
        }
      end

      it "loads log detail into turbo-frame#mcp-log-detail when the row is clicked" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])
        stub_brain_list_mcp_logs(returning: [ log_entry ])
        stub_brain_get_mcp_log(project_id: project_id, log_id: log_id, returning: log_detail)

        visit "/projects/#{project_id}?tab=mcp_logs"

        # Wait for the table.
        expect(page).to have_css('turbo-frame#mcp-logs table', wait: 5)

        # Click the log row's link (the one targeting mcp-log-detail).
        within('turbo-frame#mcp-logs') do
          find('a[data-turbo-frame="mcp-log-detail"]', match: :first).click
        end

        # The right-pane frame is replaced with the detail body — assert the
        # tool name renders inside #mcp-log-detail (not just anywhere on the
        # page; the table also renders it).
        expect(page).to have_css(
          'turbo-frame#mcp-log-detail',
          text: "search_assets",
          wait: 5
        )
      end

      it "shows an error notice in the right pane when Brain is unavailable for the detail call" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])
        stub_brain_list_mcp_logs(returning: [ log_entry ])
        stub_brain_get_mcp_log_unavailable(project_id: project_id, log_id: log_id)

        visit "/projects/#{project_id}?tab=mcp_logs"

        expect(page).to have_css('turbo-frame#mcp-logs table', wait: 5)

        within('turbo-frame#mcp-logs') do
          find('a[data-turbo-frame="mcp-log-detail"]', match: :first).click
        end

        # The right pane shows an alert (no detail body).
        expect(page).to have_css(
          'turbo-frame#mcp-log-detail [role="alert"]',
          wait: 5
        )
      end
    end

    # -------------------------------------------------------------------------
    # Tab-switch hide/show contract (findings 9, 69)
    #
    # tabs_controller.js toggles the `hidden` class on every [data-tab-panel]
    # in scope so that exactly the active tab's panel is visible. Pin both
    # halves of that contract: the clicked tab's panel becomes visible AND
    # all other panels are hidden.
    # -------------------------------------------------------------------------
    describe "tab-switch hide/show contract" do
      it "shows the MCP panel and hides the other panels when the MCP tab is clicked" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ admin_server_active ])

        # Land on the notes tab so MCP is initially the inactive panel.
        visit "/projects/#{project_id}?tab=notes"

        # Notes panel is visible (not hidden); MCP panel exists in DOM but is hidden.
        expect(page).to have_css('[data-tab-panel~="notes"]:not(.hidden)', visible: :all)
        expect(page).to have_css('[data-tab-panel~="mcp"].hidden', visible: :all)

        # Click the MCP tab via its data-tab attribute (avoids substring matching
        # "MCP" in "MCP Logs").
        find('[role="tab"][data-tab="mcp"]').click

        # After click: MCP panel visible, notes panel hidden.
        expect(page).to have_css('[data-tab-panel~="mcp"]:not(.hidden)', visible: :all, wait: 5)
        expect(page).to have_css('[data-tab-panel~="notes"].hidden', visible: :all)
      end

      it "marks aria-selected=true on the clicked tab and aria-selected=false on the others" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_list_mcp_servers(project_id: project_id, returning: [ admin_server_active ])

        visit "/projects/#{project_id}?tab=notes"

        # Initial state: notes selected.
        expect(page).to have_css('[role="tab"][aria-selected="true"][data-tab="notes"]', visible: :all)

        find('[role="tab"][data-tab="mcp"]').click

        # After click: only the mcp tab has aria-selected=true; the others are false.
        expect(page).to have_css('[role="tab"][aria-selected="true"][data-tab="mcp"]', visible: :all, wait: 5)
        expect(page).to have_css('[role="tab"][aria-selected="false"][data-tab="notes"]', visible: :all)
      end
    end
  end

  RSpec.describe "MCP servers master/detail UI", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    let(:project_id) { "5ea00000-0000-0000-0000-00000000fc11" }
    let(:project) do
      { "id" => project_id, "name" => "MCP-Master-Detail Project", "description" => "mcp ui" }
    end

    let(:explore_server) do
      {
        "server_id"   => "explore",
        "active"      => true,
        "description" => "Exploration server",
        "updated_at"  => "2026-01-01T00:00:00Z"
      }
    end

    let(:admin_server) do
      {
        "server_id"   => "admin",
        "active"      => false,
        "description" => "Admin server",
        "updated_at"  => "2026-01-02T00:00:00Z"
      }
    end

    def brain_mcp_servers_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/mcp-servers"
    end

    def brain_mcp_server_url(sid)
      "#{brain_mcp_servers_url}/#{sid}"
    end

    def stub_mcp_list(servers:)
      # Enrich each fixture with tenant_id so the controller's instance-level
      # authorize! can read it from the listed server and pass the
      # ApplicationPolicy tenant pre_check.
      enriched = servers.map { |s| enrich_mcp_server_fixture(s) }
      WebMock.stub_request(:get, brain_mcp_servers_url)
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    { "servers" => enriched }.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    def stub_mcp_update_ok(sid, returning:)
      WebMock.stub_request(:patch, brain_mcp_server_url(sid))
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  200,
               body:    returning.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    def stub_mcp_update_validation_error(sid, message: "description too long")
      WebMock.stub_request(:patch, brain_mcp_server_url(sid))
             .with(headers: brain_tenant_headers)
             .to_return(
               status:  422,
               body:    { "error" => { "code" => "invalid_request", "message" => message } }.to_json,
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    describe "clicking a left-column server row loads its edit form into the right pane" do
      it "navigates the mcp-server-detail Turbo Frame to the clicked server's edit form" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_mcp_list(servers: [ explore_server, admin_server ])

        visit "/projects/#{project_id}?tab=mcp"

        expect(page).to have_css('[role="tab"][aria-selected="true"]', text: /mcp/i)

        # Right pane initially shows placeholder, not preloaded form.
        within("turbo-frame#mcp-server-detail") do
          expect(page).to have_text("Select a server to configure.")
          expect(page).not_to have_css('[name="server[description]"]')
        end

        find("turbo-frame#mcp-server-admin a[data-turbo-frame='mcp-server-detail']").click

        within("turbo-frame#mcp-server-detail") do
          expect(page).to have_field("server[description]", with: "Admin server")
        end
      end
    end

    describe "submitting the edit form with valid data updates BOTH frames" do
      it "replaces mcp-server-detail (right pane) and mcp-server-{id} (left row) in one Turbo Stream" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])

        updated_explore = explore_server.merge(
          "description" => "Updated description",
          "updated_at"  => "2022-07-04T14:30:00Z"
        )
        stub_mcp_update_ok("explore", returning: updated_explore)
        stub_mcp_list(servers: [ explore_server ])

        visit "/projects/#{project_id}?tab=mcp"

        # Click the server row to load its form into the right pane.
        find('turbo-frame#mcp-server-explore a[data-turbo-frame="mcp-server-detail"]').click

        within("turbo-frame#mcp-server-detail") do
          fill_in "server[description]", with: "Updated description"
          click_button("Save")
        end

        within("turbo-frame#mcp-server-detail") do
          expect(page).to have_field("server[description]", with: "Updated description")
        end

        expect(page).to have_css('turbo-frame#mcp-server-explore')

        within('turbo-frame#mcp-server-explore') do
          expect(page).to have_text("4 JUL 2022 14:30")
        end
      end
    end

    describe "submitting the edit form with invalid data shows an error in the right pane only" do
      it "renders [role='alert'] in the right pane and leaves the left row unchanged" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_mcp_list(servers: [ explore_server ])
        stub_mcp_update_validation_error("explore", message: "description too long")

        visit "/projects/#{project_id}?tab=mcp"

        # Click the server row to load its form into the right pane.
        find('turbo-frame#mcp-server-explore a[data-turbo-frame="mcp-server-detail"]').click

        within("turbo-frame#mcp-server-detail") do
          fill_in "server[description]", with: "x" * 9999
          click_button("Save")
        end

        within("turbo-frame#mcp-server-detail") do
          expect(page).to have_css('[role="alert"]', text: /update rejected/i)
        end

        within('turbo-frame#mcp-server-explore') do
          expect(page).to have_text("explore")
          expect(page).not_to have_css('[role="alert"]')
        end
      end
    end
  end
end
