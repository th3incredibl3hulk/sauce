# frozen_string_literal: true

module Tabs
  class McpPanelComponent < ApplicationView
    include SharedClasses

    PANEL         = "py-10"
    SECTION_HEAD  = "text-[10px] uppercase tracking-[0.18em] text-foreground/40 mb-4"
    SERVERS_LIST  = "divide-y divide-foreground/8 max-h-[calc(100vh-18rem)] overflow-y-auto pr-3"

    def initialize(active:, project_id:, servers:, unavailable:)
      @active      = active
      @project_id  = project_id
      @servers     = Array(servers)
      @unavailable = unavailable
    end

    def view_template
      section(
        role:  "tabpanel",
        data:  { tab_panel: "mcp" },
        class: "#{PANEL}#{@active ? '' : ' hidden'}"
      ) do
        if @unavailable
          div(role: "alert", class: ALERT_WRAP) { "MCP config unavailable — please try again." }
        elsif @servers.empty?
          render_empty
        else
          p(class: SECTION_HEAD) { plain("MCP Servers") }
          div(class: SERVERS_LIST) do
            @servers.each { |server| render McpServerRowComponent.new(project_id: @project_id, server: server) }
          end
        end
      end
    end

    private

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "No servers." }
        p(class: EMPTY_SUB)  { "Add MCP servers to connect tools." }
      end
    end
  end
end
