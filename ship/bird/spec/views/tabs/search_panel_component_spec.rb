# frozen_string_literal: true

# Tabs::SearchPanelComponent — search tab.
#
# Renders the contents of the Search tab on the project detail page. The
# controller (ProjectsController#show) is responsible for calling
# BrainClient#search and passing results down. The panel itself is a pure
# view: it does NOT call BrainClient directly. Mirrors NotesPanelComponent.
#
# Render modes:
#   1. query blank, results []        -> instructional empty state
#   2. query present, results []      -> "no matches" empty state
#   3. results non-empty              -> one row per result (title, score, snippet)
#   4. unavailable: true              -> inline alert (form still rendered)
#
# This spec pins the contract between ProjectShowView and the panel.
require "rails_helper"

RSpec.describe "Tabs::SearchPanelComponent", type: :unit do
  def render_panel(active: true, project_id: "proj-1", query: "", results: [], unavailable: false, active_note_id: nil)
    component = Tabs::SearchPanelComponent.new(
      active:         active,
      project_id:     project_id,
      query:          query,
      results:        results,
      unavailable:    unavailable,
      active_note_id: active_note_id
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "the constant" do
    it "is defined" do
      expect(defined?(Tabs::SearchPanelComponent)).to eq("constant")
    end

    it "is a Class" do
      expect(Tabs::SearchPanelComponent).to be_a(Class)
    end
  end

  # ---------------------------------------------------------------------------
  # Panel root element — same a11y/Stimulus contract as NotesPanelComponent
  # ---------------------------------------------------------------------------
  describe "panel root element" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(active: true)) }

    it "renders a <section> with role=tabpanel" do
      expect(doc).to have_css('section[role="tabpanel"]', visible: :all)
    end

    it "tags itself as the search panel via data-tab-panel" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
    end

    it "does NOT carry data-tabs-target (Stimulus panel targets moved to right-column panes)" do
      expect(doc).not_to have_css('[data-tabs-target="panel"]', visible: :all)
    end
  end

  describe "active flag" do
    it "renders without the 'hidden' class when active: true" do
      doc = Capybara::Node::Simple.new(render_panel(active: true))
      panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
      expect(panel[:class]).not_to match(/\bhidden\b/)
    end

    it "renders with the 'hidden' class when active: false" do
      doc = Capybara::Node::Simple.new(render_panel(active: false))
      panel = doc.find('[role="tabpanel"][data-tab-panel="search"]', visible: :all)
      expect(panel[:class]).to match(/\bhidden\b/)
    end
  end

  # ---------------------------------------------------------------------------
  # Search form — submits GET to the project page with tab=search so query
  # state lives in the URL (round-trippable / shareable).
  # ---------------------------------------------------------------------------
  describe "search form" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(project_id: "proj-1")) }

    it "renders a form" do
      expect(doc).to have_css("form", visible: :all)
    end

    it "submits via GET (URL is round-trippable / shareable)" do
      form = doc.find("form", visible: :all)
      method = (form["method"] || "get").downcase
      expect(method).to eq("get")
    end

    it "submits to the project page (so the controller stays in charge of fetching)" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to eq("/projects/proj-1")
    end

    it "carries tab=search in the form (as a hidden field) so the search tab stays active after submit" do
      form = doc.find("form", visible: :all)
      tab_input = form.find("input[name='tab']", visible: :all)
      expect(tab_input["value"]).to eq("search")
    end

    it "renders an input named q (the query parameter)" do
      expect(doc).to have_css("form input[name='q']", visible: :all)
    end

    it "renders a submit button" do
      expect(doc).to have_css("form button[type='submit'], form input[type='submit']", visible: :all)
    end

    it "pre-fills the q input with the current query value" do
      doc_with_q = Capybara::Node::Simple.new(render_panel(project_id: "proj-1", query: "ostriches"))
      input = doc_with_q.find("form input[name='q']", visible: :all)
      expect(input["value"]).to eq("ostriches")
    end
  end

  # ---------------------------------------------------------------------------
  # Initial / empty state — no query yet
  # ---------------------------------------------------------------------------
  describe "initial state — when query is blank and no results" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(query: "", results: [])) }

    it "still renders the form (so the user can type a query)" do
      expect(doc).to have_css("form input[name='q']", visible: :all)
    end

    it "renders an instructional element (e.g., a paragraph or hint) inviting the user to search" do
      # Don't lock copy — assert presence of a non-form text element. The
      # form alone shouldn't be the only thing on the panel; there should
      # be at least one paragraph-style hint.
      hints = doc.all("p", visible: :all).map(&:text).map(&:strip).reject(&:empty?)
      expect(hints).not_to be_empty
    end

    it "does not render any result rows (no [data-search-result])" do
      expect(doc).not_to have_css('[data-search-result]', visible: :all)
    end

    it "does not render the 'no matches' empty state" do
      expect(doc).not_to have_text(/no matches|no results|nothing found/i)
    end

    it "does not render an unavailable alert" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # No-matches state — query present, results empty
  # ---------------------------------------------------------------------------
  describe "no-matches state — when query is present and results is empty" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(query: "zxcvbn", results: [])) }

    it "renders the form with the query pre-filled" do
      input = doc.find("form input[name='q']", visible: :all)
      expect(input["value"]).to eq("zxcvbn")
    end

    it "renders a 'no matches' style empty state" do
      expect(doc).to have_text(/no.*match|no.*results|nothing found/i)
    end

    it "does not render any result rows" do
      expect(doc).not_to have_css('[data-search-result]', visible: :all)
    end

    it "does not render the unavailable alert" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Populated state — one row per result
  # ---------------------------------------------------------------------------
  describe "populated state — when results is non-empty" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(query: "alpha", results: results)) }

    let(:results) do
      [
        { "note_id" => "note-aaa", "title" => "Alpha", "score" => 0.876, "snippet" => "first <mark>alpha</mark> hit" },
        { "note_id" => "note-bbb", "title" => "Beta",  "score" => 0.123, "snippet" => "second <mark>beta</mark> hit" },
        { "note_id" => "note-ccc", "title" => "Gamma", "score" => 0.001, "snippet" => "third <mark>gamma</mark> hit" }
      ]
    end

    it "renders one [data-search-result] row per result" do
      expect(doc.all('[data-search-result]', visible: :all).size).to eq(3)
    end

    it "renders each result title" do
      expect(doc).to have_text("Alpha")
      expect(doc).to have_text("Beta")
      expect(doc).to have_text("Gamma")
    end

    it "links each row to /notes/:note_id" do
      hrefs = doc.all('a', visible: :all).map { |a| a[:href].to_s }
      expect(hrefs).to include("/notes/note-aaa", "/notes/note-bbb", "/notes/note-ccc")
    end

    it "formats each score to 3 decimal places (matches broth's .toFixed(3) convention)" do
      body = doc.native.to_s
      expect(body).to match(/0\.876/)
      expect(body).to match(/0\.123/)
      expect(body).to match(/0\.001/)
    end

    it "does NOT render the un-rounded float (e.g. 0.8760000001-style noise) for the first row" do
      # Mutation guard: ensure the score is formatted, not interpolated raw.
      noisy = { "note_id" => "note-precision", "title" => "Precise", "score" => 0.123456789, "snippet" => "x" }
      panel = render_panel(query: "x", results: [ noisy ])
      expect(panel).to include("0.123")
      expect(panel).not_to include("0.123456789")
    end

    it "does not render the empty-state copy" do
      expect(doc).not_to have_text(/no.*match|no.*results|nothing found/i)
    end

    it "does not render the unavailable alert" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Snippet safety — only <mark> is rendered as raw HTML; everything else
  # in the snippet must be HTML-escaped. The text between <mark> tags is
  # user-controlled and could contain a payload like <script>.
  # ---------------------------------------------------------------------------
  describe "snippet HTML safety" do
    subject(:html) { render_panel(query: "world", results: results) }

    let(:hostile) do
      "Hello <mark>world</mark> &amp; <script>alert(1)</script>"
    end
    let(:results) do
      [ { "note_id" => "note-xss", "title" => "XSS Test", "score" => 0.5, "snippet" => hostile } ]
    end

    it "renders the <mark>world</mark> element as live HTML (highlight is preserved)" do
      doc = Capybara::Node::Simple.new(html)
      expect(doc).to have_css("mark", text: "world", visible: :all)
    end

    it "does NOT render a live <script> element from the snippet (XSS guard)" do
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css("script", visible: :all)
    end

    it "does NOT contain the literal raw '<script>alert(1)</script>' substring (must be escaped)" do
      expect(html).not_to include("<script>alert(1)</script>")
    end

    it "contains the HTML-escaped form of the script tag (proves escaping happened)" do
      expect(html).to include("&lt;script&gt;")
    end
  end

  # ---------------------------------------------------------------------------
  # Snippet rendering mutation guards — pin behavior the obvious specs miss
  # so refactors of render_snippet/MARK_RE don't silently regress.
  # ---------------------------------------------------------------------------
  describe "snippet rendering mutation guards" do
    it "wraps ONLY the highlighted token in <mark> (mark element does not contain surrounding text)" do
      # If render_snippet were mutated to emit `mark { plain(snippet) }`, the
      # XSS guards would still pass (plain escapes), but the mark would wrap
      # the entire snippet. Pin: mark's text is exactly the captured group.
      html = render_panel(
        query:   "needle",
        results: [ { "note_id" => "n1", "title" => "T", "score" => 0.5, "snippet" => "before <mark>needle</mark> after" } ]
      )
      doc = Capybara::Node::Simple.new(html)
      mark = doc.find("mark", visible: :all)
      expect(mark.text.strip).to eq("needle")
      expect(mark.text).not_to include("before")
      expect(mark.text).not_to include("after")
    end

    it "renders BOTH highlights when a single snippet contains multiple <mark> tags" do
      # If MARK_RE were mutated to non-lazy `.*` or render_snippet stopped
      # iterating after the first match, only one mark would survive.
      html = render_panel(
        query:   "x",
        results: [ { "note_id" => "n1", "title" => "T", "score" => 0.5, "snippet" => "alpha <mark>one</mark> bridge <mark>two</mark> tail" } ]
      )
      doc = Capybara::Node::Simple.new(html)
      marks = doc.all("mark", visible: :all).map { |m| m.text.strip }
      expect(marks).to eq([ "one", "two" ])
      # And the bridge text between marks must still be present and not
      # swallowed by a non-lazy regex.
      expect(doc).to have_text(/alpha .* bridge .* tail/)
    end

    it "treats <mark> with attributes as plain text (escaped) — only the bare lowercase tag is a highlight" do
      # Brain's contract emits bare <mark>. If Brain ever drifted and started
      # emitting <mark class="..."> or <MARK>, the panel must NOT render it
      # as live HTML (defence-in-depth: attacker can't slip attributes
      # through the contract).
      html = render_panel(
        query:   "x",
        results: [ { "note_id" => "n1", "title" => "T", "score" => 0.5, "snippet" => 'plain <mark class="evil" onclick="alert(1)">x</mark> tail' } ]
      )
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css("mark", visible: :all)
      expect(html).to include("&lt;mark")
      expect(html).not_to include('onclick="alert(1)"')
    end
  end

  # ---------------------------------------------------------------------------
  # Typeahead Stimulus wiring
  #
  # Search input is wired to a `search-typeahead` Stimulus controller that
  # debounces input and triggers a Turbo Frame swap on the results frame.
  # The contract here pins the data attributes the Stimulus controller binds to.
  #
  # NOTE: the exact action name is `search-typeahead#queryChanged` — the only
  # contract GREEN has to hit. Rename means rewriting both this spec and the
  # Stimulus controller in lockstep.
  # ---------------------------------------------------------------------------
  describe "typeahead Stimulus wiring" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(project_id: "proj-typeahead")) }

    it "wires the q input with data-controller including 'search-typeahead'" do
      input = doc.find("form input[name='q']", visible: :all)
      expect(input["data-controller"].to_s).to match(/\bsearch-typeahead\b/)
    end

    it "wires the q input with data-action including 'input->search-typeahead#queryChanged'" do
      input = doc.find("form input[name='q']", visible: :all)
      expect(input["data-action"].to_s).to include("input->search-typeahead#queryChanged")
    end

    it "exposes the project id to the Stimulus controller via data-search-typeahead-project-id-value" do
      input = doc.find("form input[name='q']", visible: :all)
      expect(input["data-search-typeahead-project-id-value"]).to eq("proj-typeahead")
    end

    it "exposes the minimum query length (2) via data-search-typeahead-min-length-value" do
      input = doc.find("form input[name='q']", visible: :all)
      expect(input["data-search-typeahead-min-length-value"]).to eq("2")
    end
  end

  # ---------------------------------------------------------------------------
  # Search-results turbo frame
  #
  # The Search panel must contain a turbo-frame#search-results into which the
  # typeahead controller swaps responses. The frame lives INSIDE the panel
  # but OUTSIDE the form so input focus survives across swaps. The frame's
  # `src` is server-rendered when query is present (eager load on direct hit),
  # and absent / empty when the query is blank (no fetch on first paint).
  # ---------------------------------------------------------------------------
  describe "search-results turbo frame" do
    it "renders exactly one <turbo-frame id='search-results'> inside the panel" do
      doc = Capybara::Node::Simple.new(render_panel(project_id: "proj-1"))
      panel = doc.find('[data-tab-panel="search"]', visible: :all)
      expect(panel.all('turbo-frame#search-results', visible: :all).size).to eq(1)
    end

    it "renders the search-results frame OUTSIDE the form (so input focus survives swaps)" do
      doc = Capybara::Node::Simple.new(render_panel(project_id: "proj-1"))
      # Any descendant of the form must NOT be the search-results frame.
      forms_with_frame = doc.all("form turbo-frame#search-results", visible: :all)
      expect(forms_with_frame).to be_empty
    end

    it "renders the form INSIDE the panel (form is the typeahead host, frame is its target)" do
      doc = Capybara::Node::Simple.new(render_panel(project_id: "proj-1"))
      panel = doc.find('[data-tab-panel="search"]', visible: :all)
      expect(panel).to have_css("form", visible: :all)
    end

    it "sets the frame src to the project show URL with the current query when query is present" do
      doc = Capybara::Node::Simple.new(render_panel(project_id: "proj-1", query: "alpha"))
      frame = doc.find("turbo-frame#search-results", visible: :all)
      # Eager-load contract: frame src points at the same controller action
      # with tab=search and the active query echoed back.
      expect(frame["src"].to_s).to include("/projects/proj-1")
      expect(frame["src"].to_s).to include("tab=search")
      expect(frame["src"].to_s).to include("q=alpha")
    end

    it "leaves the frame src absent or empty when query is blank (no fetch on first paint)" do
      doc = Capybara::Node::Simple.new(render_panel(project_id: "proj-1", query: ""))
      frame = doc.find("turbo-frame#search-results", visible: :all)
      expect(frame["src"].to_s).to eq("")
    end

    it "preserves the data-tab-panel='search' marker on the outer <section>" do
      # Mutation guard: hoisting the form/frame must not move the panel marker.
      doc = Capybara::Node::Simple.new(render_panel(project_id: "proj-1"))
      expect(doc).to have_css('section[role="tabpanel"][data-tab-panel="search"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Result rows wired for the shared note-pane
  #
  # Clicking a search result must load the note's editor into the SHARED
  # turbo-frame#note-pane that lives at project-show level (NOT inside the
  # search panel). The contract: each result anchor carries
  # data-turbo-frame="note-pane" and href="/notes/:note_id".
  # ---------------------------------------------------------------------------
  describe "result row turbo-frame wiring" do
    let(:results) do
      [
        { "note_id" => "note-aaa", "title" => "Alpha", "score" => 0.5, "snippet" => "x" },
        { "note_id" => "note-bbb", "title" => "Beta",  "score" => 0.5, "snippet" => "y" }
      ]
    end

    it "wires every result anchor with data-turbo-frame='note-pane' so clicks target the shared pane" do
      doc = Capybara::Node::Simple.new(render_panel(query: "x", results: results))
      anchors = doc.all('[data-search-result] a[href^="/notes/"]', visible: :all)
      expect(anchors).not_to be_empty
      anchors.each do |a|
        expect(a["data-turbo-frame"]).to eq("note-pane"),
          "expected anchor href=#{a[:href]} to carry data-turbo-frame='note-pane', got #{a['data-turbo-frame'].inspect}"
      end
    end

    it "renders one [data-search-result] per result (defends against the wiring spec passing trivially when results: [])" do
      doc = Capybara::Node::Simple.new(render_panel(query: "x", results: results))
      expect(doc.all('[data-search-result]', visible: :all).size).to eq(2)
    end
  end

  # ---------------------------------------------------------------------------
  # Folder-path breadcrumbs on result rows
  #
  # ProjectsController builds {note_id => path_string} from the always-fetched
  # list_notes payload (using the same NoteTreeComponent path-derivation
  # convention) and passes it down. The panel renders the path as a muted
  # breadcrumb ABOVE the title for each row whose note_id is present in the
  # map with a non-empty value. Notes with empty/missing paths render with
  # NO breadcrumb. The component must accept `note_paths:` and default to {}.
  # ---------------------------------------------------------------------------
  describe "result row folder-path breadcrumb" do
    let(:result_with_path)    { { "note_id" => "n-1", "title" => "InDocs", "score" => 0.5, "snippet" => "x" } }
    let(:result_without_path) { { "note_id" => "n-2", "title" => "Root",   "score" => 0.5, "snippet" => "y" } }
    let(:result_unknown)      { { "note_id" => "n-3", "title" => "Ghost",  "score" => 0.5, "snippet" => "z" } }

    def render_with_paths(results:, note_paths:)
      Tabs::SearchPanelComponent.new(
        active:      true,
        project_id:  "proj-1",
        query:       "x",
        results:     results,
        unavailable: false,
        note_paths:  note_paths
      ).render_in(ApplicationController.new.tap { |c| c.request = ActionDispatch::TestRequest.create }.view_context)
    end

    it "renders a breadcrumb element above the title when note_paths supplies a non-empty path for that note_id" do
      html = render_with_paths(results: [ result_with_path ], note_paths: { "n-1" => "docs/internals" })
      doc = Capybara::Node::Simple.new(html)
      row = doc.find('[data-search-result="n-1"]', visible: :all)
      # Breadcrumb is locked structurally via [data-search-path] (not by exact
      # copy) so GREEN can pick the path-format that matches NoteTreeComponent.
      expect(row).to have_css('[data-search-path]', visible: :all)
    end

    it "renders the path string content within the breadcrumb (lenient — substring match against the supplied path)" do
      html = render_with_paths(results: [ result_with_path ], note_paths: { "n-1" => "docs/internals" })
      doc = Capybara::Node::Simple.new(html)
      crumb = doc.find('[data-search-result="n-1"] [data-search-path]', visible: :all)
      # Lock both segment names; format (slashes vs arrows) is GREEN's pick.
      expect(crumb.text).to include("docs")
      expect(crumb.text).to include("internals")
    end

    it "places the breadcrumb BEFORE the title in HTML order (semantic above, not just visually)" do
      html = render_with_paths(results: [ result_with_path ], note_paths: { "n-1" => "docs/internals" })
      # Find positions of the path element vs the title element by index.
      path_idx  = html.index("data-search-path")
      title_idx = html.index("InDocs")
      expect(path_idx).not_to be_nil, "expected the breadcrumb element to be in the rendered HTML"
      expect(title_idx).not_to be_nil
      expect(path_idx).to be < title_idx,
        "expected the [data-search-path] breadcrumb to appear before the title in HTML order"
    end

    it "does NOT render a breadcrumb for a result whose note_id is missing from note_paths (graceful for just-deleted notes)" do
      html = render_with_paths(
        results:    [ result_unknown ],
        note_paths: { "some-other-id" => "docs" }
      )
      doc = Capybara::Node::Simple.new(html)
      row = doc.find('[data-search-result="n-3"]', visible: :all)
      expect(row).not_to have_css('[data-search-path]', visible: :all)
    end

    it "does NOT render a breadcrumb when the path string is empty" do
      html = render_with_paths(
        results:    [ result_without_path ],
        note_paths: { "n-2" => "" }
      )
      doc = Capybara::Node::Simple.new(html)
      row = doc.find('[data-search-result="n-2"]', visible: :all)
      expect(row).not_to have_css('[data-search-path]', visible: :all)
    end

    it "does NOT render the literal word 'undefined' or a stray <undefined> in any row when paths are missing" do
      # Mutation guard: a naive `note_paths[id].to_s` could leak "undefined"
      # into copy if GREEN ever accidentally interpolates a JS-style fallback.
      html = render_with_paths(
        results:    [ result_unknown ],
        note_paths: {}
      )
      expect(html.downcase).not_to include("undefined")
    end

    it "accepts being called with note_paths omitted (default {}) without raising or rendering breadcrumbs" do
      # Pin the default-kwarg contract: existing callers that don't pass
      # note_paths must keep working.
      component = Tabs::SearchPanelComponent.new(
        active:      true,
        project_id:  "proj-1",
        query:       "x",
        results:     [ result_with_path ],
        unavailable: false
      )
      controller = ApplicationController.new
      controller.request = ActionDispatch::TestRequest.create
      html = component.render_in(controller.view_context)
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css('[data-search-path]', visible: :all)
      expect(doc).to have_css('[data-search-result="n-1"]', visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Active-row indicator
  #
  # When the project page is loaded with `?note=:id`, ProjectShowView passes
  # the selected note id down as `active_note_id:`. The matching result row
  # gets a left-accent border so the user can see which row drives the open
  # editor. All other rows render with the transparent (default) border.
  # ---------------------------------------------------------------------------
  describe "active-row indicator" do
    let(:results) do
      [
        { "note_id" => "note-aaa", "title" => "Alpha", "score" => 0.5, "snippet" => "x" },
        { "note_id" => "note-bbb", "title" => "Beta",  "score" => 0.5, "snippet" => "y" }
      ]
    end

    def render_with_active(active_note_id:)
      Tabs::SearchPanelComponent.new(
        active:         true,
        project_id:     "proj-1",
        query:          "x",
        results:        results,
        unavailable:    false,
        active_note_id: active_note_id
      ).render_in(ApplicationController.new.tap { |c| c.request = ActionDispatch::TestRequest.create }.view_context)
    end

    it "marks the row whose note_id matches active_note_id with the border-accent class" do
      doc = Capybara::Node::Simple.new(render_with_active(active_note_id: "note-aaa"))
      row = doc.find('[data-search-result="note-aaa"]', visible: :all)
      expect(row[:class]).to include("border-accent"),
        "Expected active row to carry border-accent; got: #{row[:class]}"
    end

    it "does NOT mark the non-matching row with border-accent" do
      doc = Capybara::Node::Simple.new(render_with_active(active_note_id: "note-aaa"))
      other = doc.find('[data-search-result="note-bbb"]', visible: :all)
      expect(other[:class]).not_to include("border-accent"),
        "Expected non-active row to NOT carry border-accent; got: #{other[:class]}"
    end

    it "marks zero rows when active_note_id is nil (default — no selection)" do
      # Mutation guard: a hardcoded id default would silently mark a row.
      doc = Capybara::Node::Simple.new(
        Tabs::SearchPanelComponent.new(
          active:      true,
          project_id:  "proj-1",
          query:       "x",
          results:     results,
          unavailable: false
        ).render_in(ApplicationController.new.tap { |c| c.request = ActionDispatch::TestRequest.create }.view_context)
      )
      rows = doc.all('[data-search-result]', visible: :all)
      active_rows = rows.select { |r| r[:class].to_s.include?("border-accent") }
      expect(active_rows).to be_empty
    end

    it "marks zero rows when active_note_id matches no result note_id" do
      doc = Capybara::Node::Simple.new(render_with_active(active_note_id: "note-not-in-results"))
      rows = doc.all('[data-search-result]', visible: :all)
      active_rows = rows.select { |r| r[:class].to_s.include?("border-accent") }
      expect(active_rows).to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # No-JS Enter-key submit preserves ?note= (Finding 5)
  #
  # When active_note_id is present the form must carry a hidden note input so
  # pressing Enter from a deep-linked URL keeps the editor pane open.
  # ---------------------------------------------------------------------------
  describe "hidden note input for no-JS Enter-key submit" do
    it "renders a hidden note input when active_note_id is present" do
      doc = Capybara::Node::Simple.new(
        render_panel(active: true, project_id: "proj-1", active_note_id: "note-xyz")
      )
      note_input = doc.find("form input[type='hidden'][name='note']", visible: :all)
      expect(note_input["value"]).to eq("note-xyz")
    end

    it "does NOT render a hidden note input when active_note_id is nil" do
      doc = Capybara::Node::Simple.new(render_panel(active: true, project_id: "proj-1"))
      expect(doc).not_to have_css("form input[type='hidden'][name='note']", visible: :all)
    end
  end

  # ---------------------------------------------------------------------------
  # Stimulus controller registration (Finding 4)
  #
  # The search-typeahead controller must be registered ONLY on the q input,
  # not on the section root, to avoid Stimulus instantiating two controllers.
  # ---------------------------------------------------------------------------
  describe "Stimulus controller registration count (Finding 4)" do
    it "does NOT attach data-controller='search-typeahead' to the section root" do
      doc = Capybara::Node::Simple.new(render_panel(active: true, project_id: "proj-1"))
      section = doc.find('section[role="tabpanel"]', visible: :all)
      expect(section["data-controller"].to_s).not_to include("search-typeahead")
    end

    it "attaches data-controller='search-typeahead' exactly once (on the q input)" do
      html = render_panel(active: true, project_id: "proj-1")
      expect(html.scan('data-controller="search-typeahead"').size).to eq(1)
    end
  end

  # ---------------------------------------------------------------------------
  # Render_snippet with nil / empty / mark-free snippet.
  #
  # Result rows whose snippet is nil or empty must render without error and
  # without a snippet block. A snippet present but containing no <mark> tags
  # must render as plain text without any mark elements.
  # ---------------------------------------------------------------------------
  describe "snippet rendering — nil, empty, and mark-free cases" do
    def result_with_snippet(snippet)
      { "note_id" => "note-snip-1", "title" => "Snip Note", "score" => 0.5, "snippet" => snippet }
    end

    it "renders the result row without error when snippet is nil" do
      expect do
        render_panel(query: "x", results: [ result_with_snippet(nil) ])
      end.not_to raise_error
    end

    it "renders the result row (data-search-result) when snippet is nil" do
      html = render_panel(query: "x", results: [ result_with_snippet(nil) ])
      doc = Capybara::Node::Simple.new(html)
      expect(doc).to have_css('[data-search-result="note-snip-1"]', visible: :all)
    end

    it "does NOT render a <mark> element when snippet is nil" do
      html = render_panel(query: "x", results: [ result_with_snippet(nil) ])
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css("mark", visible: :all)
    end

    it "renders the result row without error when snippet is empty string" do
      expect do
        render_panel(query: "x", results: [ result_with_snippet("") ])
      end.not_to raise_error
    end

    it "renders the result row (data-search-result) when snippet is empty string" do
      html = render_panel(query: "x", results: [ result_with_snippet("") ])
      doc = Capybara::Node::Simple.new(html)
      expect(doc).to have_css('[data-search-result="note-snip-1"]', visible: :all)
    end

    it "does NOT render a <mark> element when snippet is empty string" do
      html = render_panel(query: "x", results: [ result_with_snippet("") ])
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css("mark", visible: :all)
    end

    it "renders plain text without <mark> tags for a snippet with no highlight markers" do
      html = render_panel(query: "x", results: [ result_with_snippet("no marks here") ])
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css("mark", visible: :all)
      expect(html).to include("no marks here")
    end
  end

  # ---------------------------------------------------------------------------
  # Unavailable state — Brain failed; surface alert, keep form available so
  # the user can retry.
  # ---------------------------------------------------------------------------
  describe "unavailable state — when unavailable: true" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(query: "x", results: [], unavailable: true)) }

    it "renders an inline alert (role=alert) — same a11y pattern as NotesPanelComponent" do
      expect(doc).to have_css('[role="alert"]', visible: :all)
    end

    it "the alert mentions 'unavailable' (case-insensitive)" do
      alert = doc.find('[role="alert"]', visible: :all)
      expect(alert.text).to match(/unavailable/i)
    end

    it "still renders the search form so the user can retry" do
      expect(doc).to have_css("form input[name='q']", visible: :all)
    end

    it "does NOT render any result rows when unavailable" do
      expect(doc).not_to have_css('[data-search-result]', visible: :all)
    end

    it "does NOT fall through to the empty-state 'no matches' copy" do
      # Mutation guard: unavailable must not silently degrade to "no matches".
      expect(doc).not_to have_text(/no.*match|no.*results|nothing found/i)
    end
  end
end
