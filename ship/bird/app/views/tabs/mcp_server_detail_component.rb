# frozen_string_literal: true

module Tabs
  # The right-pane MCP server edit form. Rendered inside the
  # turbo-frame#mcp-server-detail wrapper provided by
  # McpServerDetailFrameComponent.
  class McpServerDetailComponent < ApplicationView
    include Tabs::ServerHashAccessor
    private :server_field, :server_active

    # Detail pane header — server name as the anchor of the right pane.
    DETAIL_HEAD   = "flex items-baseline justify-between gap-4 mb-8 pb-5 border-b border-foreground/10"
    SERVER_TITLE  = "text-lg font-medium text-foreground tracking-tight"
    SERVER_SLUG   = "text-[10px] uppercase tracking-[0.18em] text-foreground/35 font-mono"
    FORM_WRAP     = "space-y-10"
    FIELD_BLOCK   = "space-y-2"
    LABEL_CLASS   = "block text-[10px] uppercase tracking-[0.18em] text-foreground/40"
    DESC_TEXTAREA = "block w-full min-h-[10rem] bg-transparent border border-foreground/20 rounded-sm px-3 py-3 text-sm text-foreground leading-relaxed placeholder:text-foreground/30 focus:outline-none focus:border-foreground/40 transition-colors font-mono resize-y"
    CHECKBOX_ROW  = "flex items-center gap-2.5"
    CHECKBOX_SELF = "h-4 w-4 accent-accent"
    CHECKBOX_LBL  = "text-sm text-foreground/75"
    # Submit button: solid at low opacity — noticeable but not dominant.
    SUBMIT_BTN    = "inline-flex items-center px-4 py-2 bg-accent text-background text-xs uppercase tracking-[0.12em] rounded-sm hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent/40 transition-colors"
    ALERT_WRAP    = "border-l-4 border-accent bg-foreground/5 px-4 py-3 text-sm text-foreground mb-2"

    def initialize(project_id:, server:, error: nil)
      @project_id = project_id
      @server     = server
      @error      = error
    end

    def view_template
      server_id   = server_field("server_id")
      active      = server_active
      description = server_field("description")

      div do
        # Header — anchors the right pane to the selected server.
        div(class: DETAIL_HEAD) do
          span(class: SERVER_TITLE) { plain(server_id.to_s) }
          span(class: SERVER_SLUG) { plain("mcp server") }
        end

        if @error
          div(role: "alert", class: ALERT_WRAP) { plain(@error.to_s) }
        end

        form(
          action: project_mcp_server_path(@project_id, server_id),
          method: :post,
          class:  FORM_WRAP
        ) do
          input(type: :hidden, name: "_method", value: "patch")
          input(type: :hidden, name: "authenticity_token", value: form_authenticity_token)

          div(class: FIELD_BLOCK) do
            label(class: LABEL_CLASS, for: "mcp_active_#{server_id}") { plain("Status") }
            div(class: CHECKBOX_ROW) do
              input(
                type:    :checkbox,
                id:      "mcp_active_#{server_id}",
                name:    "server[active]",
                value:   "1",
                checked: active ? true : nil,
                class:   CHECKBOX_SELF
              )
              label(for: "mcp_active_#{server_id}", class: CHECKBOX_LBL) { plain("Enabled") }
            end
          end

          div(class: FIELD_BLOCK) do
            label(class: LABEL_CLASS, for: "mcp_description_#{server_id}") { plain("Description") }
            textarea(
              id:          "mcp_description_#{server_id}",
              name:        "server[description]",
              placeholder: "Optional description",
              class:       DESC_TEXTAREA
            ) { plain(description.to_s) }
          end

          div(class: "mt-4") do
            button(type: :submit, class: SUBMIT_BTN) { plain("Save") }
          end
        end
      end
    end
  end
end
