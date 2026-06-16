# frozen_string_literal: true

# Tabs::NotesPanelComponent — notes tab.
#
# Renders the contents of the Notes tab on the project detail page. Caller
# (ProjectShowView) is responsible for fetching notes from Brain and passing
# the result down. The panel itself is a pure view: it does NOT call BrainClient
# directly.
#
# Three render modes:
#   1. notes:  Array of Note hashes (possibly empty)            -> file tree OR empty state
#   2. unavailable: true                                        -> inline alert
#
# This spec pins the contract between ProjectShowView and the panel.
require "rails_helper"

RSpec.describe "Tabs::NotesPanelComponent", type: :unit do
  def render_panel(active: true, project_id: "proj-1", notes: [], unavailable: false)
    component = Tabs::NotesPanelComponent.new(
      active:      active,
      project_id:  project_id,
      notes:       notes,
      unavailable: unavailable
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "the constant" do
    it "is defined" do
      expect(defined?(Tabs::NotesPanelComponent)).to eq("constant")
    end

    it "is a Class" do
      expect(Tabs::NotesPanelComponent).to be_a(Class)
    end
  end

  describe "panel root element" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(active: true, notes: [])) }

    it "renders a <section> with role=tabpanel" do
      expect(doc).to have_css('section[role="tabpanel"]', visible: :all)
    end

    it "tags itself as the notes panel via data-tab-panel" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="notes"]', visible: :all)
    end
  end

  describe "active flag" do
    it "renders without the 'hidden' class when active: true" do
      doc = Capybara::Node::Simple.new(render_panel(active: true, notes: []))
      panel = doc.find('[role="tabpanel"][data-tab-panel="notes"]', visible: :all)
      expect(panel[:class]).not_to match(/\bhidden\b/)
    end

    it "renders with the 'hidden' class when active: false" do
      doc = Capybara::Node::Simple.new(render_panel(active: false, notes: []))
      panel = doc.find('[role="tabpanel"][data-tab-panel="notes"]', visible: :all)
      expect(panel[:class]).to match(/\bhidden\b/)
    end
  end

  describe "empty state — when notes is []" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(notes: [])) }

    it "renders the headline 'No notes yet.'" do
      expect(doc).to have_text("No notes yet.")
    end

    it "renders the subline 'Upload notes to begin.'" do
      expect(doc).to have_text("Upload notes to begin.")
    end

    it "does not render any note rows (no <a> with href starting with /notes/)" do
      anchors = doc.all('a', visible: :all).map { |a| a[:href].to_s }
      expect(anchors.any? { |h| h.start_with?("/notes/") }).to be(false)
    end

    it "does not render the 'Notes unavailable' alert" do
      expect(doc).not_to have_text(/notes unavailable/i)
    end
  end

  describe "populated state — when notes is non-empty" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(notes: notes)) }

    let(:notes) do
      [
        { "id" => "note-aaa", "project_id" => "proj-1", "title" => "Intro",   "frontmatter" => { "path" => "" } },
        { "id" => "note-bbb", "project_id" => "proj-1", "title" => "Setup",   "frontmatter" => { "path" => "docs/" } },
        { "id" => "note-ccc", "project_id" => "proj-1", "title" => "Deep",    "frontmatter" => { "path" => "docs/internals/" } }
      ]
    end


    it "does not render the empty-state headline" do
      expect(doc).not_to have_text("No notes yet.")
    end

    it "delegates rendering to a NoteTreeComponent (one tree per panel)" do
      # The panel mounts the tree component; the contract is that *some* tree-shaped
      # element exists with a data-controller wiring or a recognizable container.
      # We assert one-or-more note rows are rendered as anchors to /notes/:id.
      anchors = doc.all('a', visible: :all).map { |a| a[:href].to_s }
      note_anchors = anchors.select { |h| h.start_with?("/notes/") }
      expect(note_anchors.size).to eq(3)
    end

    it "renders each note title as link text" do
      expect(doc).to have_text("Intro")
      expect(doc).to have_text("Setup")
      expect(doc).to have_text("Deep")
    end

    it "does not render the 'Notes unavailable' alert" do
      expect(doc).not_to have_text(/notes unavailable/i)
    end

    # ----- shared note-pane hoisted out of the notes panel ----
    # The notes panel is now LEFT-COLUMN-ONLY: it renders the file tree, but
    # the editor / placeholder pane lives at project-show level (a SHARED
    # turbo-frame#note-pane that both Notes and Search target). Anchors still
    # carry data-turbo-frame="note-pane" so the shared frame swaps.

    it "does NOT render a <turbo-frame id='note-pane'> inside the notes panel (hoisted to project-show level)" do
      expect(doc).not_to have_css('turbo-frame#note-pane', visible: :all)
    end

    it "still wires note row anchors to data-turbo-frame='note-pane' so they target the SHARED frame outside the panel" do
      anchors = doc.all('a[href^="/notes/"]', visible: :all)
      expect(anchors).not_to be_empty
      anchors.each { |a| expect(a["data-turbo-frame"]).to eq("note-pane") }
    end

    it "still mounts the file tree (NoteTreeComponent) — the panel keeps the tree even after the pane is hoisted" do
      # Each note renders an anchor to /notes/:id from the tree; if the tree
      # were dropped along with the pane, this assertion would catch it.
      tree_anchors = doc.all('a[href^="/notes/"]', visible: :all)
      expect(tree_anchors.size).to eq(3)
    end
  end

  describe "unavailable state — when unavailable: true" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(notes: [], unavailable: true)) }

    it "renders the inline alert text 'Notes unavailable'" do
      expect(doc).to have_text(/notes unavailable/i)
    end

    it "renders the alert with role=alert (a11y)" do
      expect(doc).to have_css('[role="alert"]', visible: :all)
    end

    it "does NOT render the empty-state headline" do
      # Mutation guard: unavailable must not fall through to empty state.
      expect(doc).not_to have_text("No notes yet.")
    end

    it "does NOT render any note rows" do
      anchors = doc.all('a', visible: :all).map { |a| a[:href].to_s }
      expect(anchors.any? { |h| h.start_with?("/notes/") }).to be(false)
    end
  end
end
