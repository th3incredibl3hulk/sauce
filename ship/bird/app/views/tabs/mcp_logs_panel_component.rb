# frozen_string_literal: true

module Tabs
  class McpLogsPanelComponent < ApplicationView
    PANEL      = "py-10"
    SCROLL_COL = "max-h-[calc(100vh-16rem)] overflow-y-auto pr-3"
    FRAME_ID   = "mcp-logs"

    def initialize(active:, project_id:)
      @active     = active
      @project_id = project_id
    end

    def view_template
      section(
        role:  "tabpanel",
        data:  { tab_panel: "mcp_logs" },
        class: "#{PANEL}#{@active ? '' : ' hidden'}"
      ) do
        div(class: SCROLL_COL) do
          turbo_frame(id: FRAME_ID, src: project_mcp_logs_path(@project_id), loading: :lazy) do
            # Placeholder rendered before the frame loads — matches empty-state typography.
            p(class: "text-sm text-foreground/40 animate-pulse") { "Loading…" }
          end
        end
      end
    end
  end
end
