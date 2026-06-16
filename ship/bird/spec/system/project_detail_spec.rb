# frozen_string_literal: true

# Project detail system spec — tab shell + delete flow.
#
# Capybara-guarded so the default suite doesn't abort if capybara is absent.
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Project detail system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Project detail UI", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    let(:project_id) { "5e2ef45a-0000-0000-0000-222222222222" }
    let(:project) do
      { "id" => project_id, "name" => "Tabbed Project", "description" => "system test project" }
    end

    it "renders the page header with project name and all 5 tab labels" do
      stub_brain_get_project(id: project_id, returning: project)

      visit "/projects/#{project_id}"

      expect(page).to have_content("Tabbed Project")
      expect(page).to have_content(/notes/i)
      expect(page).to have_content(/documents/i)
      expect(page).to have_content(/search/i)
      expect(page).to have_content(/mcp/i)
      expect(page).to have_content(/mcp logs/i)
    end

    it "shows the Documents panel by default and hides the others" do
      stub_brain_get_project(id: project_id, returning: project)

      visit "/projects/#{project_id}"

      expect(page).to have_css('[role="tabpanel"][data-tab-panel="source_docs"]:not(.hidden)', visible: :all)
      expect(page).to have_css('[role="tabpanel"][data-tab-panel="search"].hidden', visible: :all)
    end

    it "switches to the Search tab on click and updates the URL without full page reload" do
      stub_brain_get_project(id: project_id, returning: project)

      visit "/projects/#{project_id}"

      # Tag the page so we can detect a full reload (would clear window.__sauce_marker).
      page.execute_script("window.__sauce_marker = 'before-click'")

      click_on("Search", match: :first)

      expect(page).to have_current_path("/projects/#{project_id}?tab=search", ignore_query: false)
      # No full reload: the marker survives.
      expect(page.evaluate_script("window.__sauce_marker")).to eq("before-click")
      expect(page).to have_css('[role="tab"][aria-selected="true"]', text: "Search")
    end

    it "renders the requested tab on first paint when ?tab=mcp_logs is in the URL" do
      stub_brain_get_project(id: project_id, returning: project)

      visit "/projects/#{project_id}?tab=mcp_logs"

      expect(page).to have_css('[role="tab"][aria-selected="true"]', text: "MCP Logs")
    end

    it "deletes the project via the delete button and lands on /projects with a notice" do
      stub_brain_get_project(id: project_id, returning: project)
      stub_brain_delete_project(id: project_id)
      stub_brain_list_projects(returning: [])

      visit "/projects/#{project_id}"

      # Click the "Delete project" button to open the confirmation dialog.
      click_on("Delete project")

      # Confirmation dialog opens.
      expect(page).to have_css("dialog[open]")

      # Submit the delete confirmation. Use the submit button inside the dialog.
      # Verify dialog_controller#submit disables the button (synchronous JS check before navigation).
      within("dialog[open]") do
        submit_btn = find('button[type="submit"]')
        disabled_after_click = page.evaluate_script(
          "(btn => { btn.form.dispatchEvent(new Event('submit', {bubbles: true, cancelable: true})); return btn.disabled; })(arguments[0])",
          submit_btn
        )
        expect(disabled_after_click).to be true
      end

      expect(page).to have_current_path("/projects", ignore_query: true)
      expect(page).to have_content(/project deleted/i)
    end

    # -------------------------------------------------------------------------
    # Multi-name panel feature (PR-115 #42)
    #
    # tabs_controller.js#activate splits data-tab-panel on " " and toggles
    # `hidden` based on whether the active tab name is in that list. The
    # right-column shared note pane uses `data-tab-panel="notes source_docs search"` so
    # one DOM node is visible for BOTH the notes and search tabs.
    #
    # The view spec at spec/views/project_show_view_spec.rb pins the static
    # markup; this spec exercises the JS-driven runtime visibility transitions.
    # -------------------------------------------------------------------------
    describe "shared note pane visible across notes+search tabs (multi-name data-tab-panel)" do
      it "keeps the shared notes/search pane visible on notes, on search, and hides it on mcp" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_mcp_servers(project_id: project_id, returning: [])

        # Land on notes — the shared pane is the only one with the multi-name
        # value 'notes search'. Match exactly so we don't pick up the
        # single-name 'notes' or 'search' panels.
        visit "/projects/#{project_id}?tab=notes"

        shared_pane_selector = '[data-tab-panel="notes source_docs search"]'

        # The shared pane is visible when notes is active.
        expect(page).to have_css("#{shared_pane_selector}:not(.hidden)", visible: :all)

        # Switch to the search tab — same shared pane stays visible.
        find('[role="tab"][data-tab="search"]').click
        expect(page).to have_css(
          "#{shared_pane_selector}:not(.hidden)",
          visible: :all,
          wait:    5
        )

        # Switch to the MCP tab — the shared pane becomes hidden.
        find('[role="tab"][data-tab="mcp"]').click
        expect(page).to have_css(
          "#{shared_pane_selector}.hidden",
          visible: :all,
          wait:    5
        )
      end
    end

    it "cancels the delete dialog and remains on the project detail page" do
      stub_brain_get_project(id: project_id, returning: project)

      visit "/projects/#{project_id}"

      # Click the "Delete project" button to open the confirmation dialog.
      click_on("Delete project")

      # Confirmation dialog opens.
      expect(page).to have_css("dialog[open]")

      # Click the Cancel button inside the dialog.
      within("dialog[open]") do
        click_on("Cancel")
      end

      # Dialog is closed.
      expect(page).to have_css("dialog:not([open])", visible: :all)

      # Still on the project detail page.
      expect(page).to have_current_path("/projects/#{project_id}", ignore_query: true)
    end
  end
end
