# frozen_string_literal: true

module Tabs
  class GraphDetailComponent < ApplicationView
    PALETTE = [
      { fill: "rgba(59,130,246,0.10)",  stroke: "rgba(59,130,246,0.5)" },   # blue
      { fill: "rgba(16,185,129,0.10)",  stroke: "rgba(16,185,129,0.5)" },   # emerald
      { fill: "rgba(245,158,11,0.10)",  stroke: "rgba(245,158,11,0.5)" },   # amber
      { fill: "rgba(168,85,247,0.10)",  stroke: "rgba(168,85,247,0.5)" },   # purple
      { fill: "rgba(236,72,153,0.10)",  stroke: "rgba(236,72,153,0.5)" },   # pink
      { fill: "rgba(20,184,166,0.10)",  stroke: "rgba(20,184,166,0.5)" },   # teal
      { fill: "rgba(249,115,22,0.10)",  stroke: "rgba(249,115,22,0.5)" },   # orange
      { fill: "rgba(99,102,241,0.10)",  stroke: "rgba(99,102,241,0.5)" },   # indigo
      { fill: "rgba(234,179,8,0.10)",   stroke: "rgba(234,179,8,0.5)" },    # yellow
      { fill: "rgba(239,68,68,0.10)",   stroke: "rgba(239,68,68,0.5)" }     # red
    ].freeze

    SOURCE_COLOR = { fill: "rgba(120,120,120,0.08)", stroke: "rgba(120,120,120,0.4)" }.freeze

    def initialize(notes:, edges: [])
      @notes = notes || []
      @edges = edges || []
    end

    def view_template
      return render_empty if @notes.empty?

      div(
        class: "w-full h-full min-h-[600px]",
        data: { controller: "force-graph" }
      ) do
        script(type: "application/json", data: { force_graph_target: "store" }) do
          raw graph_data_json.html_safe
        end
        raw '<svg xmlns="http://www.w3.org/2000/svg" class="w-full" style="min-height:600px" data-force-graph-target="canvas"></svg>'.html_safe
      end
    end

    private

    def render_empty
      div(class: "py-24 text-center") do
        p(class: "text-5xl font-light text-foreground/20") { plain("~") }
        p(class: "mt-4 text-sm text-foreground/40") { plain("No graph data yet.") }
      end
    end

    def graph_data_json
      nodes = []
      edges = []
      node_ids = Set.new

      @notes.each do |n|
        nid = n["id"]
        next if node_ids.include?(nid)
        node_ids << nid

        entity_type = n.dig("frontmatter", "entityType").to_s
        color = palette_for(entity_type)
        label = truncate_label(n["title"].to_s.presence || "Untitled")
        sublabel = entity_type.presence

        node = {
          id: nid, label: label,
          radius: 22,
          color: color[:fill], stroke: color[:stroke],
          fontSize: "10"
        }
        node[:sublabel] = sublabel if sublabel
        nodes << node
      end

      # Real edges from Brain's edges table
      @edges.each do |e|
        from_id = e["from_note"].to_s
        to_id   = e["to_note"].to_s
        next unless node_ids.include?(from_id) && node_ids.include?(to_id)
        rel = e["rel_type"].to_s.sub(/\Ace:/, "")
        edges << { from: from_id, to: to_id, label: rel }
      end

      { nodes: nodes, edges: edges }.to_json
    end

    def palette_for(entity_type)
      return PALETTE[0] if entity_type.blank?
      PALETTE[entity_type.bytes.sum % PALETTE.size]
    end

    def truncate_label(text)
      text.length > 20 ? "#{text[0, 18]}…" : text
    end
  end
end
