# frozen_string_literal: true

module Tabs
  # The inner content of the mcp-logs turbo_frame. Rendered by
  # Projects::McpLogsController#index to populate the lazy frame in
  # McpLogsPanelComponent.
  class McpLogsFrameComponent < ApplicationView
    include Tabs::TimestampHelper
    include SharedClasses
    FRAME_ID    = McpLogsPanelComponent::FRAME_ID

    TABLE_WRAP  = "overflow-x-auto"
    TABLE       = "w-full text-xs text-left"
    TH          = "text-[10px] uppercase tracking-[0.16em] text-foreground/40 pb-3 pr-4 font-normal"
    # Row: hover bg on the whole tr so the entire row is a clear click target.
    TR_ROW      = "hover:bg-foreground/[0.03] transition-colors"
    TD          = "py-3 pr-4 text-foreground/60 align-top"
    # Tool column: most important — wider min-width, slightly larger mono text.
    TD_TOOL     = "py-3 pr-4 align-top min-w-[10rem]"
    TOOL_LINK   = "font-mono text-[11px] text-foreground hover:text-accent transition-colors focus:outline-none focus:text-accent"
    # Server and Duration are secondary — narrower.
    TH_NARROW   = "text-[10px] uppercase tracking-[0.16em] text-foreground/40 pb-3 pr-4 font-normal w-24"
    TD_NARROW   = "py-3 pr-4 text-foreground/60 align-top w-24"
    BADGE_ERROR = "inline-block px-1.5 py-0.5 rounded-sm text-[10px] bg-accent/12 text-accent font-medium tracking-wide"
    BADGE_OK    = "inline-block px-1.5 py-0.5 rounded-sm text-[10px] bg-foreground/6 text-foreground/40 tracking-wide"
    # Dividers on tbody rows — matches notes tree row pattern.
    TBODY       = "divide-y divide-foreground/8"

    def initialize(project_id:, logs:, unavailable:)
      @project_id  = project_id
      @logs        = Array(logs)
      @unavailable = unavailable
    end

    def view_template
      turbo_frame(id: FRAME_ID) do
        if @unavailable
          div(role: "alert", class: ALERT_WRAP) { "MCP logs unavailable — please try again." }
        elsif @logs.empty?
          render_empty
        else
          render_table
        end
      end
    end

    private

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "No calls yet." }
        p(class: EMPTY_SUB)  { "MCP tool calls will appear here." }
      end
    end

    def render_table
      today = Time.now.utc.to_date
      div(class: TABLE_WRAP) do
        table(class: TABLE) do
          thead do
            tr do
              th(class: TH)        { "Tool" }
              th(class: TH_NARROW) { "Server" }
              th(class: TH_NARROW) { "Status" }
              th(class: TH_NARROW) { "Duration" }
              th(class: TH)        { "Time" }
            end
          end
          tbody(class: TBODY) do
            @logs.each { |log| render_row(log, today: today) }
          end
        end
      end
    end

    def render_row(log, today:)
      tr(class: TR_ROW) do
        td(class: TD_TOOL) do
          a(
            href:  project_mcp_log_path(@project_id, log["id"]),
            class: TOOL_LINK,
            data:  { turbo_frame: "mcp-log-detail" }
          ) { plain(log["tool_name"].to_s) }
        end
        td(class: TD_NARROW) { plain(log["server_id"].to_s) }
        td(class: TD_NARROW) do
          if log["has_error"]
            span(class: BADGE_ERROR) { "Error" }
          else
            span(class: BADGE_OK) { "OK" }
          end
        end
        td(class: TD_NARROW) do
          ms = log["duration_ms"]
          plain(ms ? "#{ms}ms" : "—")
        end
        td(class: TD) { plain(format_time(log["created_at"], today: today)) }
      end
    end
  end
end
