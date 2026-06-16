# frozen_string_literal: true

# Search-tab system spec — full-stack flow.
#
# Capybara-guarded so the default suite doesn't abort if capybara is absent
# (mirrors notes_tab_spec.rb).
require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Search tab system spec (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Search tab UI", type: :system do
    include BrainStub
    include FinchTenantSetup

    before { sign_in_as }

    let(:project_id) { "5ea00000-0000-0000-0000-000000000637" }
    let(:project) do
      { "id" => project_id, "name" => "Searchable Project", "description" => "search me" }
    end

    def brain_search_url
      "http://127.0.0.1:8080/v1/projects/#{project_id}/search"
    end

    def search_response_body(results)
      { "results" => results, "total" => nil, "next_cursor" => nil }.to_json
    end

    def stub_brain_search_ok(query:, returning:)
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_return(
               status:  200,
               body:    search_response_body(returning),
               headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
             )
    end

    def stub_brain_search_unavailable(query:)
      WebMock.stub_request(:get, brain_search_url)
             .with(headers: brain_tenant_headers, query: hash_including("q" => query))
             .to_raise(Errno::ECONNREFUSED)
    end

    describe "instructional empty state on first visit" do
      it "shows an instruction prompting the user to enter a query" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])

        visit "/projects/#{project_id}?tab=search"

        # The Search tab is active.
        expect(page).to have_css('[role="tab"][aria-selected="true"]', text: /search/i)
        # Instructional copy invites a query (don't lock the exact wording).
        expect(page).to have_css(
          '[data-tab-panel="search"]',
          text: /search|enter|query|type/i
        )
        # And no Brain search call was made.
        expect(WebMock).not_to have_requested(:get, brain_search_url)
      end
    end

    describe "submit a query and see ranked results" do
      let(:results) do
        [
          {
            "note_id" => "note-aaa-111",
            "title"   => "Alpha Note",
            "score"   => 0.987,
            "snippet" => "the <mark>foo</mark> appears here"
          },
          {
            "note_id" => "note-bbb-222",
            "title"   => "Beta Note",
            "score"   => 0.234,
            "snippet" => "more <mark>foo</mark> here"
          }
        ]
      end

      it "renders both result titles, scores, and a highlighted snippet" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "foo", returning: results)

        visit "/projects/#{project_id}?tab=search"

        # Type into the search input and press Enter (form is GET so it
        # round-trips). The submit button is sr-only — Enter is the
        # primary form-submit affordance.
        within('[data-tab-panel="search"]') do
          fill_in "q", with: "foo"
          find_field("q").send_keys(:return)
        end

        # URL reflects the search.
        expect(page).to have_current_path(
          "/projects/#{project_id}?tab=search&q=foo",
          ignore_query: false
        )
        # Both result titles are rendered.
        expect(page).to have_content("Alpha Note")
        expect(page).to have_content("Beta Note")
        # Score formatted to 3 decimals.
        expect(page).to have_content("0.987")
        # The highlighted token is in a real <mark> element (snippet safety).
        expect(page).to have_css("mark", text: "foo")
      end
    end

    describe "no matches" do
      it "shows the no-matches empty state when results are []" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "zzz", returning: [])

        visit "/projects/#{project_id}?tab=search&q=zzz"

        expect(page).to have_css(
          '[data-tab-panel="search"]',
          text: /no.*match|no.*result/i
        )
      end
    end

    describe "Brain unavailable on search" do
      it "renders an inline alert and the project header still renders" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_unavailable(query: "boom")

        visit "/projects/#{project_id}?tab=search&q=boom"

        # Header still renders.
        expect(page).to have_content("Searchable Project")
        # Inline alert (not a full-page 503).
        expect(page).to have_css(
          '[data-tab-panel="search"] [role="alert"]',
          text: /unavailable/i
        )
        # And the form is still rendered so the user can retry.
        expect(page).to have_css('[data-tab-panel="search"] input[name="q"]')
      end
    end

    # -------------------------------------------------------------------------
    # Typeahead — debounced input triggers a Turbo Frame
    # swap on `<turbo-frame id="search-results">`. URL is updated via
    # history.replaceState so refresh / browser-back work. Min query length: 2.
    # -------------------------------------------------------------------------
    describe "typeahead" do
      let(:results) do
        [
          {
            "note_id" => "note-ed-001",
            "title"   => "Editor Demo Note",
            "score"   => 0.9,
            "snippet" => "the <mark>editor</mark> here"
          }
        ]
      end

      it "debounces the input then swaps the search-results frame after typing 2+ chars" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "ed", returning: results)

        visit "/projects/#{project_id}?tab=search"

        within('[data-tab-panel="search"]') do
          fill_in "q", with: "ed"
        end

        # Result row arrives after the debounce + frame swap.
        expect(page).to have_css('turbo-frame#search-results [data-search-result]', text: /editor/i, wait: 5)

        # URL was updated via history.replaceState (no full reload).
        expect(page).to have_current_path(
          "/projects/#{project_id}?tab=search&q=ed",
          ignore_query: false
        )
      end

      it "does NOT call Brain when the query is only 1 character (min length guard)" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "ed", returning: results)

        visit "/projects/#{project_id}?tab=search"

        # Positive control: 2-char query fires Brain. Wait for the result row
        # to appear (which only happens after Brain returns) before asserting
        # the WebMock call. `have_requested` is synchronous and would fire
        # before the 120ms debounce in CI's slower JS pipeline; `have_css`
        # with Capybara's retry-with-timeout is the natural debounce wait.
        within('[data-tab-panel="search"]') do
          fill_in "q", with: "ed"
        end
        expect(page).to have_css('turbo-frame#search-results [data-search-result]', text: /editor/i, wait: 5)
        expect(WebMock).to have_requested(:get, brain_search_url).with(query: hash_including("q" => "ed"))

        # Clear and type 1 char — should NOT trigger another Brain call.
        within('[data-tab-panel="search"]') do
          fill_in "q", with: ""
          fill_in "q", with: "e"
        end

        # Wait for the results frame to clear (no result rows remain).
        expect(page).to have_no_css('turbo-frame#search-results [data-search-result]', wait: 5)
        expect(WebMock).not_to have_requested(:get, brain_search_url).with(query: hash_including("q" => "e"))
      end

      it "clears the results frame back to the instructional state when the input is emptied" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "ed", returning: results)

        visit "/projects/#{project_id}?tab=search&q=ed"

        # Eager render: result row should already be visible.
        expect(page).to have_css('[data-search-result]', text: /editor/i)

        within('[data-tab-panel="search"]') do
          fill_in "q", with: ""
        end

        # Wait past debounce; results region collapses.
        expect(page).to have_no_css('[data-search-result]', wait: 5)
      end

      it "Enter key still triggers a full-form submit (regression guard for the no-JS / fallback path)" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "editor", returning: results)

        visit "/projects/#{project_id}?tab=search"

        within('[data-tab-panel="search"]') do
          fill_in "q", with: "editor"
          # Press Enter — exercises the form-submit fallback path that
          # works without JS / when the typeahead is disabled.
          find_field("q").send_keys(:return)
        end

        expect(page).to have_current_path(
          "/projects/#{project_id}?tab=search&q=editor",
          ignore_query: false
        )
        expect(page).to have_content("Editor Demo Note")
      end
    end

    # -------------------------------------------------------------------------
    # Click a result when Brain returns 500 — URL must NOT gain note=:id
    # because the turbo:frame-load event never fires on a failed fetch.
    # -------------------------------------------------------------------------
    describe "click a result when Brain returns 500 on the note fetch" do
      let(:results) do
        [
          {
            "note_id" => "note-fail-500",
            "title"   => "Failing Note",
            "score"   => 0.5,
            "snippet" => "<mark>fail</mark>"
          }
        ]
      end

      it "does NOT add note=:id to the URL when the note-pane frame fetch fails" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "fail", returning: results)

        # Brain returns 500 for the note — frame-load event will not fire.
        WebMock.stub_request(:get, "http://127.0.0.1:8080/v1/notes/note-fail-500")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  500,
                 body:    '{"error":"internal"}',
                 headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => BrainStub::DEFAULT_TENANT_ID }
               )

        visit "/projects/#{project_id}?tab=search&q=fail"

        within('[data-tab-panel="search"]') do
          find('[data-search-result] a[href^="/notes/"]', match: :first).click
        end

        # Allow time for any in-flight frame fetch to settle.
        sleep 0.5

        # URL must NOT contain note=note-fail-500 — the frame never loaded.
        expect(page.current_url).not_to include("note=note-fail-500")
      end
    end

    # -------------------------------------------------------------------------
    # Click a search result → editor swaps into the SHARED pane
    # -------------------------------------------------------------------------
    describe "click a result (shared pane)" do
      let(:results) do
        [
          {
            "note_id" => "note-shared-001",
            "title"   => "Shared Pane Note",
            "score"   => 0.9,
            "snippet" => "<mark>editor</mark>"
          }
        ]
      end

      let(:full_note) do
        {
          "id"          => "note-shared-001",
          "project_id"  => project_id,
          "title"       => "Shared Pane Note",
          "type"        => "note",
          "body"        => "shared body",
          "frontmatter" => {}
        }
      end

      it "loads the note's editor into the shared note-pane and adds note=:id to the URL" do
        stub_brain_get_project(id: project_id, returning: project)
        stub_brain_list_notes(project_id: project_id, returning: [])
        stub_brain_search_ok(query: "editor", returning: results)
        stub_brain_get_note(id: "note-shared-001", returning: full_note)

        visit "/projects/#{project_id}?tab=search&q=editor"

        # Click the first result row's anchor (search rows carry data-turbo-frame="note-pane").
        within('[data-tab-panel="search"]') do
          find('[data-search-result] a[href^="/notes/"]', match: :first).click
        end

        # Editor swapped into the shared pane.
        within("turbo-frame#note-pane") do
          expect(page).to have_css('input[name="note[title]"]', visible: :all)
          expect(page.find('input[name="note[title]"]', visible: :all)[:value]).to eq("Shared Pane Note")
        end

        # URL gained note=:id while preserving tab=search and q=editor.
        expect(page).to have_current_path(
          %r{/projects/#{project_id}\?.*tab=search.*q=editor.*note=note-shared-001|/projects/#{project_id}\?.*note=note-shared-001.*tab=search.*q=editor},
          url: true
        )

        # Project header still renders (we did not navigate away).
        expect(page).to have_content("Searchable Project")

        # Search tab still active.
        expect(page).to have_css('[role="tab"][aria-selected="true"]', text: /search/i)
      end
    end
  end
end
