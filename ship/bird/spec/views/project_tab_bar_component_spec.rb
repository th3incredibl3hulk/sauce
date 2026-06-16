# frozen_string_literal: true

# ProjectTabBarComponent (Phlex view unit test).
#
# Pure tab-bar rendering: 4 triggers, aria-selected on the active one,
# URLs include ?tab=X for client-only / no-JS fallback navigation.
require "rails_helper"

RSpec.describe "ProjectTabBarComponent", type: :unit do
  def render_component(project_id:, active_tab:)
    component = ProjectTabBarComponent.new(project_id: project_id, active_tab: active_tab)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    component.render_in(vc)
  end

  let(:project_id) { "aaa00000-0000-0000-0000-000000000001" }

  describe "structure" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "notes")) }

    it "renders a [role=tablist]" do
      expect(doc).to have_css('[role="tablist"]')
    end

    it "renders exactly 6 [role=tab] triggers" do
      expect(doc.all('[role="tab"]').size).to eq(6)
    end
  end

  describe "trigger URLs (?tab=X for no-JS fallback)" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "notes")) }

    it "the Notes trigger href includes ?tab=notes" do
      tab = doc.all('[role="tab"]').find { |t| t.text.strip.match?(/notes/i) }
      expect(tab[:href]).to include("?tab=notes").or include("/projects/#{project_id}")
      expect(tab[:href]).to match(/tab=notes/)
    end

    it "the Search trigger href includes ?tab=search" do
      tab = doc.all('[role="tab"]').find { |t| t.text.strip.match?(/search/i) }
      expect(tab[:href]).to match(/tab=search/)
    end

    it "the MCP trigger href includes ?tab=mcp" do
      tab = doc.all('[role="tab"]').find { |t| t.text.strip.match?(/^mcp$/i) }
      expect(tab[:href]).to match(/tab=mcp(?!_)/)
    end

    it "the MCP Logs trigger href includes ?tab=mcp_logs" do
      tab = doc.all('[role="tab"]').find { |t| t.text.strip.match?(/mcp logs/i) }
      expect(tab[:href]).to match(/tab=mcp_logs/)
    end

    it "the Documents trigger href includes ?tab=source_docs" do
      tab = doc.all('[role="tab"]').find { |t| t.text.strip.match?(/documents/i) }
      expect(tab[:href]).to match(/tab=source_docs/)
    end
  end

  describe "active tab — when active_tab: 'notes'" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "notes")) }

    it "marks exactly one trigger aria-selected=true" do
      expect(doc.all('[role="tab"][aria-selected="true"]').size).to eq(1)
    end

    it "marks the Notes trigger aria-selected=true" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/notes/i)
    end

    it "marks the other 5 triggers aria-selected=false" do
      expect(doc.all('[role="tab"][aria-selected="false"]').size).to eq(5)
    end
  end

  describe "active tab — when active_tab: 'search'" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "search")) }

    it "marks the Search trigger aria-selected=true" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/search/i)
    end
  end

  describe "active tab — when active_tab: 'mcp'" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "mcp")) }

    it "marks the MCP trigger aria-selected=true" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/^mcp$/i)
    end
  end

  # Invalid active_tab
  context "with an active_tab not in the TABS list" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "bogus")) }

    it "does not crash — renders successfully" do
      expect { render_component(project_id: project_id, active_tab: "bogus") }.not_to raise_error
    end

    it "zero tabs have aria-selected=true (no default-fallback selection)" do
      # Locks the contract: an unknown tab key must not silently select any tab.
      # If someone adds a fallback-to-notes behavior, this spec will catch it
      # and prompt a deliberate discussion.
      expect(doc.all('[role="tab"][aria-selected="true"]').size).to eq(0)
    end

    it "all 6 tabs have aria-selected=false" do
      expect(doc.all('[role="tab"][aria-selected="false"]').size).to eq(6)
    end
  end

  # Regression: tab underline must follow aria-selected, not server-rendered
  # class. Every tab anchor must carry the aria-selected: variant classes so
  # the Stimulus tabs_controller's setAttribute("aria-selected", …) drives the
  # visible underline. If TAB_BASE loses "aria-selected:border-accent" this
  # spec will catch it.
  describe "aria-selected variant classes (underline-follows-click regression)" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "notes")) }

    it "every [role=tab] anchor carries the aria-selected:border-accent variant" do
      tabs = doc.all('[role="tab"]')
      expect(tabs.size).to eq(6)
      tabs.each do |tab|
        expect(tab[:class]).to include("aria-selected:border-accent"),
          "Expected tab '#{tab.text.strip}' to have aria-selected:border-accent in its class; got: #{tab[:class]}"
      end
    end

    # Mutation guard: every piece of the variant contract must be present on
    # every tab anchor. If TAB_BASE drops `border-transparent` the inactive
    # tabs lose their reserved underline space and shift on click; if it
    # drops `aria-selected:text-foreground` the active tab text doesn't
    # darken. Lock all three pieces together.
    it "every [role=tab] anchor carries border-transparent (reserved underline space)" do
      doc.all('[role="tab"]').each do |tab|
        expect(tab[:class]).to include("border-transparent"),
          "Expected tab '#{tab.text.strip}' class to include 'border-transparent'; got: #{tab[:class]}"
      end
    end

    it "every [role=tab] anchor carries aria-selected:text-foreground (active text color)" do
      doc.all('[role="tab"]').each do |tab|
        expect(tab[:class]).to include("aria-selected:text-foreground"),
          "Expected tab '#{tab.text.strip}' class to include 'aria-selected:text-foreground'; got: #{tab[:class]}"
      end
    end
  end

  describe "active tab — when active_tab: 'mcp_logs'" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(project_id: project_id, active_tab: "mcp_logs")) }

    it "marks the MCP Logs trigger aria-selected=true" do
      tab = doc.find('[role="tab"][aria-selected="true"]')
      expect(tab.text.strip).to match(/mcp logs/i)
    end
  end
end
