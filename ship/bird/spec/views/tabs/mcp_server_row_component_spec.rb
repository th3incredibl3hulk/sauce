# frozen_string_literal: true

# Tabs::McpServerRowComponent — left-column summary row in the master/detail
# MCP servers UI. Click a row to load its edit form into the right pane via
# Turbo Frame navigation. The row itself is wrapped in a turbo_frame so the
# update controller can replace it via a Turbo Stream after a save.
require "rails_helper"

RSpec.describe "Tabs::McpServerRowComponent", type: :unit do
  let(:project_id) { "5e2ef45a-0000-0000-0000-aaaaaaaa11ff" }
  let(:server) do
    {
      "server_id"   => "explore",
      "active"      => true,
      "description" => "Exploration server",
      "updated_at"  => "2026-01-01T12:34:56Z"
    }
  end

  def render_row(project_id:, server:)
    component = Tabs::McpServerRowComponent.new(project_id: project_id, server: server)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  describe "turbo-frame wrapper (left summary row identity)" do
    subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

    it "wraps the row in a turbo-frame with id 'mcp-server-{server_id}'" do
      expect(doc).to have_css('turbo-frame#mcp-server-explore', visible: :all)
    end

    it "does NOT wrap the row in turbo-frame#mcp-server-detail (the right pane is separate)" do
      expect(doc).not_to have_css('turbo-frame#mcp-server-detail', visible: :all)
    end
  end

  describe "click target — Turbo Frame navigation into the detail pane" do
    subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

    it "renders a clickable <a> link as the row trigger" do
      expect(doc).to have_css("a[href]", visible: :all)
    end

    it "the link href points to project_mcp_server_path(project_id, server_id)" do
      link = doc.find("a[data-turbo-frame]", visible: :all)
      expect(link["href"]).to eq("/projects/#{project_id}/mcp_servers/explore")
    end

    it "the link's data-turbo-frame attribute is 'mcp-server-detail' (so the response targets the right pane, not the row)" do
      link = doc.find("a[data-turbo-frame]", visible: :all)
      expect(link["data-turbo-frame"]).to eq("mcp-server-detail")
    end
  end

  describe "no inline edit form (master/detail refactor)" do
    subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

    it "renders zero <form> elements (the form moved to the detail pane)" do
      expect(doc.all("form", visible: :all)).to be_empty
    end

    it "renders zero <input> elements inside the row" do
      expect(doc.all("input", visible: :all)).to be_empty
    end

    it "renders zero <textarea> elements inside the row" do
      expect(doc.all("textarea", visible: :all)).to be_empty
    end
  end

  describe "row content — name, active state, updated_at" do
    subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

    it "renders the server_id as visible text (e.g. 'explore')" do
      # CSS class capitalize may title-case visually; assert case-insensitively.
      html = doc.native.to_s
      expect(html).to match(/explore/i)
    end

    it "renders an active state indicator when server[active] is true" do
      # Lock the contract on a data attribute, not a specific glyph or class.
      expect(doc).to have_css('[data-mcp-server-active="true"]', visible: :all)
    end

    context "when server[active] is false" do
      let(:server) do
        {
          "server_id"   => "explore",
          "active"      => false,
          "description" => "Exploration server",
          "updated_at"  => "2026-01-01T12:34:56Z"
        }
      end

      it "renders an inactive state indicator (data-mcp-server-active='false')" do
        expect(doc).to have_css('[data-mcp-server-active="false"]', visible: :all)
      end
    end

    it "renders the updated_at timestamp content (some recognisable form of the date)" do
      html = doc.native.to_s
      # Either the raw ISO date or a formatted version including the year.
      expect(html).to match(/2026/)
    end
  end

  # Findings 67+68 — branches not exercised by the happy-path/inactive specs.
  describe "unconfigured branch — active: false AND description blank" do
    context "when active is false and description is nil" do
      subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

      let(:server) do
        {
          "server_id"   => "admin",
          "active"      => false,
          "description" => nil,
          "updated_at"  => nil
        }
      end


      it "renders the 'not configured' badge text" do
        expect(doc).to have_text("not configured")
      end

      it "does NOT render the format_time UPDATED_AT class (no timestamp branch ran)" do
        # Mutually-exclusive branches in the template: format_time uses the
        # UPDATED_AT class; "not configured" uses UNCONFIGURED. Pin that the
        # timestamp branch did NOT also fire when updated_at is nil.
        html = doc.native.to_s
        expect(html).not_to match(/text-foreground\/35[^"]*"\s*>\s*\d/)
      end
    end

    context "when active is false and description is empty string" do
      subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

      let(:server) do
        {
          "server_id"   => "admin",
          "active"      => false,
          "description" => "",
          "updated_at"  => nil
        }
      end


      it "renders the 'not configured' badge text" do
        expect(doc).to have_text("not configured")
      end
    end

    context "when active is true (configured) — even if description is blank" do
      subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

      let(:server) do
        {
          "server_id"   => "admin",
          "active"      => true,
          "description" => "",
          "updated_at"  => nil
        }
      end


      it "does NOT render the 'not configured' badge (active overrides blank description)" do
        expect(doc).to have_no_text("not configured")
      end
    end
  end

  # Symbol-keyed hash — proves ServerHashAccessor falls back to symbol keys
  # so a controller path (e.g. pending_server_hash on error) that ever rebuilds
  # the hash with symbol keys would still render correctly.
  describe "symbol-keyed server hash" do
    subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

    let(:server) do
      {
        server_id:   "explore",
        active:      true,
        description: "Exploration server",
        updated_at:  "2026-01-01T12:34:56Z"
      }
    end


    it "renders the server_id as visible text" do
      expect(doc.native.to_s).to match(/explore/i)
    end

    it "renders the link href pointing to project_mcp_server_path with the symbol-keyed server_id" do
      link = doc.find("a[data-turbo-frame]", visible: :all)
      expect(link["href"]).to eq("/projects/#{project_id}/mcp_servers/explore")
    end

    it "renders the active state indicator (data-mcp-server-active='true') from the symbol key" do
      expect(doc).to have_css('[data-mcp-server-active="true"]', visible: :all)
    end
  end

  # Symbol-keyed inactive — exercises server_active's symbol-key fallback when
  # active is false (must NOT collapse via `||` because false is falsy).
  describe "symbol-keyed server hash with active: false" do
    subject(:doc) { Capybara::Node::Simple.new(render_row(project_id: project_id, server: server)) }

    let(:server) do
      {
        server_id:   "admin",
        active:      false,
        description: "Admin server",
        updated_at:  nil
      }
    end


    it "reads active: false from the symbol key (data-mcp-server-active='false')" do
      expect(doc).to have_css('[data-mcp-server-active="false"]', visible: :all)
    end
  end
end
