# frozen_string_literal: true

module Tabs
  # Thin frame wrapper for the MCP log detail right pane. Owns the
  # <turbo-frame id="mcp-log-detail"> shell and delegates body rendering to
  # Tabs::McpLogDetailComponent. Mirrors Tabs::SearchResultsFrameComponent.
  class McpLogDetailFrameComponent < ApplicationView
    FRAME_ID   = "mcp-log-detail"

    ALERT_WRAP = "border-l-4 border-accent bg-foreground/5 px-6 py-4 text-sm text-foreground"

    def initialize(project_id:, log:, unavailable: false)
      @project_id  = project_id
      @log         = log
      @unavailable = unavailable
    end

    def view_template
      turbo_frame(id: FRAME_ID) do
        if @unavailable
          div(role: "alert", class: ALERT_WRAP) { plain("MCP log unavailable — please try again.") }
        elsif @log
          render Tabs::McpLogDetailComponent.new(log: @log)
        end
      end
    end
  end
end
