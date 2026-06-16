# frozen_string_literal: true

module Notes
  class NotePaneComponent < ApplicationView
    FRAME_WRAP    = "block pt-4"
    EMPTY_WRAP    = "h-full flex flex-col items-center justify-center text-center py-16"
    EMPTY_HEAD    = "text-sm font-medium text-foreground/30"
    EMPTY_SUB     = "mt-1.5 text-xs text-foreground/25"
    ALERT_WRAP    = "border-l-4 border-accent bg-foreground/5 px-6 py-4 text-sm text-foreground"
    UNAVAILABLE_MSG = "Editor unavailable — Brain is currently down. Try again later."

    FORM_WRAP        = "space-y-8"
    # Frontmatter: lighter border + collapsed-by-default visual; fields always in DOM.
    FRONTMATTER_WRAP = "border border-foreground/8 rounded-sm px-4 py-3 space-y-4"
    # Summary line: slightly heavier weight so it reads as a label, not a caption.
    # The "▾ expand" hint gives first-time users a click affordance.
    FRONTMATTER_SUMMARY = "flex items-center justify-between gap-3 text-sm text-foreground/70 cursor-pointer select-none hover:text-foreground/90 transition-colors"
    # 2-column grid, hidden by default — disclosure pattern: summary always
    # visible; click toggles fields below it.
    FIELD_GRID       = "grid gap-y-4 hidden"
    CHEVRON_CLASS    = "text-foreground/30 text-[10px] tracking-widest inline-block transition-transform duration-150"
    LABEL_CLASS      = "block text-[10px] uppercase tracking-[0.14em] text-foreground/45 mb-1"
    INPUT_CLASS      = "w-full bg-transparent border-b border-foreground/15 py-1.5 text-sm text-foreground focus:outline-none focus:border-foreground/50 transition-colors placeholder:text-foreground/25"
    # Body region: remove the box border — the pane already provides context.
    # min-h keeps short notes from feeling broken; overflow-y-auto handles long ones.
    BODY_WRAP        = "min-h-[8rem] relative"
    # Preview: subtle hover tint + a bottom rule to hint the click boundary.
    PREVIEW_CLASS    = "markdown-preview text-foreground cursor-text rounded-sm px-1 -mx-1 hover:bg-foreground/[0.025] transition-colors"
    # Edit mode: wrap gets a visible border so the mode-switch is legible.
    EDITOR_CLASS     = "hidden"
    TEXTAREA_CLASS   = "block w-full min-h-[32rem] bg-transparent border border-foreground/20 rounded-sm px-3 py-3 text-sm text-foreground leading-relaxed focus:outline-none focus:border-foreground/40 transition-colors font-mono resize-y"
    ERROR_CLASS      = "border-l-4 border-accent bg-foreground/5 px-4 py-2 text-sm text-foreground"
    LEGEND_WRAP      = "flex flex-wrap gap-x-4 gap-y-1.5 py-2 border-b border-foreground/8 mb-4"
    PALETTE = [
      { bg: "oklch(0.90 0.08 230 / 0.25)", bg_hover: "oklch(0.90 0.08 230 / 0.40)", line: "oklch(0.65 0.15 230)", dot: "oklch(0.70 0.12 230)" },
      { bg: "oklch(0.92 0.10 85 / 0.25)",  bg_hover: "oklch(0.92 0.10 85 / 0.40)",  line: "oklch(0.75 0.15 85)",  dot: "oklch(0.78 0.12 85)" },
      { bg: "oklch(0.90 0.10 300 / 0.25)", bg_hover: "oklch(0.90 0.10 300 / 0.40)", line: "oklch(0.65 0.15 300)", dot: "oklch(0.70 0.12 300)" },
      { bg: "oklch(0.92 0.10 160 / 0.25)", bg_hover: "oklch(0.92 0.10 160 / 0.40)", line: "oklch(0.60 0.15 160)", dot: "oklch(0.65 0.12 160)" },
      { bg: "oklch(0.92 0.10 20 / 0.25)",  bg_hover: "oklch(0.92 0.10 20 / 0.40)",  line: "oklch(0.65 0.15 20)",  dot: "oklch(0.70 0.12 20)" },
      { bg: "oklch(0.92 0.08 195 / 0.25)", bg_hover: "oklch(0.92 0.08 195 / 0.40)", line: "oklch(0.60 0.12 195)", dot: "oklch(0.65 0.10 195)" },
      { bg: "oklch(0.92 0.12 55 / 0.25)",  bg_hover: "oklch(0.92 0.12 55 / 0.40)",  line: "oklch(0.70 0.15 55)",  dot: "oklch(0.75 0.12 55)" },
      { bg: "oklch(0.90 0.08 130 / 0.25)", bg_hover: "oklch(0.90 0.08 130 / 0.40)", line: "oklch(0.55 0.12 130)", dot: "oklch(0.60 0.10 130)" },
      { bg: "oklch(0.90 0.10 350 / 0.25)", bg_hover: "oklch(0.90 0.10 350 / 0.40)", line: "oklch(0.65 0.12 350)", dot: "oklch(0.70 0.10 350)" },
      { bg: "oklch(0.90 0.06 260 / 0.25)", bg_hover: "oklch(0.90 0.06 260 / 0.40)", line: "oklch(0.55 0.08 260)", dot: "oklch(0.60 0.06 260)" }
    ].freeze

    RELATIONS_WRAP  = "mt-6 border-t border-foreground/8 pt-5"
    RELATIONS_HEAD  = "text-[10px] uppercase tracking-[0.18em] text-foreground/45 mb-4"
    RELATION_ITEM   = "flex items-center gap-3 px-3.5 py-2.5 rounded border border-foreground/8 bg-foreground/[0.02] mb-2 group hover:border-foreground/15 transition-colors"
    RELATION_TYPE   = "text-[10px] uppercase tracking-[0.10em] text-foreground/30 bg-foreground/[0.05] px-2 py-0.5 rounded-sm shrink-0 font-medium"
    RELATION_ARROW  = "text-foreground/20 text-xs shrink-0"
    RELATION_LINK   = "text-sm text-foreground/75 group-hover:text-foreground transition-colors truncate"

    def initialize(note: nil, unavailable: false, error_message: nil, overlays: [], edges: [], all_notes: [])
      @note          = note
      @unavailable   = unavailable
      @error_message = error_message
      @overlays      = overlays
      @edges         = edges
      @all_notes     = all_notes
    end

    def view_template
      turbo_frame(id: "note-pane", class: FRAME_WRAP) do
        if @unavailable
          render_unavailable
        elsif @note
          render_editor
        else
          render_empty
        end
      end
    end

    private

    def render_empty
      div(class: EMPTY_WRAP) do
        p(class: EMPTY_HEAD) { "Select a note." }
        p(class: EMPTY_SUB)  { "Pick from the tree on the left." }
      end
    end

    def render_unavailable
      div(role: "alert", class: ALERT_WRAP) { UNAVAILABLE_MSG }
    end

    ENTITY_TYPE_BADGE = "inline-flex items-center px-2 py-0.5 rounded text-[10px] uppercase " \
                        "tracking-[0.12em] bg-foreground/[0.06] text-foreground/50 font-medium"

    def render_editor
      title       = @note["title"].to_s
      type        = @note["type"].to_s
      body        = @note["body"].to_s
      aliases     = Array(@note["aliases"]).join(", ")
      fm          = @note["frontmatter"].is_a?(Hash) ? @note["frontmatter"] : {}
      @entity_type = fm["entityType"].to_s.presence
      tags_array  = Array(fm["tags"])
      tags        = tags_array.join(", ")

      form(
        action: "/notes/#{@note["id"]}",
        method: "post",
        class:  FORM_WRAP,
        data:   { turbo_frame: "note-pane" }
      ) do
        input(type: "hidden", name: "_method", value: "patch")
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
        input(type: "hidden", name: "project_id", value: @note["project_id"].to_s)
        vsn = @note["version"]
        input(type: "hidden", name: "note[version]", value: vsn.to_s) if vsn.is_a?(Integer) && vsn > 0

        if @error_message
          div(role: "alert", class: ERROR_CLASS) { @error_message.to_s }
        end

        render_frontmatter(title: title, type: type, aliases: aliases, tags: tags, tag_count: tags_array.size)
        render_body_region(body: body)
        render_relations
      end
    end

    def render_frontmatter(title:, type:, aliases:, tags:, tag_count:)
      div(
        class: FRONTMATTER_WRAP,
        data: { controller: "frontmatter", action: "input->frontmatter#mark" }
      ) do
        div(
          class: FRONTMATTER_SUMMARY,
          role:  "button",
          tabindex: 0,
          aria_expanded: "false",
          data: { frontmatter_target: "summary", action: "click->frontmatter#toggle" }
        ) do
          span(class: "flex items-center gap-2 min-w-0") do
            span(class: "font-medium text-foreground truncate") { title }
            span(class: ENTITY_TYPE_BADGE) { @entity_type } if @entity_type
          end
          span(class: "flex items-center gap-2 shrink-0") do
            if aliases.present?
              span(class: "text-xs text-foreground/35 truncate max-w-[12rem] hidden sm:inline") { aliases }
            end
            span(class: CHEVRON_CLASS, data: { frontmatter_target: "chevron" }) { "▾" }
          end
        end

        div(class: FIELD_GRID, data: { frontmatter_target: "fields" }) do
          field("Title",   "note[title]",              title)
          field("Type",    "note[type]",               type)
          field("Aliases", "note[aliases]",            aliases)
          field("Tags",    "note[frontmatter][tags]",  tags)
        end
      end
    end

    def overlay_term_index
      @overlay_term_index ||= begin
        index = {}
        @overlays.each do |o|
          terms = [ o["title"], *Array(o["aliases"]) ].compact.map(&:strip).reject(&:empty?)
          terms.each { |t| index[t.downcase] ||= o }
        end
        index
      end
    end

    def domain_color_index
      @domain_color_index ||= {}
    end

    def palette_for(domain)
      domain_color_index[domain] ||= PALETTE[domain_color_index.size % PALETTE.size]
    end

    def active_domains
      @active_domains ||= []
    end

    def concept_neighbor_index
      @concept_neighbor_index ||= begin
        all = @overlays
        return {} if all.size < 2

        term_to_ids = {}
        all.each do |o|
          terms = [ o["title"], *Array(o["aliases"]) ].compact.map { |t| t.strip.downcase }.reject(&:empty?)
          terms.each { |t| (term_to_ids[t] ||= []) << o["id"] }
        end

        sorted_terms = term_to_ids.keys.sort_by { |t| -t.length }
        pattern = Regexp.new("\\b(#{sorted_terms.map { |t| Regexp.escape(t) }.join("|")})\\b", Regexp::IGNORECASE)

        by_id = all.each_with_object({}) { |o, h| h[o["id"]] = o }
        neighbors = Hash.new { |h, k| h[k] = [] }

        all.each do |o|
          body_down = o["body"].to_s.downcase
          seen = Set.new
          body_down.scan(pattern) do |match_arr|
            owner_ids = term_to_ids[match_arr[0].downcase] || []
            owner_ids.each do |oid|
              next if oid == o["id"] || seen.include?(oid)
              break if neighbors[o["id"]].size >= 5
              seen.add(oid)
              neighbors[o["id"]] << by_id[oid]
            end
          end
        end

        neighbors
      end
    end

    def concept_data_json
      used_ids = @used_concept_ids || []
      data = {}
      @overlays.each do |o|
        next unless used_ids.include?(o["id"])
        domain = o.dig("frontmatter", "domain").to_s
        entity_type = o.dig("frontmatter", "entityType").to_s
        nbrs = (concept_neighbor_index[o["id"]] || []).map do |n|
          nd = n.dig("frontmatter", "domain").to_s
          net = n.dig("frontmatter", "entityType").to_s
          { id: n["id"], title: n["title"], type: nd.empty? ? nil : nd, entityType: net.empty? ? nil : net }.compact
        end
        note_links = source_notes_for(o)
        data[o["id"]] = {
          title: o["title"],
          domain: domain.empty? ? nil : domain,
          entityType: entity_type.empty? ? nil : entity_type,
          body: o["body"].to_s,
          neighbors: nbrs,
          note_links: note_links
        }.compact
      end
      data.to_json
    end

    def source_notes_for(concept)
      terms = [ concept["title"], *Array(concept["aliases"]) ].compact.map { |t| t.strip.downcase }.reject(&:empty?)
      return [] if terms.empty?
      @source_notes_cache ||= begin
        all_notes = @overlays.select { |n| n["type"] != Ontology::CONCEPT_NOTE }
        all_notes = [ @note ].compact if all_notes.empty?
        all_notes
      end
      @source_notes_cache.filter_map do |n|
        next if n["id"] == @note&.dig("id")
        body_down = n["body"].to_s.downcase
        next unless terms.any? { |t| body_down.include?(t) }
        { id: n["id"], title: n["title"], type: n["type"] }
      end.first(5)
    end

    def apply_overlay_highlights(html)
      index = overlay_term_index
      return html if index.empty?

      @used_concept_ids = []
      sorted = index.keys.sort_by { |t| -t.length }
      pattern = Regexp.new("\\b(#{sorted.map { |t| Regexp.escape(t) }.join("|")})\\b", Regexp::IGNORECASE)

      doc = Nokogiri::HTML::DocumentFragment.parse(html)

      doc.traverse do |node|
        next unless node.text?
        next if node.parent&.name&.match?(/\A(code|pre|a|mark|span)\z/i)

        text = node.content
        matches = []
        text.scan(pattern) { matches << Regexp.last_match }
        next if matches.empty?

        frag = Nokogiri::HTML::DocumentFragment.new(doc.document)
        last_end = 0

        matches.each do |m|
          frag.add_child(Nokogiri::XML::Text.new(text[last_end...m.begin(0)], doc.document)) if m.begin(0) > last_end

          concept = index[m[0].downcase]
          unless concept
            frag.add_child(Nokogiri::XML::Text.new(m[0], doc.document))
            last_end = m.end(0)
            next
          end

          domain = concept.dig("frontmatter", "domain").to_s
          domain = "other" if domain.empty?
          colors = palette_for(domain)
          active_domains << domain unless active_domains.include?(domain)
          @used_concept_ids << concept["id"] unless @used_concept_ids.include?(concept["id"])

          span = Nokogiri::XML::Node.new("span", doc.document)
          span["class"]                = "concept-highlight"
          span["style"]                = "background:#{colors[:bg]};text-decoration-color:#{colors[:line]}"
          span["typeof"]               = Ontology::CONCEPT_NOTE
          span["resource"]             = "urn:ce:note:#{concept["id"]}"
          span["property"]             = Ontology::REL_EXTRACTED_FROM
          span["data-domain"]          = domain
          span["data-note-id"]         = concept["id"].to_s
          span.content = m[0]
          frag.add_child(span)

          last_end = m.end(0)
        end

        frag.add_child(Nokogiri::XML::Text.new(text[last_end..], doc.document)) if last_end < text.length
        node.replace(frag)
      end

      doc.to_html.html_safe
    end

    def field(label_text, name, value)
      div do
        label(class: LABEL_CLASS) { label_text }
        input(type: "text", name: name, value: value, class: INPUT_CLASS)
      end
    end

    def render_legend
      return if active_domains.empty?

      div(class: LEGEND_WRAP) do
        active_domains.each do |domain|
          colors = palette_for(domain)
          span(class: "concept-legend-chip") do
            span(class: "concept-legend-dot", style: "background:#{colors[:dot]}")
            plain domain.tr("-", " ")
          end
        end
      end
    end

    def render_body_region(body:)
      preview_html = MarkdownRenderer.render(body)
      has_overlays = @overlays.any?
      preview_html = apply_overlay_highlights(preview_html) if has_overlays

      # When the controller is rerendering after a save error, default the
      # body region into editor mode so the user can immediately fix and
      # resubmit without an extra click. Toggle the `hidden` utility between
      # the preview and editor wrappers based on @error_message presence.
      preview_class = "#{PREVIEW_CLASS} min-h-[4rem]"
      editor_class  = EDITOR_CLASS
      if @error_message
        preview_class = "#{preview_class} hidden"
        editor_class  = ""
      end

      controllers = "note-body"
      controllers += " concept-popup" if has_overlays

      note_id = @note["id"].to_s

      div(
        class: BODY_WRAP,
        data: {
          controller:      controllers,
          markdown_source: body,
          action:          "focusout->note-body#maybeSave"
        }
      ) do
        render_legend

        if has_overlays
          escaped_json = ERB::Util.json_escape(concept_data_json)
          script(type: "application/json", data: { concept_popup_target: "store" }) do
            raw escaped_json.respond_to?(:html_safe) ? escaped_json.html_safe : escaped_json
          end
        end

        preview_attrs = {
          class: preview_class,
          data: {
            note_body_target:      "preview",
            action:                "click->note-body#startEdit"
          }
        }
        if has_overlays
          preview_attrs[:prefix] = "#{Ontology::PREFIX} https://schema.collibra.com/ce/v1#"
          preview_attrs[:typeof] = Ontology::PAGE
          preview_attrs[:resource] = "urn:ce:note:#{note_id}"
        end
        div(**preview_attrs) { raw preview_html }

        if has_overlays
          div(class: "concept-detail hidden", data: { concept_popup_target: "detail" })
        end

        div(
          class: editor_class,
          data:  { note_body_target: "editor" }
        ) do
          p(class: "text-[10px] uppercase tracking-[0.14em] text-foreground/40 mb-2") { "Editing — click outside to save" }
          textarea(
            name:      "note[body]",
            rows:      20,
            maxlength: 200_000,
            class:     TEXTAREA_CLASS,
            data:      { note_body_target: "textarea" }
          ) { plain body }
        end
      end
    end

    def render_relations
      note_id = @note&.dig("id")
      return if note_id.nil? || @edges.empty?

      note_edges = @edges
        .select { |e| e["from_note"] == note_id || e["to_note"] == note_id }
        .uniq { |e| [ e["from_note"] == note_id ? e["to_note"] : e["from_note"], e["rel_type"] ] }
      return if note_edges.empty?

      notes_by_id = (@all_notes + @overlays).each_with_object({}) { |n, h| h[n["id"]] = n }

      div(class: RELATIONS_WRAP) do
        p(class: RELATIONS_HEAD) { "Relations" }
        note_edges.each do |edge|
          outbound = edge["from_note"] == note_id
          other_id = outbound ? edge["to_note"] : edge["from_note"]
          other = notes_by_id[other_id]
          other_title = other ? other["title"].to_s : other_id.to_s
          rel = edge["rel_type"].to_s.delete_prefix(Ontology::PREFIX)

          other_entity_type = other&.dig("frontmatter", "entityType").to_s.presence


          a(
            href: note_path(other_id),
            class: RELATION_ITEM,
            data: { turbo_frame: "note-pane" }
          ) do
            span(class: RELATION_TYPE) { humanize_rel(rel) }
            span(class: RELATION_ARROW) { "→" }
            span(class: "flex items-center gap-2 min-w-0") do
              span(class: RELATION_LINK) { other_title }
              span(class: ENTITY_TYPE_BADGE) { other_entity_type } if other_entity_type
            end
          end
        end
      end
    end

    def humanize_rel(rel)
      rel.gsub(/([a-z])([A-Z])/, '\1 \2').gsub(/[-_]/, " ").downcase
    end
  end
end
