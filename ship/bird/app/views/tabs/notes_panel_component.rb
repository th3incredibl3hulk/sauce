# frozen_string_literal: true

module Tabs
  # The Notes panel is the LEFT-COLUMN-only file tree. The note editor
  # (turbo-frame#note-pane) is hoisted up to ProjectShowView so the same
  # frame is shared with the Search panel; clicks on tree anchors target
  # that shared frame via data-turbo-frame="note-pane".
  class NotesPanelComponent < ApplicationView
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
        data:  { tab_panel: "notes" },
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
      div(role: "alert", class: ALERT_WRAP) { "Notes unavailable" }
    end

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "No notes yet." }
        p(class: EMPTY_SUB)  { "Upload notes to begin." }
      end
    end

    def render_tree
      div(class: TREE_COL) do
        render Notes::NoteTreeComponent.new(notes: @notes, project_id: @project_id)
      end
    end
  end
end
