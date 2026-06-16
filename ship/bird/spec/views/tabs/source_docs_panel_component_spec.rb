# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Tabs::SourceDocsPanelComponent", type: :unit do
  def render_panel(active: true, project_id: "proj-1", notes: [], unavailable: false)
    component = Tabs::SourceDocsPanelComponent.new(
      active:      active,
      project_id:  project_id,
      notes:       notes,
      unavailable: unavailable
    )
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "panel root element" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(active: true, notes: [])) }

    it "renders a <section> with role=tabpanel" do
      expect(doc).to have_css('section[role="tabpanel"]', visible: :all)
    end

    it "tags itself as the source_docs panel via data-tab-panel" do
      expect(doc).to have_css('[role="tabpanel"][data-tab-panel="source_docs"]', visible: :all)
    end
  end

  describe "active flag" do
    it "renders without the 'hidden' class when active: true" do
      doc = Capybara::Node::Simple.new(render_panel(active: true, notes: []))
      panel = doc.find('[role="tabpanel"][data-tab-panel="source_docs"]', visible: :all)
      expect(panel[:class]).not_to match(/\bhidden\b/)
    end

    it "renders with the 'hidden' class when active: false" do
      doc = Capybara::Node::Simple.new(render_panel(active: false, notes: []))
      panel = doc.find('[role="tabpanel"][data-tab-panel="source_docs"]', visible: :all)
      expect(panel[:class]).to match(/\bhidden\b/)
    end
  end

  describe "empty state" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(notes: [])) }

    it "renders empty-state headline" do
      expect(doc).to have_text("No source documents yet.")
    end

    it "renders upload prompt" do
      expect(doc).to have_text("Upload files to begin.")
    end

    it "does not render any note rows" do
      anchors = doc.all('a', visible: :all).map { |a| a[:href].to_s }
      expect(anchors.any? { |h| h.start_with?("/notes/") }).to be(false)
    end

    it "does not render the unavailable alert" do
      expect(doc).not_to have_text(/unavailable/i)
    end
  end

  describe "populated state" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(notes: notes)) }

    let(:notes) do
      [
        { "id" => "doc-aaa", "project_id" => "proj-1", "title" => "README.md", "frontmatter" => { "path" => "" } },
        { "id" => "doc-bbb", "project_id" => "proj-1", "title" => "CHANGELOG.md", "frontmatter" => { "path" => "" } }
      ]
    end

    it "does not render the empty-state headline" do
      expect(doc).not_to have_text("No source documents yet.")
    end

    it "renders note titles" do
      expect(doc).to have_text("README.md")
      expect(doc).to have_text("CHANGELOG.md")
    end

    it "renders anchors to /notes/:id" do
      anchors = doc.all('a[href^="/notes/"]', visible: :all)
      expect(anchors.size).to eq(2)
    end

    it "wires anchors to data-turbo-frame='note-pane'" do
      anchors = doc.all('a[href^="/notes/"]', visible: :all)
      anchors.each { |a| expect(a["data-turbo-frame"]).to eq("note-pane") }
    end
  end

  describe "unavailable state" do
    subject(:doc) { Capybara::Node::Simple.new(render_panel(notes: [], unavailable: true)) }

    it "renders the alert text" do
      expect(doc).to have_text(/source documents unavailable/i)
    end

    it "renders with role=alert" do
      expect(doc).to have_css('[role="alert"]', visible: :all)
    end

    it "does NOT render the empty-state headline" do
      expect(doc).not_to have_text("No source documents yet.")
    end

    it "does NOT render any note rows" do
      anchors = doc.all('a', visible: :all).map { |a| a[:href].to_s }
      expect(anchors.any? { |h| h.start_with?("/notes/") }).to be(false)
    end
  end
end
