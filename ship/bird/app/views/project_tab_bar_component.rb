# frozen_string_literal: true

class ProjectTabBarComponent < ApplicationView
  TABS = [
    { name: "source_docs", label: "Documents" },
    { name: "overlays",    label: "Ontologies" },
    { name: "notes",       label: "Notes" },
    { name: "search",      label: "Search" },
    { name: "mcp",         label: "MCP" },
    { name: "mcp_logs",    label: "MCP Logs" }
  ].freeze

  TABLIST  = "flex gap-8 border-b border-foreground/15"
  TAB_BASE = "inline-flex items-center px-1 py-3 text-sm tracking-wide -mb-px transition-colors " \
             "border-b-2 border-transparent text-muted hover:text-foreground " \
             "aria-selected:border-accent aria-selected:text-foreground"

  def initialize(project_id:, active_tab:)
    @project_id = project_id
    @active_tab = active_tab
  end

  def view_template
    nav(role: "tablist", class: TABLIST) do
      TABS.each { |tab| render_tab(tab) }
    end
  end

  private

  def render_tab(tab)
    active = tab[:name] == @active_tab
    a(
      role:           "tab",
      href:           project_path(@project_id, tab: tab[:name]),
      "aria-selected": active ? "true" : "false",
      data:           { tab: tab[:name], action: "click->tabs#select", tabs_target: "tab" },
      class:          TAB_BASE
    ) { tab[:label] }
  end
end
