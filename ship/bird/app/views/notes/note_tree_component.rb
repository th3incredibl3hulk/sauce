# frozen_string_literal: true

module Notes
  class NoteTreeComponent < ApplicationView
    ROW           = "group flex items-center gap-2 py-1.5 hover:bg-foreground/5 rounded"
    ANCHOR        = "flex-1 min-w-0 flex items-center gap-1.5 text-sm text-foreground hover:text-foreground"
    BADGE         = "ml-1.5 shrink-0 inline-block px-1.5 py-0.5 text-[10px] uppercase tracking-[0.1em] border border-foreground/15 text-foreground/50 rounded"
    # Pentagram visual contract: muted-by-default, revealed on row hover.
    # System specs that need to interact must use visible: :all (the row is
    # in the DOM, just not visible) or hover the row first.
    DELETE_BTN    = "opacity-0 group-hover:opacity-100 hover:text-accent text-foreground/30 p-1 rounded transition-opacity shrink-0"
    FOLDER_ROW    = "flex items-center gap-2 py-1.5 cursor-pointer text-[10px] uppercase tracking-[0.14em] font-medium text-foreground/50 select-none"
    FOLDER_CHEV   = "inline-block w-3 text-foreground/30 transition-transform duration-150"
    CHILD_WRAP    = ""

    # Depth → Tailwind padding-left class. Caps at depth 6 so unbounded
    # nesting still renders without inline styles. Anything deeper than 6
    # collapses to the same indentation as level 6.
    DEPTH_CLASSES = {
      0 => "pl-0",
      1 => "pl-4",
      2 => "pl-8",
      3 => "pl-12",
      4 => "pl-16",
      5 => "pl-20",
      6 => "pl-24"
    }.freeze
    MAX_DEPTH = 6
    private_constant :DEPTH_CLASSES, :MAX_DEPTH

    def initialize(notes:, project_id: nil)
      @notes      = notes || []
      @project_id = project_id
    end

    MOVE_BTN      = "opacity-0 group-hover:opacity-100 hover:text-accent text-foreground/30 p-1 rounded transition-opacity shrink-0 relative"
    MOVE_MENU     = "absolute right-0 top-full mt-1 z-50 bg-background border border-foreground/10 rounded shadow-lg py-1 min-w-[140px] max-h-[200px] overflow-y-auto"
    MOVE_ITEM     = "block w-full text-left px-3 py-1.5 text-xs text-foreground hover:bg-foreground/5 cursor-pointer truncate"
    MOVE_ITEM_ACT = "block w-full text-left px-3 py-1.5 text-xs text-foreground/30 cursor-default truncate"

    DOMAIN_ROW    = "flex items-center gap-2 py-1.5 cursor-pointer text-[10px] uppercase tracking-[0.14em] font-medium text-foreground/50 select-none"
    DOMAIN_CHEV   = "inline-block w-3 text-foreground/30 transition-transform duration-150 -rotate-90"
    DOMAIN_COUNT  = "text-foreground/25 tabular-nums"
    SUB_DOMAIN_WRAP = "pl-4"
    TOGGLE_BAR    = "flex items-center gap-0 mb-3"
    TOGGLE_BTN    = "text-[10px] uppercase tracking-[0.12em] text-foreground/30 hover:text-foreground/60 cursor-pointer transition-colors select-none px-2"
    TOGGLE_SEP    = "text-[10px] text-foreground/15 select-none"

    MIN_PREFIX_GROUP = 3

    def view_template
      grouped = group_by_domain(@notes)
      has_domains = grouped[:domains].any?
      prefix_result = has_domains ? group_domains_by_prefix(grouped[:domains]) : { items: [] }

      div(class: "space-y-0", data: has_domains ? { controller: "note-tree" } : {}) do
        if has_domains
          div(class: TOGGLE_BAR) do
            button(type: "button", class: TOGGLE_BTN, data: { action: "click->note-tree#expandAll" }) { "Expand all" }
            span(class: TOGGLE_SEP, "aria-hidden": "true") { "|" }
            button(type: "button", class: TOGGLE_BTN, data: { action: "click->note-tree#collapseAll" }) { "Collapse all" }
          end
        end

        if grouped[:ungrouped].any?
          tree = build_tree(grouped[:ungrouped])
          render_node(tree, depth: 0)
        end

        prefix_result[:items].each do |item|
          case item[:type]
          when :domain
            render_domain_group(item[:domain], item[:notes])
          when :prefix
            render_prefix_group(item[:prefix], item[:domains])
          end
        end
      end
    end

    private

    def group_by_domain(notes)
      domains = {}
      ungrouped = []
      notes.each do |note|
        domain = note.dig("frontmatter", "domain").to_s.strip
        if domain.empty?
          ungrouped << note
        else
          (domains[domain] ||= []) << note
        end
      end
      { domains: domains, ungrouped: ungrouped }
    end

    def group_domains_by_prefix(domains)
      by_prefix = {}
      domains.each do |domain, notes|
        prefix = domain.split("-", 2).first
        (by_prefix[prefix] ||= {})[domain] = notes
      end

      items = []
      by_prefix.each do |prefix, domain_map|
        if domain_map.size >= MIN_PREFIX_GROUP
          items << { type: :prefix, prefix: prefix, domains: domain_map, sort_key: prefix }
        else
          domain_map.each do |domain, notes|
            items << { type: :domain, domain: domain, notes: notes, sort_key: domain }
          end
        end
      end
      items.sort_by! { |i| -(i[:type] == :prefix ? i[:domains].values.sum(&:size) : i[:notes].size) }
      { items: items }
    end

    def render_prefix_group(prefix, domain_map)
      total = domain_map.values.sum(&:size)
      label = prefix.tr("-", " ")

      div(data: { controller: "folder-toggle" }, class: "block mt-1") do
        div(
          class: DOMAIN_ROW,
          data: { action: "click->folder-toggle#toggle" }
        ) do
          span(class: DOMAIN_CHEV, data: { folder_toggle_target: "chevron" }) { "▾" }
          span { label }
          span(class: DOMAIN_COUNT) { total.to_s }
        end
        div(data: { folder_toggle_target: "children" }, class: "#{CHILD_WRAP} hidden") do
          domain_map.sort_by { |_, notes| -notes.size }.each do |domain, notes|
            sub_label = domain.delete_prefix("#{prefix}-")
            render_sub_domain_group(sub_label, notes)
          end
        end
      end
    end

    def render_sub_domain_group(label, notes)
      tree = build_tree(notes)
      div(data: { controller: "folder-toggle" }, class: "block #{SUB_DOMAIN_WRAP}") do
        div(
          class: DOMAIN_ROW,
          data: { action: "click->folder-toggle#toggle" }
        ) do
          span(class: DOMAIN_CHEV, data: { folder_toggle_target: "chevron" }) { "▾" }
          span { label.tr("-", " ") }
          span(class: DOMAIN_COUNT) { notes.size.to_s }
        end
        div(data: { folder_toggle_target: "children" }, class: "#{CHILD_WRAP} hidden") do
          render_node(tree, depth: 2)
        end
      end
    end

    def render_domain_group(domain, notes)
      tree = build_tree(notes)
      label = domain.tr("-", " ")
      div(data: { controller: "folder-toggle" }, class: "block mt-1") do
        div(
          class: DOMAIN_ROW,
          data: { action: "click->folder-toggle#toggle" }
        ) do
          span(class: DOMAIN_CHEV, data: { folder_toggle_target: "chevron" }) { "▾" }
          span { label }
          span(class: DOMAIN_COUNT) { notes.size.to_s }
        end
        div(data: { folder_toggle_target: "children" }, class: "#{CHILD_WRAP} hidden") do
          render_node(tree, depth: 1)
        end
      end
    end

    # Tree node shape: { folders: { name => node }, notes: [note,...] }
    def build_tree(notes)
      root = { folders: {}, notes: [] }
      notes.each do |note|
        segments = path_segments(note)
        cursor = root
        segments.each do |seg|
          cursor[:folders][seg] ||= { folders: {}, notes: [] }
          cursor = cursor[:folders][seg]
        end
        cursor[:notes] << note
      end
      root
    end

    # Defense-in-depth: drop ".." segments so a malicious frontmatter
    # path like "docs/../etc/" cannot render a ".." folder. Bird never
    # resolves these as filesystem paths, but normalize anyway. Delegated
    # to Notes::NotePath so the search panel breadcrumb stays in sync.
    def path_segments(note)
      Notes::NotePath.segments(note)
    end

    def render_node(node, depth:)
      node[:folders].keys.sort.each do |name|
        render_folder(name, node[:folders][name], depth: depth)
      end
      sorted_notes(node[:notes]).each do |note|
        render_note_row(note, depth: depth)
      end
    end

    def sorted_notes(notes)
      notes.sort_by { |n| n["title"].to_s.downcase }
    end

    def count_notes(node)
      node[:notes].size + node[:folders].values.sum { |child| count_notes(child) }
    end

    def render_folder(name, child_node, depth:)
      div(
        data:  { controller: "folder-toggle" },
        class: "block"
      ) do
        div(
          class: "#{FOLDER_ROW} #{depth_class(depth)}",
          data:  { action: "click->folder-toggle#toggle" }
        ) do
          span(class: FOLDER_CHEV, data: { folder_toggle_target: "chevron" }) { "▾" }
          span { name }
          span(class: DOMAIN_COUNT) { count_notes(child_node).to_s }
        end
        div(
          data:  { folder_toggle_target: "children" },
          class: CHILD_WRAP
        ) do
          render_node(child_node, depth: depth + 1)
        end
      end
    end

    def render_note_row(note, depth:)
      id    = note["id"]
      title = note["title"].to_s
      note_domain = note.dig("frontmatter", "domain").to_s.strip
      type  = (note["frontmatter"] || {})["type"]
      div(
        class: "#{ROW} #{depth_class(depth)}",
        data:  { controller: "dialog active-row", note_id: id }
      ) do
        a(
          href:  "/notes/#{id}",
          class: ANCHOR,
          title: title,
          data:  { depth: depth.to_s, turbo_frame: "note-pane", action: "click->active-row#mark" }
        ) do
          span(class: "truncate") { plain title }
          if type && !type.to_s.empty?
            span(class: BADGE) { type.to_s }
          end
        end
        render_domain_picker(id, note_domain)
        button(
          type:       "button",
          class:      DELETE_BTN,
          "aria-label": "Delete note",
          data:       { note_id: id, action: "click->dialog#open" }
        ) do
          raw(<<~SVG.html_safe)
            <svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" fill="none" viewBox="0 0 24 24" stroke="currentColor" stroke-width="1.5" aria-hidden="true">
              <path stroke-linecap="round" stroke-linejoin="round" d="m14.74 9-.346 9m-4.788 0L9.26 9m9.968-3.21c.342.052.682.107 1.022.166m-1.022-.165L18.16 19.673a2.25 2.25 0 0 1-2.244 2.077H8.084a2.25 2.25 0 0 1-2.244-2.077L4.772 5.79m14.456 0a48.108 48.108 0 0 0-3.478-.397m-12 .562c.34-.059.68-.114 1.022-.165m0 0a48.11 48.11 0 0 1 3.478-.397m7.5 0v-.916c0-1.18-.91-2.164-2.09-2.201a51.964 51.964 0 0 0-3.32 0c-1.18.037-2.09 1.022-2.09 2.201v.916m7.5 0a48.667 48.667 0 0 0-7.5 0" />
            </svg>
          SVG
        end
        render_delete_dialog(note)
      end
    end

    def render_domain_picker(note_id, current_domain)
      return if all_domains.empty? && current_domain.blank?

      div(
        class: MOVE_BTN,
        data: {
          controller: "domain-picker",
          domain_picker_note_id_value: note_id,
          domain_picker_current_value: current_domain.to_s,
          domain_picker_domains_value: all_domains.to_json
        }
      ) do
        button(
          type: "button",
          "aria-label": "Move to domain",
          data: { action: "click->domain-picker#toggle" }
        ) do
          raw(<<~SVG.html_safe)
            <svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" fill="none" viewBox="0 0 24 24" stroke="currentColor" stroke-width="1.5" aria-hidden="true">
              <path stroke-linecap="round" stroke-linejoin="round" d="M3.75 9.776c.112-.017.227-.026.344-.026h15.812c.117 0 .232.009.344.026m-16.5 0a2.25 2.25 0 0 0-1.883 2.542l.857 6a2.25 2.25 0 0 0 2.227 1.932H19.05a2.25 2.25 0 0 0 2.227-1.932l.857-6a2.25 2.25 0 0 0-1.883-2.542m-16.5 0V6.228c0-1.168.896-2.13 2.062-2.228h4.114c.518 0 1.016.19 1.403.539l1.547 1.394a2.066 2.066 0 0 0 1.403.539h4.221A2.25 2.25 0 0 1 20.25 8.55v1.226" />
            </svg>
          SVG
        end
      end
    end

    def render_delete_dialog(note)
      render Notes::DeleteNoteDialogComponent.new(note: note, project_id: @project_id)
    end

    def all_domains
      @all_domains ||= @notes
        .map { |n| n.dig("frontmatter", "domain").to_s.strip }
        .reject(&:empty?)
        .uniq
        .sort
    end

    def depth_class(depth)
      DEPTH_CLASSES.fetch([ depth, MAX_DEPTH ].min)
    end
  end
end
