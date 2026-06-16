# frozen_string_literal: true

# Tabs::McpServerDetailFrameComponent — right-pane edit-form container in
# the master/detail MCP UI. Thin wrapper that renders a turbo-frame with id
# 'mcp-server-detail' and delegates the body to McpServerDetailComponent.
# Mirrors the SearchResultsFrameComponent precedent.
require "rails_helper"

RSpec.describe "Tabs::McpServerDetailFrameComponent", type: :unit do
  let(:project_id) { "5e2ef45a-0000-0000-0000-aaaaaaaa11ff" }
  let(:server) do
    {
      "server_id"   => "explore",
      "active"      => true,
      "description" => "Exploration server",
      "updated_at"  => "2026-01-01T12:34:56Z"
    }
  end

  def render_frame(project_id:, server:, error: nil)
    kwargs = { project_id: project_id, server: server }
    kwargs[:error] = error unless error.nil?
    component = Tabs::McpServerDetailFrameComponent.new(**kwargs)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "frame wrapper" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    it "renders a turbo-frame with id 'mcp-server-detail'" do
      expect(doc).to have_css("turbo-frame#mcp-server-detail", visible: :all)
    end

    it "renders exactly one turbo-frame (no nested or sibling frames)" do
      expect(doc.all("turbo-frame", visible: :all).size).to eq(1)
    end
  end

  describe "edit form inside the frame" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    it "renders a <form> inside the turbo-frame" do
      frame = doc.find("turbo-frame#mcp-server-detail", visible: :all)
      expect(frame).to have_css("form", visible: :all)
    end

    it "the form's action points to project_mcp_server_path(project_id, server_id)" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to eq("/projects/#{project_id}/mcp_servers/explore")
    end

    it "submits as PATCH (uses Rails' _method=patch hidden field)" do
      doc_html = doc.native.to_s
      expect(doc_html).to match(/name=("|')_method("|')[^>]+value=("|')patch("|')/i)
    end
  end

  describe "description input pre-populated with server description" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    it "renders an input/textarea named 'server[description]'" do
      expect(doc).to have_css('[name="server[description]"]', visible: :all)
    end

    it "pre-populates the description field with the current value" do
      field = doc.find('[name="server[description]"]', visible: :all)
      # Could be an <input value="…"> or a <textarea>…</textarea>; check both.
      value = field.value || field.text
      expect(value.to_s).to include("Exploration server")
    end
  end

  describe "active checkbox state — server[active] is true" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    it "renders a checkbox named 'server[active]'" do
      expect(doc).to have_css('input[type="checkbox"][name="server[active]"]', visible: :all)
    end

    it "the active checkbox is checked when server[active] is true" do
      box = doc.find('input[type="checkbox"][name="server[active]"]', visible: :all)
      expect(box["checked"]).to be_truthy
    end
  end

  describe "active checkbox state — server[active] is false" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    let(:server) do
      {
        "server_id"   => "explore",
        "active"      => false,
        "description" => "Exploration server",
        "updated_at"  => "2026-01-01T12:34:56Z"
      }
    end


    it "the active checkbox is NOT checked when server[active] is false" do
      box = doc.find('input[type="checkbox"][name="server[active]"]', visible: :all)
      expect(box["checked"]).to be_falsey
    end
  end

  describe "error state — error: kwarg is set" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_frame(project_id: project_id, server: server, error: "description too long")
      )
    end

    it "renders an [role='alert'] element when error: is set" do
      expect(doc).to have_css('[role="alert"]', visible: :all)
    end

    it "the alert contains the error message" do
      alert = doc.find('[role="alert"]', visible: :all)
      expect(alert.text).to include("description too long")
    end
  end

  describe "no error — error: kwarg omitted" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    it "does NOT render any [role='alert'] element" do
      expect(doc).not_to have_css('[role="alert"]', visible: :all)
    end
  end

  # Symbol-keyed hash — proves ServerHashAccessor (included by
  # McpServerDetailComponent) falls back to symbol keys, so a controller path
  # (e.g. pending_server_hash on validation error) that rebuilds the hash with
  # symbol keys would still render the detail pane correctly.
  describe "symbol-keyed server hash" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    let(:server) do
      {
        server_id:   "explore",
        active:      true,
        description: "Exploration server",
        updated_at:  "2026-01-01T12:34:56Z"
      }
    end

    it "renders a turbo-frame with id 'mcp-server-detail'" do
      expect(doc).to have_css("turbo-frame#mcp-server-detail", visible: :all)
    end

    it "the form's action points to project_mcp_server_path with the symbol-keyed server_id" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to eq("/projects/#{project_id}/mcp_servers/explore")
    end

    it "pre-populates the description field from the symbol-keyed description" do
      field = doc.find('[name="server[description]"]', visible: :all)
      value = field.value || field.text
      expect(value.to_s).to include("Exploration server")
    end

    it "the active checkbox is checked when symbol-keyed active is true" do
      box = doc.find('input[type="checkbox"][name="server[active]"]', visible: :all)
      expect(box["checked"]).to be_truthy
    end
  end

  # Symbol-keyed inactive — exercises server_active's symbol-key fallback when
  # active is false (must NOT collapse via `||` because false is falsy).
  describe "symbol-keyed inactive" do
    subject(:doc) { Capybara::Node::Simple.new(render_frame(project_id: project_id, server: server)) }

    let(:server) do
      {
        server_id:   "explore",
        active:      false,
        description: "Exploration server",
        updated_at:  "2026-01-01T12:34:56Z"
      }
    end

    it "the active checkbox is NOT checked when symbol-keyed active is false" do
      box = doc.find('input[type="checkbox"][name="server[active]"]', visible: :all)
      expect(box["checked"]).to be_falsey
    end

    it "still renders the form action with the symbol-keyed server_id" do
      form = doc.find("form", visible: :all)
      expect(form["action"]).to eq("/projects/#{project_id}/mcp_servers/explore")
    end
  end
end
