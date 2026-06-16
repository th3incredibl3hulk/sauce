# frozen_string_literal: true

module Tabs
  # A single MCP server config row, wrapped in a turbo_frame so it can be
  # replaced in-place after a PATCH without refreshing the whole panel.
  # The row is a clickable link target; clicking loads the edit form into
  # the right-pane turbo-frame#mcp-server-detail.
  class McpServerRowComponent < ApplicationView
    include Tabs::TimestampHelper
    include Tabs::ServerHashAccessor
    # No outer wrapper div — the divide-y on SERVERS_LIST handles spacing.
    # ROW_LINK stretches edge-to-edge with negative margin so the hover bg
    # bleeds to the list container's edges, matching the notes tree row feel.
    ROW_LINK      = "flex items-center justify-between gap-3 -mx-3 px-3 py-3.5 hover:bg-foreground/[0.04] rounded-sm transition-colors focus:outline-none focus:ring-2 focus:ring-foreground/30 group"
    ROW_LEFT      = "flex items-center gap-2.5 min-w-0"
    SERVER_LABEL  = "text-sm font-medium text-foreground truncate"
    UPDATED_AT    = "text-[10px] uppercase tracking-[0.14em] text-foreground/35 font-mono shrink-0"
    UNCONFIGURED  = "text-[10px] uppercase tracking-[0.14em] text-foreground/25 font-mono shrink-0 italic"
    STATE_DOT     = "inline-block w-1.5 h-1.5 rounded-full shrink-0"
    STATE_ON      = "bg-emerald-500"
    STATE_OFF     = "bg-foreground/20"
    CHEVRON       = "shrink-0 text-foreground/20 group-hover:text-foreground/50 transition-colors"

    def initialize(project_id:, server:)
      @project_id = project_id
      @server     = server
    end

    def view_template
      server_id    = server_field("server_id")
      active       = server_active
      description  = server_field("description")
      updated_at   = server_field("updated_at")
      unconfigured = !active && description.to_s.strip.empty?

      turbo_frame(id: "mcp-server-#{server_id}") do
        a(
          href:       project_mcp_server_path(@project_id, server_id),
          class:      ROW_LINK,
          aria_label: "#{server_id} (#{active ? 'active' : 'inactive'})",
          data:       { turbo_frame: "mcp-server-detail" }
        ) do
          div(class: ROW_LEFT) do
            span(
              class: "#{STATE_DOT} #{active ? STATE_ON : STATE_OFF}",
              data:  { mcp_server_active: active.to_s }
            ) { plain("") }
            span(class: SERVER_LABEL) { plain(server_id.to_s) }
          end
          div(class: "flex items-center gap-3 shrink-0") do
            if updated_at
              span(class: UPDATED_AT) { plain(format_time(updated_at)) }
            elsif unconfigured
              span(class: UNCONFIGURED) { plain("not configured") }
            end
            # Chevron — guides eye toward right pane
            span(class: CHEVRON, "aria-hidden": "true") do
              raw safe('<svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="9 18 15 12 9 6"/></svg>')
            end
          end
        end
      end
    end
  end
end
