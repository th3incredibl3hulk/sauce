# frozen_string_literal: true

module Tabs
  class OverlaySchemaComponent < ApplicationView
    HEADER_NAME   = "text-2xl font-bold tracking-tight text-foreground"
    HEADER_VER    = "ml-3 text-[10px] uppercase tracking-[0.1em] text-foreground/30 self-end mb-1"

    DETAIL_WRAP   = "mt-6 border-t border-foreground/10 pt-5"
    DETAIL_NAME   = "text-lg font-semibold tracking-tight text-foreground"
    DETAIL_DEF    = "mt-2 text-sm text-foreground/60 leading-relaxed"
    DETAIL_EDGES_LABEL = "mt-4 text-[10px] uppercase tracking-[0.14em] font-medium text-foreground/40 mb-2"

    def initialize(ontology:)
      @ontology = ontology || {}
    end

    def view_template
      nodes_json = Array(@ontology["entity_types"]).to_json
      edges_json = Array(@ontology["edge_types"]).to_json

      div(
        class: "py-6",
        data: {
          controller: "overlay-schema",
          overlay_schema_nodes_value: nodes_json,
          overlay_schema_edges_value: edges_json
        }
      ) do
        render_header
        render_graph_canvas
        render_detail_panel
      end
    end

    private

    def render_header
      div(class: "mb-6") do
        div(class: "flex items-baseline") do
          h2(class: HEADER_NAME) { @ontology["name"].to_s }
          if @ontology["version"].to_s.present?
            span(class: HEADER_VER) { "v#{@ontology['version']}" }
          end
        end
      end
    end

    def render_graph_canvas
      div(
        class: "relative w-full rounded border border-foreground/10 bg-foreground/[0.02] overflow-hidden",
        style: "height: 480px",
        data: { overlay_schema_target: "canvas" }
      )
    end

    def render_detail_panel
      div(
        class: "#{DETAIL_WRAP} hidden",
        data: { overlay_schema_target: "detail" }
      ) do
        div(class: "flex items-center justify-between") do
          h3(class: DETAIL_NAME, data: { overlay_schema_target: "detailName" }) { "" }
          button(
            type: "button",
            class: "text-foreground/30 hover:text-foreground/60 text-sm px-2 transition-colors",
            data: { action: "click->overlay-schema#deselect" }
          ) { "x" }
        end
        p(class: DETAIL_DEF, data: { overlay_schema_target: "detailDef" }) { "" }
        div(class: DETAIL_EDGES_LABEL) { "Connected via" }
        div(data: { overlay_schema_target: "detailEdges" }) { }
      end
    end
  end
end
