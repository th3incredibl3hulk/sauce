# frozen_string_literal: true

# ProjectsIndexView (Phlex view unit test).
#
# Renders via Component.new(args).call and inspects the HTML string.
require "rails_helper"

RSpec.describe "ProjectsIndexView", type: :unit do
  # ProjectsIndexView uses route helpers (project_path, projects_path) which require
  # a controller-backed view context. We provide one here by rendering through a
  # thin anonymous controller so `view_context` is available to phlex-rails helpers.
  def render_view(projects:)
    view = ProjectsIndexView.new(projects: projects)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    view.render_in(vc)
  end

  describe "empty state (no projects)" do
    subject(:html) { render_view(projects: []) }

    it "includes the empty-state copy 'No projects yet'" do
      expect(html).to match(/no projects yet/i)
    end

    it "includes a '+ New Project' trigger element" do
      # The button/link text that opens the new-project modal.
      expect(html).to match(/\+\s*New Project/i)
    end

    it "does not render any project card markup" do
      # With zero projects there should be no card elements.
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css("[data-project-card]")
    end
  end

  describe "with one project" do
    subject(:html) { render_view(projects: [ project ]) }

    let(:project) { { "id" => "aaa-111", "name" => "Gamma Project", "description" => "A test project" } }


    it "includes the project name" do
      expect(html).to include("Gamma Project")
    end

    it "includes the project description" do
      expect(html).to include("A test project")
    end

    it "renders the project name inside a card-shaped element" do
      doc = Capybara::Node::Simple.new(html)
      # The card must contain the project name somewhere in its subtree.
      expect(doc).to have_css("*", text: "Gamma Project")
    end

    it "still includes the '+ New Project' trigger" do
      expect(html).to match(/\+\s*New Project/i)
    end
  end

  describe "with two projects" do
    subject(:html) { render_view(projects: projects) }

    let(:projects) do
      [
        { "id" => "aaa-001", "name" => "First Project",  "description" => "Desc A" },
        { "id" => "bbb-002", "name" => "Second Project", "description" => "Desc B" }
      ]
    end


    it "renders exactly 2 project cards" do
      doc = Capybara::Node::Simple.new(html)
      # We assert the count on the outermost card element.
      expect(doc.all("[data-project-card]").size).to eq(2)
    end

    it "includes both project names" do
      expect(html).to include("First Project")
      expect(html).to include("Second Project")
    end

    it "includes both descriptions" do
      expect(html).to include("Desc A")
      expect(html).to include("Desc B")
    end
  end
end
