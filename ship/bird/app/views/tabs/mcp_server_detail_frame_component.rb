# frozen_string_literal: true

module Tabs
  # Thin turbo-frame wrapper around McpServerDetailComponent. Mirrors the
  # SearchResultsFrameComponent precedent: the frame owns the turbo-frame id
  # and delegates body rendering to the inner component.
  class McpServerDetailFrameComponent < ApplicationView
    FRAME_ID = "mcp-server-detail"

    def initialize(project_id:, server:, error: nil)
      @project_id = project_id
      @server     = server
      @error      = error
    end

    def view_template
      turbo_frame(id: FRAME_ID) do
        render Tabs::McpServerDetailComponent.new(
          project_id: @project_id,
          server:     @server,
          error:      @error
        )
      end
    end
  end
end
