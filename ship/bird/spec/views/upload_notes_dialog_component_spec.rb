# frozen_string_literal: true

# RED specs for UploadNotesDialogComponent (Phlex view).
#
# Mirrors test pattern from spec/views/projects_index_view_spec.rb (render
# through ApplicationController#view_context, inspect with Capybara::Node::Simple).
#
# Stimulus controller name choice: "upload-notes" (kebab-case Stimulus
# convention, file: app/javascript/controllers/upload_notes_controller.js).
# Targets asserted: file (file input), count (selected-count display),
# submit (submit button). Action asserted: change->upload-notes#filesSelected.
#
# TODO: designer pass on the dialog visual is out of scope.
require "rails_helper"

RSpec.describe "UploadNotesDialogComponent", type: :unit do
  def render_view(project:)
    view = UploadNotesDialogComponent.new(project: project)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    view.render_in(vc)
  end

  subject(:html) { render_view(project: project) }

  let(:project) do
    {
      "id"   => "aaa00000-0000-0000-0000-000000000001",
      "name" => "Upload Test Project"
    }
  end

  let(:doc) { Capybara::Node::Simple.new(render_view(project: project)) }


  describe "dialog shell" do
    it "renders a <dialog> element" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("dialog")
    end
  end

  describe "form" do
    it "posts to /projects/:project_id/notes/upload" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("form[action='/projects/#{project['id']}/notes/upload'][method='post']")
    end

    it "is multipart/form-data so file content is uploaded as bytes" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("form[enctype='multipart/form-data']")
    end
  end

  describe "file input" do
    it "renders a file input named notes[] for individual files" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("input[type='file'][name='notes[]'][multiple]")
    end

    it "renders a folder input with webkitdirectory" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("input[type='file'][webkitdirectory]")
    end

    it "wires file input to 'file' target and folder input to 'folder' target" do
      html = render_view(project: project)
      expect(html).to match(/data-upload-notes-target=("|')[^"']*\bfile\b[^"']*("|')/)
      expect(html).to match(/data-upload-notes-target=("|')[^"']*\bfolder\b[^"']*("|')/)
    end

    it "fires change->upload-notes#filesSelected on both inputs" do
      html = render_view(project: project)
      expect(html.scan(/change->upload-notes#filesSelected/).length).to eq(2)
    end

    it "renders allowed extensions on both inputs" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      inputs = doc.all("input[type=file]", visible: :all)
      inputs.each do |inp|
        rendered = inp["data-allowed-extensions"].split(",").to_set
        expect(rendered).to eq(SourceDocument::ALLOWED_EXTENSIONS.to_set)
      end
    end
  end

  describe "count display" do
    it "renders an element wired to the upload-notes 'count' Stimulus target" do
      html = render_view(project: project)
      expect(html).to match(/data-upload-notes-target=("|')[^"']*\bcount\b[^"']*("|')/)
    end
  end

  describe "submit button" do
    it "renders a submit button" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("button[type='submit']")
    end

    it "starts disabled (Stimulus enables it once files are selected)" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("button[type='submit'][disabled]")
    end

    it "is wired to the upload-notes 'submit' Stimulus target" do
      html = render_view(project: project)
      expect(html).to match(/data-upload-notes-target=("|')[^"']*\bsubmit\b[^"']*("|')/)
    end
  end

  describe "Stimulus controller wiring" do
    it "declares the upload-notes Stimulus controller on a wrapping element" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css('[data-controller~="upload-notes"]')
    end
  end

  describe "CSRF" do
    it "renders a hidden authenticity_token input inside the form" do
      doc = Capybara::Node::Simple.new(render_view(project: project))
      expect(doc).to have_css("form input[type='hidden'][name='authenticity_token']", visible: :all)
    end
  end
end
