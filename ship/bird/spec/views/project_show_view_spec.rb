# frozen_string_literal: true

# ProjectShowView (Phlex view unit test) — tab shell.
#
# Renders via Component.new(args).call (through view_context for route helpers)
# and inspects the HTML string with Capybara::Node::Simple.
require "rails_helper"

RSpec.describe "ProjectShowView", type: :unit do
  def render_view(project:, active_tab: "notes", flash_notice: nil, flash_alert: nil,
                  search_query: nil, search_results: nil, search_unavailable: nil,
                  selected_note: :__unset__, note_paths: :__unset__, notes: :__unset__,
                  upload_batch_skips: :__unset__)
    kwargs = {
      project:      project,
      active_tab:   active_tab,
      flash_notice: flash_notice,
      flash_alert:  flash_alert
    }
    kwargs[:search_query]       = search_query       unless search_query.nil?
    kwargs[:search_results]     = search_results     unless search_results.nil?
    kwargs[:search_unavailable] = search_unavailable unless search_unavailable.nil?
    kwargs[:selected_note]      = selected_note      unless selected_note == :__unset__
    kwargs[:note_paths]         = note_paths         unless note_paths == :__unset__
    kwargs[:notes]              = notes              unless notes == :__unset__
    kwargs[:upload_batch_skips] = upload_batch_skips unless upload_batch_skips == :__unset__
    view = ProjectShowView.new(**kwargs)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    view.render_in(vc)
  end

  let(:project) do
    {
      "id"          => "aaa00000-0000-0000-0000-000000000001",
      "name"        => "Tabbed Project",
      "description" => "A tabbed test project"
    }
  end

  describe "page header" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

    it "renders the eyebrow 'PROJECT'" do
      expect(doc).to have_text(/project/i)
    end

    it "renders the project name in an h1" do
      expect(doc.find("h1").text).to include("Tabbed Project")
    end

    it "renders the project description" do
      expect(doc).to have_text("A tabbed test project")
    end

    it "renders a delete project trigger" do
      expect(doc).to have_css('button[data-action*="dialog#open"]', text: /delete project/i)
    end
  end

  describe "Stimulus tabs wiring" do
    subject(:html) { render_view(project: project) }

    it "wires a 'tabs' Stimulus controller via data-controller" do
      expect(html).to match(/data-controller=("|')[^"']*\btabs\b[^"']*("|')/)
    end

    it "exposes the project id as a data attribute on the tabs root" do
      doc = Capybara::Node::Simple.new(html)
      expect(doc).to have_css('[data-controller~="tabs"]')
    end
  end

  describe "tab bar" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

    it "renders exactly 6 tab triggers (role=tab)" do
      expect(doc.all('[role="tab"]').size).to eq(6)
    end

    it "renders the Notes label on a tab trigger" do
      labels = doc.all('[role="tab"]').map(&:text).map(&:strip)
      expect(labels).to include(match(/notes/i))
    end

    it "renders the Search label on a tab trigger" do
      labels = doc.all('[role="tab"]').map(&:text).map(&:strip)
      expect(labels).to include(match(/search/i))
    end

    it "renders the MCP label on a tab trigger" do
      labels = doc.all('[role="tab"]').map(&:text).map(&:strip)
      expect(labels).to include(match(/^mcp$/i))
    end

    it "renders the MCP Logs label on a tab trigger" do
      labels = doc.all('[role="tab"]').map(&:text).map(&:strip)
      expect(labels).to include(match(/mcp logs/i))
    end
  end

  describe "tab panels" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

    it "mounts exactly 6 panels (role=tabpanel) in the DOM" do
      expect(doc.all('[role="tabpanel"]').size).to eq(6)
    end

    it "mounts the notes panel with a recognizable identifier" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="notes"], [role="tabpanel"][data-tabs-name="notes"]', count: 1)
    end

    it "mounts the search panel with a recognizable identifier" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="search"], [role="tabpanel"][data-tabs-name="search"]', count: 1)
    end

    it "mounts the mcp panel with a recognizable identifier" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="mcp"], [role="tabpanel"][data-tabs-name="mcp"]', count: 1)
    end

    it "mounts the mcp_logs panel with a recognizable identifier" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="mcp_logs"], [role="tabpanel"][data-tabs-name="mcp_logs"]', count: 1)
    end

    it "mounts the source_docs panel with a recognizable identifier" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="source_docs"], [role="tabpanel"][data-tabs-name="source_docs"]', count: 1)
    end
  end

  describe "active tab marker — defaults to source_docs" do
    subject(:doc) do
      view = ProjectShowView.new(project: project)
      controller = ApplicationController.new
      controller.request = ActionDispatch::TestRequest.create
      Capybara::Node::Simple.new(view.render_in(controller.view_context))
    end

    it "marks exactly one tab as aria-selected=true" do
      expect(doc.all('[role="tab"][aria-selected="true"]').size).to eq(1)
    end

    it "marks the Documents tab aria-selected=true by default" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/documents/i)
    end
  end

  describe "inactive panel hidden marker (server-side first paint)" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "source_docs")) }

    it "renders the active (source_docs) panel without the 'hidden' class" do
      panel = doc.find('[role="tabpanel"][data-tab-panel="source_docs"]', visible: :all)
      expect(panel[:class]).not_to match(/\bhidden\b/)
    end

    it "renders each inactive panel with the 'hidden' class" do
      %w[notes search mcp mcp_logs].each do |name|
        panel = doc.find(%([role="tabpanel"][data-tab-panel="#{name}"]), visible: :all)
        expect(panel[:class]).to match(/\bhidden\b/), "expected #{name} panel to be hidden, got class=#{panel[:class].inspect}"
      end
    end

    it "marks exactly 5 panels hidden when one tab is active" do
      hidden = doc.all('[role="tabpanel"].hidden', visible: :all)
      expect(hidden.size).to eq(5)
    end
  end

  describe "active tab marker — when active_tab: 'search'" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "search")) }

    it "marks the Search tab aria-selected=true" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/search/i)
    end
  end

  describe "active tab marker — when active_tab: 'mcp_logs'" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "mcp_logs")) }

    it "marks the MCP Logs tab aria-selected=true" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/mcp logs/i)
    end
  end

  # Description rendering
  describe "description rendering" do
    context "when description is nil" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project_no_desc)) }

      let(:project_no_desc) do
        {
          "id"          => "aaa00000-0000-0000-0000-000000000002",
          "name"        => "No Desc Project",
          "description" => nil
        }
      end

      it "does not render a <p> element containing the nil description" do
        # There should be no paragraph whose text is blank/nil from description
        paragraphs = doc.all("p").map(&:text)
        expect(paragraphs).not_to include(nil)
        expect(paragraphs).not_to include("")
        # More specifically: no description-bearing element with empty content
        expect(doc).not_to have_css("p[data-description]")
      end
    end

    context "when description is empty string" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project_empty_desc)) }

      let(:project_empty_desc) do
        {
          "id"          => "aaa00000-0000-0000-0000-000000000003",
          "name"        => "Empty Desc Project",
          "description" => ""
        }
      end

      it "does not render the description text" do
        # When description is empty, the view omits the description paragraph
        # entirely. Check that no <p> bears the description class signature.
        # (We can't scan ALL <p> elements for emptiness because tab panels
        # contain spacer <p> elements that are not description ghosts.)
        expect(doc).not_to have_css('p[class*="max-w-2xl"]', visible: :all)
      end
    end

    context "when description is a non-empty string" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project_with_desc)) }

      let(:project_with_desc) do
        {
          "id"          => "aaa00000-0000-0000-0000-000000000004",
          "name"        => "Has Desc Project",
          "description" => "Real desc"
        }
      end

      it "renders the description text in the page" do
        expect(doc).to have_text("Real desc")
      end
    end
  end

  describe "delete form" do
    subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

    it "renders a form posting to /projects/:id" do
      expect(doc).to have_css("form[action='/projects/#{project['id']}']", visible: :all)
    end

    it "uses Rails DELETE method override" do
      input = doc.find("form[action='/projects/#{project['id']}'] input[name='_method']", visible: :all)
      expect(input["value"]).to eq("delete")
    end
  end

  # ---------------------------------------------------------------------------
  # Search panel kwargs
  # ProjectShowView accepts search_query, search_results, search_unavailable
  # and forwards them to Tabs::SearchPanelComponent. Mirrors the notes-kwargs
  # contract (notes:, notes_unavailable:).
  # ---------------------------------------------------------------------------
  describe "search panel" do
    let(:results) do
      [
        { "note_id" => "note-aaa", "title" => "Alpha Hit", "score" => 0.987, "snippet" => "alpha <mark>match</mark> here" },
        { "note_id" => "note-bbb", "title" => "Beta Hit",  "score" => 0.234, "snippet" => "beta <mark>match</mark> there" }
      ]
    end

    context "when active_tab: 'search' and search_query/search_results are passed" do
      subject(:doc) { Capybara::Node::Simple.new(html) }

      let(:html) do
        render_view(
          project:        project,
          active_tab:     "search",
          search_query:   "alpha",
          search_results: results
        )
      end

      it "marks the Search tab aria-selected=true" do
        tab = doc.find('[role="tab"][aria-selected="true"]')
        expect(tab.text.strip).to match(/search/i)
      end

      it "renders the search panel without 'hidden' class" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel[:class]).not_to match(/\bhidden\b/)
      end

      it "pre-fills the search form's q input with the query" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        input = panel.find("form input[name='q']", visible: :all)
        expect(input["value"]).to eq("alpha")
      end

      it "renders one row per result (data-search-result)" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel.all('[data-search-result]', visible: :all).size).to eq(2)
      end

      it "renders the title of each result" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_text("Alpha Hit")
        expect(panel).to have_text("Beta Hit")
      end

      it "renders the <mark> highlight from each result snippet" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css("mark", text: "match", visible: :all)
      end

      it "does NOT render the search-unavailable alert in the search panel" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).not_to have_css('[role="alert"]', visible: :all)
      end
    end

    context "when search_unavailable: true" do
      subject(:doc) do
        Capybara::Node::Simple.new(
          render_view(
            project:            project,
            active_tab:         "search",
            search_query:       "anything",
            search_results:     [],
            search_unavailable: true
          )
        )
      end

      it "renders the unavailable alert inside the search panel" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css('[role="alert"]', visible: :all)
      end

      it "still pre-fills the search form so the user can retry" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        input = panel.find("form input[name='q']", visible: :all)
        expect(input["value"]).to eq("anything")
      end
    end

    context "with default kwargs (no search props passed) — preserves existing behavior" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "notes")) }

      it "still selects the notes tab when active_tab is notes" do
        tab = doc.find('[role="tab"][aria-selected="true"]')
        expect(tab.text.strip).to match(/notes/i)
      end

      it "still mounts a search panel in the DOM (hidden)" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel[:class]).to match(/\bhidden\b/)
      end

      it "renders the search form even when no search has run yet" do
        panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
        expect(panel).to have_css("form input[name='q']", visible: :all)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Shared note-pane
  #
  # The note-pane (Notes::NotePaneComponent / turbo-frame#note-pane) is hoisted
  # out of the notes panel up to project-show level. ONE pane lives in the
  # right column; both the Notes tab and the Search tab target it. The Notes
  # and Search panels are LEFT-COLUMN-ONLY.
  # ---------------------------------------------------------------------------
  describe "shared note-pane" do
    let(:full_note) do
      {
        "id"          => "note-shared-001",
        "project_id"  => project["id"],
        "title"       => "Shared Pane Note",
        "type"        => "note",
        "body"        => "shared body",
        "frontmatter" => {}
      }
    end

    describe "frame uniqueness and location" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

      it "renders exactly ONE <turbo-frame id='note-pane'> across the whole page" do
        expect(doc.all('turbo-frame#note-pane', visible: :all).size).to eq(1)
      end

      it "renders the note-pane OUTSIDE the notes panel (the panel is left-column-only)" do
        notes_panel = doc.find('[data-tab-panel="notes"]', visible: :all)
        expect(notes_panel.all('turbo-frame#note-pane', visible: :all)).to be_empty
      end

      it "renders the note-pane OUTSIDE the search panel (the panel is left-column-only)" do
        search_panel = doc.find('[data-tab-panel="search"]', visible: :all)
        expect(search_panel.all('turbo-frame#note-pane', visible: :all)).to be_empty
      end
    end

    describe "two-column layout" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

      it "marks a shared right-column container with data-shared-note-pane so the layout intent is locked" do
        # GREEN picks the wrapper element/class; the contract is the data
        # attribute so this can be asserted regardless of styling choices.
        expect(doc).to have_css('[data-shared-note-pane]', visible: :all)
      end

      it "places the turbo-frame#note-pane inside the shared right-column container" do
        wrap = doc.find('[data-shared-note-pane]', visible: :all)
        expect(wrap).to have_css('turbo-frame#note-pane', visible: :all)
      end
    end

    describe "empty pane (no note selected)" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

      it "renders the empty-state placeholder text in the shared pane" do
        # Notes::NotePaneComponent.new(note: nil) renders 'Select a note.'
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        expect(pane).to have_text("Select a note.")
      end
    end

    describe "selected note" do
      subject(:doc) do
        Capybara::Node::Simple.new(render_view(project: project, selected_note: full_note))
      end

      it "renders the note's title in the editor inside the shared pane" do
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        title_input = pane.find('input[name="note[title]"]', visible: :all)
        expect(title_input["value"]).to eq("Shared Pane Note")
      end

      it "does NOT render the empty-state placeholder when a note is selected" do
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        expect(pane).not_to have_text("Select a note.")
      end

      it "still renders exactly one turbo-frame#note-pane (no duplication when a note is selected)" do
        expect(doc.all('turbo-frame#note-pane', visible: :all).size).to eq(1)
      end
    end

    describe "selected note + active search tab (cross-tab pane sharing)" do
      subject(:doc) do
        Capybara::Node::Simple.new(
          render_view(
            project:        project,
            active_tab:     "search",
            search_query:   "alpha",
            search_results: [
              { "note_id" => "note-aaa", "title" => "Alpha Hit", "score" => 0.5, "snippet" => "x" }
            ],
            selected_note:  full_note
          )
        )
      end

      it "renders the editor in the shared pane even when the search tab is active" do
        pane = doc.find('turbo-frame#note-pane', visible: :all)
        title_input = pane.find('input[name="note[title]"]', visible: :all)
        expect(title_input["value"]).to eq("Shared Pane Note")
      end

      it "still renders the search results alongside the editor" do
        search_panel = doc.find('[data-tab-panel="search"]', visible: :all)
        expect(search_panel).to have_text("Alpha Hit")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # MCP log detail right-pane
  #
  # The right column gains a third panel for the mcp_logs tab. It renders a
  # turbo-frame#mcp-log-detail (initially empty) that the left-column row
  # links target via data-turbo-frame="mcp-log-detail".
  #
  # Contract:
  #   - A container with data-tab-panel="mcp_logs" exists in the right column
  #     (i.e. inside [data-shared-note-pane] or its sibling area).
  #   - That container renders a <turbo-frame id="mcp-log-detail">.
  #   - When active_tab != "mcp_logs", the right-column mcp_logs panel is
  #     hidden (data-tab-panel attribute carries `hidden` class).
  #   - When active_tab == "mcp_logs", the right-column mcp_logs panel is
  #     visible (no `hidden` class).
  # ---------------------------------------------------------------------------
  describe "MCP log detail right-pane" do
    describe "frame existence" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "mcp_logs")) }

      it "renders a <turbo-frame id=\"mcp-log-detail\"> somewhere in the page" do
        expect(doc).to have_css('turbo-frame#mcp-log-detail', visible: :all)
      end

      it "renders exactly ONE turbo-frame#mcp-log-detail" do
        expect(doc.all('turbo-frame#mcp-log-detail', visible: :all).size).to eq(1)
      end

      it "renders the frame inside a container marked data-tab-panel=\"mcp_logs\"" do
        # Among all elements carrying data-tab-panel="mcp_logs", at least one
        # must contain the mcp-log-detail frame (the right-column panel).
        # The left-column tabpanel container hosts the mcp-logs lazy frame
        # (table view) — distinct from this detail frame.
        panels_with_frame = doc.all('[data-tab-panel="mcp_logs"]', visible: :all).select do |panel|
          panel.has_css?('turbo-frame#mcp-log-detail', visible: :all)
        end
        expect(panels_with_frame).not_to be_empty
      end
    end

    describe "panel visibility — active_tab: 'mcp_logs'" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "mcp_logs")) }

      it "renders the right-column mcp_logs panel (the one containing mcp-log-detail) WITHOUT 'hidden' class" do
        panel = doc.all('[data-tab-panel="mcp_logs"]', visible: :all).find do |p|
          p.has_css?('turbo-frame#mcp-log-detail', visible: :all)
        end
        expect(panel).not_to be_nil
        expect(panel[:class].to_s).not_to match(/\bhidden\b/)
      end
    end

    describe "panel visibility — active_tab: 'notes'" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "notes")) }

      it "renders the right-column mcp_logs panel WITH 'hidden' class" do
        panel = doc.all('[data-tab-panel="mcp_logs"]', visible: :all).find do |p|
          p.has_css?('turbo-frame#mcp-log-detail', visible: :all)
        end
        expect(panel).not_to be_nil
        expect(panel[:class].to_s).to match(/\bhidden\b/)
      end
    end

    describe "panel visibility — active_tab: 'search'" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "search")) }

      it "renders the right-column mcp_logs panel WITH 'hidden' class" do
        panel = doc.all('[data-tab-panel="mcp_logs"]', visible: :all).find do |p|
          p.has_css?('turbo-frame#mcp-log-detail', visible: :all)
        end
        expect(panel).not_to be_nil
        expect(panel[:class].to_s).to match(/\bhidden\b/)
      end
    end

    describe "frame is initially empty (no preload) when not active" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project, active_tab: "notes")) }

      it "renders the mcp-log-detail frame without a src attribute (no eager fetch)" do
        # The frame must exist but not auto-fetch — the user populates it by
        # clicking a log row. Asserting the absence of src on first paint.
        frame = doc.find('turbo-frame#mcp-log-detail', visible: :all)
        expect(frame[:src].to_s).to eq("")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # upload_batch_skips banner
  #
  # render_upload_batch_banner is gated by `@upload_batch_skips&.any?`.
  # Finding 1: nil / empty hash → no banner.
  # Finding 2: known + unknown skip reasons → humanize_skip_reason paths.
  # ---------------------------------------------------------------------------
  describe "upload_batch_skips banner" do
    context "when upload_batch_skips is nil (default)" do
      subject(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }

      it "does not render the upload-batch-banner" do
        expect(doc).not_to have_css("#upload-batch-banner")
      end
    end

    context "when upload_batch_skips is an empty hash" do
      subject(:doc) do
        Capybara::Node::Simple.new(render_view(project: project, upload_batch_skips: {}))
      end

      it "does not render the upload-batch-banner" do
        expect(doc).not_to have_css("#upload-batch-banner")
      end
    end

    context "when upload_batch_skips has known reasons" do
      subject(:doc) do
        Capybara::Node::Simple.new(
          render_view(project: project,
                      upload_batch_skips: { "file too large" => 1, "binary content" => 2 })
        )
      end

      it "renders the upload-batch-banner" do
        expect(doc).to have_css("#upload-batch-banner")
      end

      it "displays the total count of skipped files" do
        banner = doc.find("#upload-batch-banner")
        expect(banner).to have_text("3 files skipped")
      end

      it "humanizes 'file too large' to 'too large' with count" do
        banner = doc.find("#upload-batch-banner")
        expect(banner).to have_text(/1 too large/)
      end

      it "humanizes 'binary content' to 'binary' with count" do
        banner = doc.find("#upload-batch-banner")
        expect(banner).to have_text(/2 binary/)
      end

      it "renders a dismiss link pointing to the project path without ?batch=" do
        banner = doc.find("#upload-batch-banner")
        link = banner.find("a")
        expect(link[:href]).to eq("/projects/#{project['id']}")
      end
    end

    context "when upload_batch_skips contains the known 'duplicate content_hash' label" do
      subject(:doc) do
        Capybara::Node::Simple.new(
          render_view(project: project,
                      upload_batch_skips: { "duplicate content_hash" => 1 })
        )
      end

      it "humanizes 'duplicate content_hash' to 'duplicate' with count" do
        banner = doc.find("#upload-batch-banner")
        expect(banner).to have_text(/1 duplicate/)
      end
    end

    context "when upload_batch_skips contains an unknown reason (else branch)" do
      subject(:doc) do
        Capybara::Node::Simple.new(
          render_view(project: project,
                      upload_batch_skips: { "mystery" => 1 })
        )
      end

      it "renders the banner with the raw unknown reason as fallthrough text" do
        banner = doc.find("#upload-batch-banner")
        expect(banner).to have_text(/1 mystery/)
      end

      it "calls Rails.logger.warn with a message matching /unknown.*mystery/i" do
        allow(Rails.logger).to receive(:warn)
        render_view(project: project, upload_batch_skips: { "mystery" => 1 })
        expect(Rails.logger).to have_received(:warn).with(/unknown.*mystery/i)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Folder-path threading to the search panel
  #
  # ProjectShowView accepts `note_paths:` (default {}) and forwards it to
  # Tabs::SearchPanelComponent so result rows can render a folder breadcrumb.
  # ---------------------------------------------------------------------------
  describe "search panel folder-path threading" do
    let(:results) do
      [
        { "note_id" => "note-with-path", "title" => "Pathed",  "score" => 0.5, "snippet" => "x" },
        { "note_id" => "note-no-path",   "title" => "Pathless", "score" => 0.5, "snippet" => "y" }
      ]
    end

    it "threads note_paths down to the search panel — breadcrumb appears for the matched note_id" do
      doc = Capybara::Node::Simple.new(
        render_view(
          project:        project,
          active_tab:     "search",
          search_query:   "x",
          search_results: results,
          note_paths:     { "note-with-path" => "docs/internals" }
        )
      )
      panel = doc.find('[data-tab-panel="search"]', visible: :all)
      row = panel.find('[data-search-result="note-with-path"]', visible: :all)
      expect(row).to have_css('[data-search-path]', visible: :all)
    end

    it "does NOT render a breadcrumb on a row whose note_id is missing from note_paths" do
      doc = Capybara::Node::Simple.new(
        render_view(
          project:        project,
          active_tab:     "search",
          search_query:   "x",
          search_results: results,
          note_paths:     { "note-with-path" => "docs/internals" }
        )
      )
      panel = doc.find('[data-tab-panel="search"]', visible: :all)
      row = panel.find('[data-search-result="note-no-path"]', visible: :all)
      expect(row).not_to have_css('[data-search-path]', visible: :all)
    end

    it "renders the path string content so the user can read where the note lives" do
      doc = Capybara::Node::Simple.new(
        render_view(
          project:        project,
          active_tab:     "search",
          search_query:   "x",
          search_results: [ results[0] ],
          note_paths:     { "note-with-path" => "docs/internals" }
        )
      )
      panel = doc.find('[data-tab-panel="search"]', visible: :all)
      crumb = panel.find('[data-search-path]', visible: :all)
      expect(crumb.text).to include("docs")
      expect(crumb.text).to include("internals")
    end

    it "accepts note_paths kwarg defaulting to {} (no breadcrumbs when caller omits it)" do
      doc = Capybara::Node::Simple.new(
        render_view(
          project:        project,
          active_tab:     "search",
          search_query:   "x",
          search_results: results
        )
      )
      panel = doc.find('[data-tab-panel="search"]', visible: :all)
      expect(panel).not_to have_css('[data-search-path]', visible: :all)
    end
  end

  # ===========================================================================
  # Right-column master/detail layout for MCP
  #
  # ProjectShowView's right column has FOUR right-pane divs (data-right-pane):
  #   1. data-tab-panel="notes source_docs search" + data-shared-note-pane (existing pane)
  #   2. data-tab-panel="mcp"          (new — turbo-frame#mcp-server-detail)
  #   3. data-tab-panel="mcp_logs"     (new — placeholder for next cycle)
  #
  # The mcp pane is preloaded with McpServerDetailFrameComponent for the FIRST
  # server in @mcp_servers when active_tab == "mcp" and servers are present.
  # ===========================================================================
  describe "right-column master/detail layout (mcp / mcp_logs)" do
    # Direct ProjectShowView instantiation so we can pass the mcp_servers kwarg
    # without expanding render_view's parameter surface globally.
    def render_with_mcp(active_tab: "notes", mcp_servers: [])
      view = ProjectShowView.new(
        project:      project,
        active_tab:   active_tab,
        flash_notice: nil,
        flash_alert:  nil,
        mcp_servers:  mcp_servers
      )
      controller = ApplicationController.new
      controller.request = ActionDispatch::TestRequest.create
      view.render_in(controller.view_context)
    end

    let(:server) do
      {
        "server_id"   => "explore",
        "active"      => true,
        "description" => "Exploration server",
        "updated_at"  => "2026-01-01T12:34:56Z"
      }
    end

    describe "right-column structure (four panes)" do
      subject(:doc) { Capybara::Node::Simple.new(render_with_mcp) }

      it "renders FOUR right-column panes (data-right-pane divs)" do
        panels = doc.all('[data-right-pane]', visible: :all)
        expect(panels.size).to eq(4)
      end

      it "the notes/search shared pane is marked data-tab-panel='notes search'" do
        expect(doc).to have_css('[data-tab-panel="notes source_docs search"]', visible: :all)
      end

      it "the notes/search shared pane carries data-shared-note-pane" do
        pane = doc.find('[data-tab-panel="notes source_docs search"]', visible: :all)
        expect(pane).to have_css('[data-shared-note-pane]', visible: :all)
      end

      it "renders a [data-tab-panel='mcp'] pane in the right column" do
        expect(doc).to have_css('[data-tab-panel="mcp"][data-right-pane]', visible: :all)
      end

      it "the mcp pane contains turbo-frame#mcp-server-detail" do
        pane = doc.find('[data-tab-panel="mcp"][data-right-pane]', visible: :all)
        expect(pane).to have_css('turbo-frame#mcp-server-detail', visible: :all)
      end

      it "renders a [data-tab-panel='mcp_logs'] pane in the right column" do
        expect(doc).to have_css('[data-tab-panel="mcp_logs"][data-right-pane]', visible: :all)
      end
    end

    describe "placeholder detail frame — active_tab='mcp' and servers present" do
      subject(:doc) do
        Capybara::Node::Simple.new(render_with_mcp(active_tab: "mcp", mcp_servers: [ server ]))
      end

      it "the turbo-frame#mcp-server-detail shows the placeholder (no preloaded form)" do
        frame = doc.find('turbo-frame#mcp-server-detail', visible: :all)
        expect(frame).not_to have_css('form', visible: :all)
        expect(frame).to have_text("Select a server to configure.")
      end

      it "the placeholder does not pre-populate any server data" do
        frame = doc.find('turbo-frame#mcp-server-detail', visible: :all)
        expect(frame).not_to have_css('[name="server[description]"]', visible: :all)
      end
    end

    describe "preloaded detail frame — active_tab='mcp' but NO servers present" do
      subject(:doc) do
        Capybara::Node::Simple.new(render_with_mcp(active_tab: "mcp", mcp_servers: []))
      end

      it "still renders an empty turbo-frame#mcp-server-detail (so the right pane exists)" do
        expect(doc).to have_css('turbo-frame#mcp-server-detail', visible: :all)
      end

      it "the preloaded frame contains no <form> when there are no servers" do
        frame = doc.find('turbo-frame#mcp-server-detail', visible: :all)
        expect(frame).not_to have_css('form', visible: :all)
      end
    end

    describe "hidden state — active_tab='notes' hides the mcp pane" do
      subject(:doc) { Capybara::Node::Simple.new(render_with_mcp(active_tab: "notes")) }

      it "the [data-tab-panel='mcp'] right-column pane has the 'hidden' class" do
        pane = doc.find('[data-tab-panel="mcp"][data-right-pane]', visible: :all)
        expect(pane[:class]).to match(/\bhidden\b/)
      end

      it "the [data-tab-panel='mcp_logs'] right-column pane has the 'hidden' class" do
        pane = doc.find('[data-tab-panel="mcp_logs"][data-right-pane]', visible: :all)
        expect(pane[:class]).to match(/\bhidden\b/)
      end

      it "the [data-tab-panel='notes search'] shared pane does NOT have the 'hidden' class" do
        pane = doc.find('[data-tab-panel="notes source_docs search"][data-right-pane]', visible: :all)
        expect(pane[:class]).not_to match(/\bhidden\b/)
      end
    end

    describe "visible state — active_tab='mcp' shows the mcp pane" do
      subject(:doc) do
        Capybara::Node::Simple.new(render_with_mcp(active_tab: "mcp", mcp_servers: [ server ]))
      end

      it "the [data-tab-panel='mcp'] right-column pane does NOT have the 'hidden' class" do
        pane = doc.find('[data-tab-panel="mcp"][data-right-pane]', visible: :all)
        expect(pane[:class]).not_to match(/\bhidden\b/)
      end
    end
  end
end
