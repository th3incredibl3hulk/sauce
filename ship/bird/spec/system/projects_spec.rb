# frozen_string_literal: true

# Projects UI system spec (full browser flow).
#
# Uses a capybara-guard pattern: graceful skip when capybara is absent from
# the bundle, so the default `bundle exec rspec` suite doesn't abort on
# type: :system load errors.
#
# Dialog implementation note:
#   The spec expects the native <dialog> HTML element driven by a Stimulus
#   controller (dialog_controller.js). Cuprite supports showModal() / close()
#   via CDP. The assertions use `have_css("dialog[open]")` to test open state.
#   If a Cuprite incompatibility with <dialog> is encountered, fall back to
#   a <div data-state="open"> pattern and update the CSS selector here.
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Projects UI system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Projects UI", type: :system do
    let(:finch_project_uuid) { "5e2ef45a-0000-0000-0000-111111111111" }

    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    it "lists projects and lets user create one" do
      # --- arrange stubs for the full flow ---
      stub_brain_list_projects(returning: [])
      stub_brain_create_project(
        name:        "Demo project",
        description: "for testing",
        returning:   { "id" => finch_project_uuid, "name" => "Demo project", "description" => "for testing" }
      )
      stub_brain_get_project(
        id:        finch_project_uuid,
        returning: { "id" => finch_project_uuid, "name" => "Demo project", "description" => "for testing" }
      )

      # --- visit index and see empty state ---
      visit "/projects"
      expect(page).to have_content(/no projects yet/i)

      # --- open the modal ---
      click_on "+ New Project"
      # Native <dialog> with showModal() renders as dialog[open].
      expect(page).to have_css("dialog[open]")

      # --- fill in the form and submit ---
      within("dialog") do
        fill_in "Name", with: "Demo project"
        fill_in "Use case", with: "for testing"
        click_on "Create"
      end

      # --- lands on project detail page ---
      expect(page).to have_current_path("/projects/#{finch_project_uuid}", ignore_query: true)
      expect(page).to have_content("Demo project")
      expect(page).to have_css('[role="tab"]', text: "Notes")
    end

    # sauce-lsly (a): dialog must be dismissed after a successful create.
    # The 303 See Other redirect is required for Turbo Drive to treat the
    # POST response as a navigation (GET semantics), which closes the modal.
    # A 302 causes Turbo to leave the dialog open.
    it "dismisses the dialog after a successful create" do
      stub_brain_list_projects(returning: [])
      stub_brain_create_project(
        name:        "Dialog Dismiss Test",
        description: "checking dialog closes",
        returning:   { "id" => finch_project_uuid, "name" => "Dialog Dismiss Test", "description" => "checking dialog closes" }
      )
      stub_brain_get_project(
        id:        finch_project_uuid,
        returning: { "id" => finch_project_uuid, "name" => "Dialog Dismiss Test", "description" => "checking dialog closes",
                     "tenant_id" => BrainStub::DEFAULT_TENANT_ID }
      )

      visit "/projects"
      click_on "+ New Project"
      expect(page).to have_css("dialog[open]")

      within("dialog") do
        fill_in "Name", with: "Dialog Dismiss Test"
        fill_in "Use case", with: "checking dialog closes"
        click_on "Create"
      end

      # After a 303 redirect, Turbo Drive navigates to the project show page.
      # The dialog must not be present in the destination DOM.
      expect(page).to have_current_path("/projects/#{finch_project_uuid}", ignore_query: true)
      expect(page).to have_no_css("dialog[open]")
      expect(page).to have_content("Project created successfully.")
    end

    # ----- page-chrome + Cancel + retry contract -------
    #
    # The 422 path on POST /projects must keep the projects index chrome
    # intact (header, "+ New Project" button, project cards / empty state)
    # while the dialog re-renders with the user's typed values and an error.
    # Cancel must close the dialog and leave the user on the intact /projects
    # page. After Cancel, "+ New Project" must reopen a fresh empty dialog,
    # and a subsequent valid submit must succeed.
    it "keeps page chrome, allows Cancel, and supports retry after a Brain validation error" do
      stub_brain_list_projects(returning: [])
      stub_brain_create_project_validation_error

      visit "/projects"
      expect(page).to have_content("Projects")        # page header chrome
      expect(page).to have_button("+ New Project")    # CTA chrome
      expect(page).to have_content(/no projects yet/i) # empty-state copy chrome

      click_on "+ New Project"
      expect(page).to have_css("dialog[open]")

      within("dialog") do
        fill_in "Name", with: "My New Project"
        fill_in "Use case", with: "A great description"
        click_on "Create"
      end

      # Wait on the inline alert (UI side-effect) before asserting state to
      # avoid racing the Turbo frame replace (per project memory
      # feedback_bird_webmock_after_debounced_js).
      expect(page).to have_css("[role='alert']")

      # CONTRACT 1: page chrome survives the 422 — header, "+ New Project"
      # button, and the empty-state copy must still be present in the DOM.
      expect(page).to have_content("Projects")
      expect(page).to have_button("+ New Project")
      expect(page).to have_content(/no projects yet/i)

      # CONTRACT 2: dialog open with typed values preserved + error visible.
      expect(page).to have_css("dialog[open]")
      # Verify dialog is promoted to modal (close()+showModal() in dialog_controller#connect
      # re-promotes a server-rendered `<dialog open>` after a 422 re-render).
      expect(page.evaluate_script("document.querySelector('dialog[open]')?.matches(':modal')")).to be true
      expect(page).to have_field("Name", with: "My New Project")
      expect(page).to have_field("Use case", with: "A great description")
      expect(page).to have_content(ProjectsController::BRAIN_REJECTED_MSG)

      # CONTRACT 3: Cancel closes the dialog and returns the user to the
      # intact /projects page (no dialog[open], no error banner).
      within("dialog") { click_on "Cancel" }
      expect(page).to have_no_css("dialog[open]")
      expect(page).to have_content("Projects")
      expect(page).to have_button("+ New Project")
      expect(page).to have_no_css("[role='alert']")

      # CONTRACT 4: reopening "+ New Project" yields a fresh empty dialog.
      click_on "+ New Project"
      expect(page).to have_css("dialog[open]")
      expect(page).to have_field("Name", with: "")
      expect(page).to have_field("Use case", with: "")

      # CONTRACT 4 (cont.): a valid submit then succeeds and lands on the
      # project show page. We swap the error stub for a success stub.
      WebMock.reset!
      stub_brain_list_projects(returning: [])
      stub_brain_create_project(
        name:        "Demo project",
        description: "for testing",
        returning:   { "id" => finch_project_uuid, "name" => "Demo project", "description" => "for testing" }
      )
      stub_brain_get_project(
        id:        finch_project_uuid,
        returning: { "id" => finch_project_uuid, "name" => "Demo project", "description" => "for testing" }
      )

      within("dialog") do
        fill_in "Name", with: "Demo project"
        fill_in "Use case", with: "for testing"
        click_on "Create"
      end

      expect(page).to have_current_path("/projects/#{finch_project_uuid}", ignore_query: true)
      expect(page).to have_content("Demo project")
    end

    # CONTRACT 5: submit-again-without-cancel — fix the name in the open
    # dialog after the validation error and click Create. Must succeed.
    it "lets the user fix the name and resubmit without cancelling first" do
      stub_brain_list_projects(returning: [])
      stub_brain_create_project_validation_error

      visit "/projects"
      click_on "+ New Project"
      expect(page).to have_css("dialog[open]")

      # Use a non-empty name (HTML5 `required` would otherwise short-circuit
      # the submit) — Brain's stub returns ValidationError unconditionally.
      within("dialog") do
        fill_in "Name", with: "Initial Bad Name"
        fill_in "Use case", with: "A great description"
        click_on "Create"
      end

      # Wait on the alert side-effect before re-stubbing to avoid races.
      expect(page).to have_css("[role='alert']")
      expect(page).to have_css("dialog[open]")

      # Page chrome must survive even mid-flow.
      expect(page).to have_button("+ New Project")
      expect(page).to have_content("Projects")

      # Re-stub Brain to succeed; the dialog must still be functional and
      # not stuck on the bare validation-error markup.
      WebMock.reset!
      stub_brain_list_projects(returning: [])
      stub_brain_create_project(
        name:        "Fixed Name",
        description: "A great description",
        returning:   { "id" => finch_project_uuid, "name" => "Fixed Name", "description" => "A great description" }
      )
      stub_brain_get_project(
        id:        finch_project_uuid,
        returning: { "id" => finch_project_uuid, "name" => "Fixed Name", "description" => "A great description" }
      )

      within("dialog") do
        fill_in "Name", with: "Fixed Name"
        click_on "Create"
      end

      expect(page).to have_current_path("/projects/#{finch_project_uuid}", ignore_query: true)
      expect(page).to have_content("Fixed Name")
    end

    # sauce-lsly C4 — CREATE conflict: dialog must stay open, show the
    # name-specific alert, and preserve both form fields. A future regression
    # in the Stimulus dialog_controller re-open path or in the server-side
    # dialog_form_name/dialog_form_description value preservation would not
    # be caught by the request spec alone (which only checks the raw HTML body).
    it "shows inline conflict alert inside the dialog and preserves form values on duplicate name" do
      stub_brain_list_projects(returning: [])
      stub_brain_create_project_conflict(name: "Foo")

      visit "/projects"
      click_on "+ New Project"
      expect(page).to have_css("dialog[open]")

      within("dialog") do
        fill_in "Name", with: "Foo"
        fill_in "Use case", with: "any desc"
        click_on "Create"
      end

      # Wait on the alert side-effect (dialog re-renders with server-side open:
      # true) before asserting other state — avoids racing Turbo Drive's page
      # replacement (per feedback_bird_webmock_after_debounced_js).
      expect(page).to have_css("[role='alert']")

      # CONTRACT 1: dialog must NOT have been dismissed — it re-renders open.
      expect(page).to have_css("dialog[open]")
      # Verify dialog is re-promoted to modal after server re-render.
      expect(page.evaluate_script("document.querySelector('dialog[open]')?.matches(':modal')")).to be true

      # CONTRACT 2: name-specific conflict message is visible inside the dialog.
      within("dialog") do
        expect(page).to have_content('A project named "Foo" already exists.')
      end

      # CONTRACT 3: both form values are preserved across the re-render.
      expect(page).to have_field("Name", with: "Foo")
      expect(page).to have_field("Use case", with: "any desc")

      # CONTRACT 4: exactly one POST to Brain — no silent retry.
      expect(WebMock).to have_requested(:post, /\/v1\/projects/).once
    end

    it "shows existing projects in a card grid" do
      projects = [
        { "id" => "aaa00000-0000-0000-0000-000000000001", "name" => "Project Alpha", "description" => "First" },
        { "id" => "bbb00000-0000-0000-0000-000000000002", "name" => "Project Beta",  "description" => "Second" }
      ]
      stub_brain_list_projects(returning: projects)

      visit "/projects"

      expect(page).to have_content("Project Alpha")
      expect(page).to have_content("Project Beta")
      expect(page).to have_content("First")
      expect(page).to have_content("Second")
    end
  end
end
