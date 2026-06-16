# frozen_string_literal: true

module Tabs
  class SourceDocsPanelComponent < ApplicationView
    include SharedClasses

    PANEL         = "py-10"
    TREE_COL      = "overflow-y-auto pr-3 max-h-[calc(100vh-16rem)]"

    def initialize(active:, project_id:, notes:, unavailable:)
      @active      = active
      @project_id  = project_id
      @notes       = notes || []
      @unavailable = unavailable
    end

    def view_template
      section(
        role:  "tabpanel",
        data:  { tab_panel: "source_docs" },
        class: "#{PANEL}#{@active ? '' : ' hidden'}"
      ) do
        if @unavailable
          render_unavailable
        elsif @notes.empty?
          render_empty
        else
          render_tree
        end
      end
    end

    private

    def render_unavailable
      div(role: "alert", class: ALERT_WRAP) { "Source documents unavailable" }
    end

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "No source documents yet." }
        p(class: EMPTY_SUB)  { "Upload files to begin." }
      end
    end

    def render_tree
      div(class: TREE_COL) do
        render Notes::NoteTreeComponent.new(notes: @notes, project_id: @project_id)
      end
    end
  end
end
