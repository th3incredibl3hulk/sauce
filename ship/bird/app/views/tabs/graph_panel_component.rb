# frozen_string_literal: true

module Tabs
  class GraphPanelComponent < ApplicationView
    PANEL      = "py-10 overflow-y-auto max-h-[calc(100vh-16rem)]"
    SECTION    = "mb-6"
    HEADING    = "text-[10px] uppercase tracking-[0.14em] text-foreground/45 mb-3"
    ITEM_ROW   = "flex items-center justify-between py-1.5 px-3 rounded-sm hover:bg-foreground/[0.04] transition-colors"
    ITEM_NAME  = "text-sm text-foreground truncate"
    ITEM_META  = "text-xs text-foreground/40 tabular-nums shrink-0 ml-2"
    EMPTY_WRAP = "text-center py-24"
    EMPTY_HEAD = "text-5xl font-light text-foreground/40"
    EMPTY_SUB  = "mt-4 text-sm text-foreground/60"

    def initialize(active:, notes:, edges: [])
      @active = active
      @notes  = notes || []
      @edges  = edges || []
    end

    def view_template
      section(
        role:  "tabpanel",
        data:  { tab_panel: "graph" },
        class: "#{PANEL}#{@active ? '' : ' hidden'}"
      ) do
        if @notes.empty?
          render_empty
        else
          render_entity_types
          render_edges
          render_notes
        end
      end
    end

    private

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "No graph data." }
        p(class: EMPTY_SUB)  { "Upload documents and run distill to populate." }
      end
    end

    def render_entity_types
      return if entity_type_counts.empty?

      div(class: SECTION) do
        p(class: HEADING) { "Entity types · #{entity_type_counts.size}" }
        entity_type_counts.each do |type_name, count|
          div(class: ITEM_ROW) do
            span(class: ITEM_NAME) { type_name }
            span(class: ITEM_META) { count.to_s }
          end
        end
      end
    end

    def render_edges
      return if edge_counts.empty?

      div(class: SECTION) do
        p(class: HEADING) { "Edges · #{edge_counts.sum { |_, c| c }}" }
        edge_counts.each do |label, count|
          div(class: ITEM_ROW) do
            span(class: ITEM_NAME) { label }
            span(class: ITEM_META) { count.to_s }
          end
        end
      end
    end

    def render_notes
      div(class: SECTION) do
        p(class: HEADING) { "Notes · #{@notes.size}" }
        @notes.sort_by { |n| n["title"].to_s.downcase }.each do |note|
          entity_type = note.dig("frontmatter", "entityType").to_s
          div(class: ITEM_ROW) do
            span(class: ITEM_NAME) { note["title"].to_s }
            span(class: ITEM_META) { entity_type } if entity_type.present?
          end
        end
      end
    end

    def entity_type_counts
      @entity_type_counts ||= @notes
        .filter_map { |n| n.dig("frontmatter", "entityType").to_s.presence }
        .tally
        .sort_by { |_, c| -c }
    end

    def edge_counts
      @edge_counts ||= @edges
        .filter_map { |e| e["rel_type"].to_s.sub(/\Ace:/, "").presence }
        .tally
        .sort_by { |_, c| -c }
    end
  end
end
