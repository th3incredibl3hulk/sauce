# frozen_string_literal: true

# Notes::NoteTreeComponent — file-tree view of notes grouped by frontmatter["path"].
#
# Contract:
#   - notes with frontmatter["path"] absent / "" / nil land at the tree ROOT.
#   - notes with frontmatter["path"] = "docs/" land in folder "docs".
#   - notes with "docs/internals/" land in nested folder "docs" -> "internals".
#   - empty path segments (from leading/trailing/double slashes) are trimmed.
#   - each folder row carries data-controller="folder-toggle" and a default-expanded
#     child container (no "hidden" class).
#   - each note row is an <a href="/notes/:id"> with the note title as text.
#   - if frontmatter["type"] is present, a tiny badge is rendered in the row.
#   - per-row delete button (form to DELETE /notes/:id) is rendered, hover-revealed.
require "rails_helper"

RSpec.describe "Notes::NoteTreeComponent", type: :unit do
  def render_tree(notes:)
    component = Notes::NoteTreeComponent.new(notes: notes)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "the constant" do
    it "is defined" do
      expect(defined?(Notes::NoteTreeComponent)).to eq("constant")
    end

    it "is a Class" do
      expect(Notes::NoteTreeComponent).to be_a(Class)
    end
  end

  describe "rendering a single root-level note (no path)" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) { [ { "id" => "n1", "title" => "Root Note", "frontmatter" => {} } ] }


    it "renders an <a> with href=/notes/n1" do
      expect(doc).to have_css('a[href="/notes/n1"]', visible: :all)
    end

    it "renders the note title" do
      expect(doc).to have_text("Root Note")
    end

    it "does not render any folder row" do
      expect(doc).not_to have_css('[data-controller~="folder-toggle"]', visible: :all)
    end
  end

  describe "rendering notes at root when frontmatter['path'] is nil/empty/missing" do
    it "treats nil path as root" do
      doc = Capybara::Node::Simple.new(render_tree(notes: [ { "id" => "n", "title" => "X", "frontmatter" => { "path" => nil } } ]))
      expect(doc).to have_css('a[href="/notes/n"]', visible: :all)
      expect(doc).not_to have_css('[data-controller~="folder-toggle"]', visible: :all)
    end

    it "treats empty-string path as root" do
      doc = Capybara::Node::Simple.new(render_tree(notes: [ { "id" => "n", "title" => "X", "frontmatter" => { "path" => "" } } ]))
      expect(doc).to have_css('a[href="/notes/n"]', visible: :all)
      expect(doc).not_to have_css('[data-controller~="folder-toggle"]', visible: :all)
    end

    it "treats absent frontmatter as root" do
      doc = Capybara::Node::Simple.new(render_tree(notes: [ { "id" => "n", "title" => "X" } ]))
      expect(doc).to have_css('a[href="/notes/n"]', visible: :all)
    end
  end

  describe "rendering one-level folder grouping" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) do
      [
        { "id" => "n1", "title" => "ReadMe", "frontmatter" => {} },
        { "id" => "n2", "title" => "Intro",  "frontmatter" => { "path" => "docs/" } },
        { "id" => "n3", "title" => "API",    "frontmatter" => { "path" => "docs/" } }
      ]
    end


    it "renders exactly one folder element" do
      expect(doc.all('[data-controller~="folder-toggle"]', visible: :all).size).to eq(1)
    end

    it "renders the folder label 'docs'" do
      expect(doc).to have_text("docs")
    end

    it "renders all three note links" do
      expect(doc).to have_css('a[href="/notes/n1"]', visible: :all)
      expect(doc).to have_css('a[href="/notes/n2"]', visible: :all)
      expect(doc).to have_css('a[href="/notes/n3"]', visible: :all)
    end

    it "places the root note at the top level (not inside the folder children)" do
      # Find the folder element; n1 anchor must NOT be a descendant of it.
      folder = doc.find('[data-controller~="folder-toggle"]', visible: :all)
      inside = folder.all('a[href="/notes/n1"]', visible: :all)
      expect(inside).to be_empty
    end

    it "places n2 and n3 inside the docs folder children" do
      folder = doc.find('[data-controller~="folder-toggle"]', visible: :all)
      expect(folder).to have_css('a[href="/notes/n2"]', visible: :all)
      expect(folder).to have_css('a[href="/notes/n3"]', visible: :all)
    end
  end

  describe "rendering nested folders" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) do
      [
        { "id" => "deep", "title" => "Deep", "frontmatter" => { "path" => "docs/internals/" } }
      ]
    end


    it "renders two folder elements (docs and internals)" do
      expect(doc.all('[data-controller~="folder-toggle"]', visible: :all).size).to eq(2)
    end

    it "renders folder label 'docs'" do
      expect(doc).to have_text("docs")
    end

    it "renders folder label 'internals'" do
      expect(doc).to have_text("internals")
    end

    it "nests 'internals' inside 'docs' (internals folder is a descendant of docs)" do
      docs_folder = doc.all('[data-controller~="folder-toggle"]', visible: :all).find { |f| f.text.include?("docs") }
      expect(docs_folder).not_to be_nil
      nested = docs_folder.all('[data-controller~="folder-toggle"]', visible: :all)
      expect(nested.size).to eq(1)
    end

    it "places the note inside the deepest folder" do
      docs_folder = doc.all('[data-controller~="folder-toggle"]', visible: :all).find { |f| f.text.include?("docs") }
      expect(docs_folder).to have_css('a[href="/notes/deep"]', visible: :all)
    end
  end

  describe "path normalization (empty segments trimmed)" do
    it "treats 'docs//intro/' as docs -> intro (double slash collapsed)" do
      doc = Capybara::Node::Simple.new(
        render_tree(notes: [ { "id" => "n", "title" => "X", "frontmatter" => { "path" => "docs//intro/" } } ])
      )
      expect(doc.all('[data-controller~="folder-toggle"]', visible: :all).size).to eq(2)
    end

    it "treats '/docs/' as a single 'docs' folder (leading slash trimmed)" do
      doc = Capybara::Node::Simple.new(
        render_tree(notes: [ { "id" => "n", "title" => "X", "frontmatter" => { "path" => "/docs/" } } ])
      )
      expect(doc.all('[data-controller~="folder-toggle"]', visible: :all).size).to eq(1)
    end
  end

  describe "default expanded — folder children are not hidden on first paint" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) { [ { "id" => "n", "title" => "X", "frontmatter" => { "path" => "docs/" } } ] }


    it "renders the folder's children container without the 'hidden' class" do
      folder = doc.find('[data-controller~="folder-toggle"]', visible: :all)
      # The children container is the folder-toggle target; assert no 'hidden' class
      # on the part of the folder that holds the child rows.
      child_container = folder.find('[data-folder-toggle-target="children"]', visible: :all)
      expect(child_container[:class].to_s).not_to match(/\bhidden\b/)
    end
  end

  describe "depth indentation classes" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) do
      [
        { "id" => "root", "title" => "Root",  "frontmatter" => {} },
        { "id" => "n1",   "title" => "Lvl1",  "frontmatter" => { "path" => "a/" } },
        { "id" => "n2",   "title" => "Lvl2",  "frontmatter" => { "path" => "a/b/" } }
      ]
    end


    it "tags each note row with a data-depth attribute reflecting nesting level" do
      # Root-level depth=0, one-level-deep depth=1, two-deep depth=2.
      # The exact attribute name is locked here so impl can't drift.
      root_anchor = doc.find('a[href="/notes/root"]', visible: :all)
      expect(root_anchor[:"data-depth"]).to eq("0")

      n1_anchor = doc.find('a[href="/notes/n1"]', visible: :all)
      expect(n1_anchor[:"data-depth"]).to eq("1")

      n2_anchor = doc.find('a[href="/notes/n2"]', visible: :all)
      expect(n2_anchor[:"data-depth"]).to eq("2")
    end
  end

  describe "type badge" do
    it "renders a type badge when frontmatter['type'] is present" do
      doc = Capybara::Node::Simple.new(
        render_tree(notes: [ { "id" => "n", "title" => "X", "frontmatter" => { "type" => "spec" } } ])
      )
      expect(doc).to have_text(/spec/i)
    end

    it "does NOT render a type badge when frontmatter['type'] is absent" do
      doc = Capybara::Node::Simple.new(
        render_tree(notes: [ { "id" => "n", "title" => "OnlyTitle", "frontmatter" => {} } ])
      )
      # Heuristic: no extra text outside the title / structural labels.
      # Specifically there should be no element with text matching 'spec' (an arbitrary type).
      expect(doc).not_to have_text(/\bspec\b/i)
    end
  end

  describe "per-row delete button" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) { [ { "id" => "kill-me", "title" => "Trash", "frontmatter" => {} } ] }


    it "renders a form pointing at DELETE /notes/:id for each note" do
      expect(doc).to have_css('form[action="/notes/kill-me"]', visible: :all)
    end

    it "the form uses POST + _method=delete (Rails-compatible)" do
      form = doc.find('form[action="/notes/kill-me"]', visible: :all)
      expect(form[:method].to_s.downcase).to eq("post")
      hidden = form.find('input[name="_method"]', visible: :all)
      expect(hidden[:value]).to eq("delete")
    end

    it "the form opens a confirmation dialog (data-action wires to dialog#open)" do
      # The visible button should NOT submit directly — it should open the dialog,
      # mirroring DeleteProjectDialogComponent.
      button = doc.find('button[data-note-id="kill-me"]', visible: :all)
      expect(button[:"data-action"].to_s).to match(/dialog#open/)
    end
  end

  describe "ordering — notes within a folder render in a stable order" do
    subject(:doc) { Capybara::Node::Simple.new(render_tree(notes: notes)) }

    let(:notes) do
      [
        { "id" => "z", "title" => "Zeta",  "frontmatter" => { "path" => "docs/" } },
        { "id" => "a", "title" => "Alpha", "frontmatter" => { "path" => "docs/" } },
        { "id" => "m", "title" => "Mu",    "frontmatter" => { "path" => "docs/" } }
      ]
    end


    it "renders notes within a folder sorted alphabetically by title (case-insensitive)" do
      titles = doc.all('a[href^="/notes/"]', visible: :all).map(&:text).map(&:strip)
      expect(titles).to eq(%w[Alpha Mu Zeta])
    end
  end
end
