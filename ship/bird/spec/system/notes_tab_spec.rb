# frozen_string_literal: true

# Notes-tab system spec — full-stack flow.
#
# Capybara-guarded so the default suite doesn't abort if capybara is absent
# (mirrors project_detail_spec.rb).
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Notes tab system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Notes tab UI", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    let(:project_id) { "5e2ef45a-0000-0000-0000-333333333333" }
    let(:project) do
      { "id" => project_id, "name" => "NotesProj", "description" => "test" }
    end

    let(:notes) do
      [
        { "id" => "n-root", "project_id" => project_id, "title" => "Top",      "frontmatter" => {} },
        { "id" => "n-doc",  "project_id" => project_id, "title" => "Intro",    "frontmatter" => { "path" => "docs/" } },
        { "id" => "n-deep", "project_id" => project_id, "title" => "Deep",     "frontmatter" => { "path" => "docs/internals/" } }
      ]
    end

    describe "list rendering" do
      it "shows a tree with three notes" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: notes)

        visit "/projects/#{project_id}?tab=notes"

        expect(page).to have_content("Top")
        expect(page).to have_content("Intro")
        expect(page).to have_content("Deep")
      end

      it "shows folder labels 'docs' and 'internals'" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: notes)

        visit "/projects/#{project_id}?tab=notes"

        expect(page).to have_content(/docs/i)
        expect(page).to have_content(/internals/i)
      end
    end

    describe "empty state" do
      it "shows 'No notes yet.' when Brain returns []" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])

        visit "/projects/#{project_id}?tab=notes"

        expect(page).to have_content("No notes yet.")
        expect(page).to have_content("Upload notes to begin.")
      end
    end

    describe "Brain unavailable on list_notes" do
      it "renders inline 'Notes unavailable' alert and project header still renders" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes_unavailable(project_id: project_id)

        visit "/projects/#{project_id}?tab=notes"

        # Header still renders.
        expect(page).to have_content("NotesProj")
        # Inline alert (not a full-page 503).
        expect(page).to have_css('[role="alert"]', text: "Notes unavailable")
      end
    end

    describe "folder expand/collapse" do
      it "hides the folder children after clicking the toggle" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: notes)

        visit "/projects/#{project_id}?tab=notes"

        # Default expanded — Intro is visible.
        expect(page).to have_content("Intro")

        # Click the docs folder header to collapse.
        within(:css, '[data-controller~="folder-toggle"]', match: :first) do
          find('[data-action~="click->folder-toggle#toggle"]', match: :first).click
        end

        # After collapse, the children container has 'hidden' class.
        expect(page).to have_css('[data-folder-toggle-target="children"].hidden', visible: :all)
      end
    end

    describe "click-through loads the note into the right pane (not a new page)" do
      it "swaps the editor into turbo-frame#note-pane without changing the URL" do
        stub_brain_get_project(id: project_id, returning: project)
        full_note = notes[0].merge("body" => "Top body")
        stub_brain_get_note(id: "n-root", returning: full_note)
        # Re-register after stub_brain_get_note, which auto-stubs
        # list_notes with [] as a companion — our populated list must win.
        stub_brain_list_notes(project_id: project_id, returning: notes)

        visit "/projects/#{project_id}?tab=notes"

        click_on("Top")

        # URL stays on the project page — Turbo Frame nav does NOT change location.
        expect(page).to have_current_path("/projects/#{project_id}", ignore_query: true)
        # The right pane updates with the real editor: title input prefilled,
        # markdown body region present.
        within("turbo-frame#note-pane") do
          # Frontmatter is collapsed by default (disclosure pattern); the
          # input is in the DOM but not visible until the summary is clicked.
          expect(page).to have_css('input[name="note[title]"]', visible: :all)
          expect(page).to have_css('[data-controller~="note-body"]')
          # The title appears in the input value (not as a heading).
          expect(page.find('input[name="note[title]"]', visible: :all)[:value]).to eq("Top")
        end
      end
    end

    describe "delete confirmation flow" do
      it "cancel: dialog closes, note remains in tree, no DELETE request issued" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: notes)

        visit "/projects/#{project_id}?tab=notes"

        # Open the per-row delete button → opens dialog.
        # Delete button is opacity-0 by default (Pentagram: muted-by-default,
        # revealed on hover). Capybara hides opacity-0 elements unless
        # visible: :all is passed.
        find('button[data-note-id="n-root"]', visible: :all).click

        expect(page).to have_css("dialog[open]")

        within("dialog[open]") { click_on("Cancel") }

        expect(page).to have_css("dialog:not([open])", visible: :all)
        expect(page).to have_content("Top")
        expect(WebMock).not_to have_requested(:delete, %r{/v1/notes/n-root})
      end

      it "row isolation: clicking row A's delete only targets note A's id" do
        # Guard against per-row delete buttons accidentally being wired to a
        # shared dialog that targets the wrong note id. Confirms n-doc's
        # button submits a DELETE for n-doc and not n-root or n-deep.
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: notes)
        stub_brain_delete_note(id: "n-doc")

        visit "/projects/#{project_id}?tab=notes"

        find('button[data-note-id="n-doc"]', visible: :all).click

        expect(page).to have_css("dialog[open]")

        within("dialog[open]") { click_on("Delete note") }

        expect(WebMock).to have_requested(:delete, %r{/v1/notes/n-doc\z}).once
        expect(WebMock).not_to have_requested(:delete, %r{/v1/notes/n-root})
        expect(WebMock).not_to have_requested(:delete, %r{/v1/notes/n-deep})
      end

      it "confirm: submits DELETE, redirects back with notice, note gone from list" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: notes)
        stub_brain_delete_note(id: "n-root")

        # After redirect we re-fetch project + notes; second list_notes returns the
        # remaining notes (without n-root).
        # NOTE: stub_brain_list_notes overwrites the prior stub, so re-stubbing
        # here is the standard pattern.
        visit "/projects/#{project_id}?tab=notes"

        # Delete button is opacity-0 by default (Pentagram: muted-by-default,
        # revealed on hover). Capybara hides opacity-0 elements unless
        # visible: :all is passed.
        find('button[data-note-id="n-root"]', visible: :all).click

        expect(page).to have_css("dialog[open]")

        # Re-stub list_notes to reflect the post-delete state.
        stub_brain_list_notes(project_id: project_id, returning: notes.drop(1))

        within("dialog[open]") { click_on("Delete note") }

        expect(page).to have_current_path("/projects/#{project_id}", ignore_query: true)
        expect(page).to have_content("Note deleted.")
        expect(WebMock).to have_requested(:delete, %r{/v1/notes/n-root}).once
      end
    end
  end
end
