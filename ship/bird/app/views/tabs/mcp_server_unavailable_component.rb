# frozen_string_literal: true

module Tabs
  # Right-pane content rendered when the requested MCP server is unavailable
  # (deleted upstream, or an unknown id was used in the URL). Crucially, this
  # component renders NO form so it cannot trap the user in a 422-loop where
  # the form action keeps PATCHing the same bad id.
  #
  # Mirrors McpServerDetailFrameComponent's frame id so the turbo-stream
  # replace keeps the turbo-frame wrapper intact for subsequent navigation.
  class McpServerUnavailableComponent < ApplicationView
    FRAME_ID    = "mcp-server-detail"
    WRAP_CLASS  = "p-6"
    ALERT_CLASS = "border-l-4 border-accent bg-foreground/5 px-4 py-3 text-sm text-foreground"

    def initialize(message:)
      @message = message
    end

    def view_template
      turbo_frame(id: FRAME_ID) do
        div(class: WRAP_CLASS) do
          div(role: "alert", class: ALERT_CLASS) { plain(@message.to_s) }
        end
      end
    end
  end
end
