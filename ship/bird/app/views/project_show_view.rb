# frozen_string_literal: true

class ProjectShowView < ApplicationView
  include SharedClasses

  DESCRIPTION   = "mt-2 text-sm text-foreground/50 max-w-2xl"
  HEADER_ROW    = "flex items-center justify-between gap-6"
  HEADER_LEFT   = "flex-1 min-w-0"
  ADD_DOC_BTN   = "inline-flex items-center justify-center bg-accent text-background font-medium px-4 py-2 rounded text-sm hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent/30 transition-colors"
  DELETE_BTN    = "inline-flex items-center justify-center border border-foreground/15 text-foreground/40 px-3 py-2 rounded text-sm hover:text-foreground/70 hover:bg-foreground/5 focus:outline-none focus:ring-2 focus:ring-foreground/20 transition-colors"
  TABS_WRAP     = "mt-8"
  # Two-column shell: narrow sidebar (left) + generous editor canvas (right).
  # Left is capped at 22rem so the search input + result list feel focused.
  # Right column is sticky so it stays visible while the left column scrolls.
  # top-14 = header height (py-4 top+bottom + single text line = 3.5rem).
  # max-h subtracts the same so the pane never overflows the viewport.
  SHELL_GRID    = "grid grid-cols-[minmax(0,22rem)_minmax(0,1fr)] gap-10 items-start"
  LEFT_COL      = "min-w-0"
  RIGHT_COL     = "min-w-0 border-l border-foreground/10 pl-8 pr-3 sticky top-14 max-h-[calc(100vh-3.5rem)] overflow-y-auto"

  def initialize(project:, active_tab: "source_docs", flash_alert: nil, flash_notice: nil,
                 notes: [], notes_unavailable: false,
                 search_query: "", search_results: [], search_unavailable: false,
                 graph_query: "", graph_results: [], graph_unavailable: false,
                 selected_note: nil, note_paths: {},
                 upload_batch_skips: nil,
                 mcp_servers: [], mcp_unavailable: false,
                 edges: [],
                 entity_type_filter: nil, domain_filter: nil,
                 ontologies: [], ontologies_unavailable: false,
                 selected_overlay: nil, applied_overlays: Set.new,
                 active_overlays: Set.new, active_entity_types: Set.new)
    @project            = project
    @active_tab         = active_tab
    @flash_alert        = flash_alert
    @flash_notice       = flash_notice
    @notes              = notes || []
    @notes_unavailable  = notes_unavailable
    @search_query       = search_query.to_s
    @search_results     = search_results || []
    @search_unavailable = search_unavailable
    @graph_query        = graph_query.to_s
    @graph_results      = graph_results || []
    @graph_unavailable  = graph_unavailable
    @selected_note      = selected_note
    @note_paths         = note_paths || {}
    @upload_batch_skips = upload_batch_skips
    @mcp_servers        = mcp_servers || []
    @mcp_unavailable    = mcp_unavailable
    @edges                  = edges || []
    @entity_type_filter     = entity_type_filter
    @domain_filter          = domain_filter
    @ontologies             = ontologies || []
    @ontologies_unavailable = ontologies_unavailable
    @selected_overlay       = selected_overlay
    @applied_overlays       = applied_overlays || Set.new
    @active_overlays        = active_overlays || Set.new
    @active_entity_types    = active_entity_types || Set.new
  end

  def view_template
    div(class: PAGE_CONTAINER, data: { controller: "tabs dialog upload-dialog" }) do
      render_flashes
      render_upload_batch_banner
      render_header
      render_tabs
      render DeleteProjectDialogComponent.new(project: @project)
      render UploadNotesDialogComponent.new(
        project: @project,
        ontologies: @ontologies,
        active_overlays: @active_overlays
      )
    end
  end

  private

  def render_flashes
    if @flash_notice
      div(id: "flash-notice", class: FLASH_NOTICE, role: "status") { @flash_notice }
    end
    if @flash_alert
      div(id: "flash-alert", class: FLASH_ALERT, role: "alert") { @flash_alert }
    end
  end

  # TODO: designer pass over skipped-files banner styling, copy, dismiss UX
  def render_upload_batch_banner
    return unless @upload_batch_skips&.any?

    total_skipped = @upload_batch_skips.values.sum
    file_word = total_skipped == 1 ? "file" : "files"
    reasons = @upload_batch_skips.map do |reason, count|
      "#{count} #{humanize_skip_reason(reason.to_s)}"
    end.join(", ")

    div(id: "upload-batch-banner", class: "mb-4 flex items-center justify-between gap-4 rounded border border-foreground/15 border-l-4 border-l-amber-500 bg-foreground/5 px-4 py-3 text-sm text-foreground", role: "status") do
      div(class: "flex items-center gap-3") do
        # Warning icon
        span(class: "shrink-0 text-amber-500", "aria-hidden": "true") do
          raw(<<~SVG.html_safe)
            <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" fill="none" viewBox="0 0 24 24" stroke="currentColor" stroke-width="2" aria-hidden="true">
              <path stroke-linecap="round" stroke-linejoin="round" d="M12 9v3.75m-9.303 3.376c-.866 1.5.217 3.374 1.948 3.374h14.71c1.73 0 2.813-1.874 1.948-3.374L13.949 3.378c-.866-1.5-3.032-1.5-3.898 0L2.697 16.126ZM12 15.75h.007v.008H12v-.008Z" />
            </svg>
          SVG
        end
        span { "#{total_skipped} #{file_word} skipped (#{reasons})" }
      end
      a(href: project_path(@project["id"]), class: "shrink-0 text-muted hover:text-foreground underline underline-offset-2 focus:outline-none") { "Dismiss" }
    end
  end

  SKIP_REASON_LABELS = {
    "file too large"        => "too large",
    "binary content"        => "binary",
    "extension not allowed" => "extension not allowed",
    "hidden file"           => "hidden file",
    "duplicate content_hash" => "duplicate"
  }.freeze

  def humanize_skip_reason(reason)
    SKIP_REASON_LABELS.fetch(reason) do
      Rails.logger.warn("[ProjectShowView] Unknown skip reason: #{reason.inspect}")
      reason
    end
  end

  def render_header
    div(class: HEADER_ROW) do
      div(class: HEADER_LEFT) do
        p(class: EYEBROW) { "PROJECT" }
        h1(class: HEADING) { @project["name"] }
        if @project["description"] && !@project["description"].to_s.empty?
          p(class: DESCRIPTION) { @project["description"] }
        end
      end
      render_actions
    end
  end

  def render_actions
    div(class: ACTIONS_WRAP, data: { controller: "dropdown" }) do
      button(
        type:  "button",
        class: DELETE_BTN,
        data:  { action: "click->dialog#open" }
      ) { "Delete project" }
      button(
        type:  "button",
        class: ADD_DOC_BTN,
        data:  { action: "click->upload-dialog#open" }
      ) { "+ Add document" }
    end
  end

  NON_GRAPH_TABS = "notes source_docs search overlays mcp mcp_logs"

  def render_tabs
    div(class: TABS_WRAP) do
      render ProjectTabBarComponent.new(project_id: @project["id"], active_tab: @active_tab)

      div(
        class: "py-10#{@active_tab == 'graph' ? '' : ' hidden'}",
        data: { tab_panel: "graph" }
      ) do
        render Tabs::GraphDetailComponent.new(notes: @notes, edges: @edges)
      end

      div(
        class: "#{SHELL_GRID}#{@active_tab == 'graph' ? ' hidden' : ''}",
        data: { tab_panel: NON_GRAPH_TABS }
      ) do
        div(class: LEFT_COL) { render_panels }
        render_right_column
      end
    end
  end

  def render_right_column
    # Shared notes/search/source_docs pane.
    notes_search_active = %w[notes source_docs search].include?(@active_tab)
    div(
      class: right_pane_class(active: notes_search_active),
      data:  { tab_panel: "notes source_docs search", right_pane: "" }
    ) do
      div(data: { shared_note_pane: "" }) do
        render Notes::NotePaneComponent.new(
          note: @selected_note,
          overlays: overlays_for_selected,
          edges: @edges,
          all_notes: @notes
        )
      end
    end

    # Overlays schema pane.
    div(
      class: right_pane_class(active: @active_tab == "overlays"),
      data:  { tab_panel: "overlays", right_pane: "" }
    ) do
      turbo_frame(id: "overlay-schema") do
        overlay_to_show = @selected_overlay || @ontologies&.first
        if overlay_to_show
          render Tabs::OverlaySchemaComponent.new(ontology: overlay_to_show)
        else
          div(class: "py-16 text-center") do
            p(class: "text-sm font-medium text-foreground/20") { "←" }
            p(class: "mt-1.5 text-xs text-foreground/25") { "Select an overlay to view its schema." }
          end
        end
      end
    end

    # MCP server detail pane.
    div(
      class: right_pane_class(active: @active_tab == "mcp"),
      data:  { tab_panel: "mcp", right_pane: "" }
    ) do
      # Always show placeholder — turbo-frame target for row clicks.
      turbo_frame(id: "mcp-server-detail") do
        div(class: "py-24 text-center") do
          p(class: "text-5xl font-light text-foreground/20") { "←" }
          p(class: "mt-4 text-sm text-foreground/40") { "Select a server to configure." }
        end
      end
    end

    # MCP log detail pane (initially empty).
    div(
      class: right_pane_class(active: @active_tab == "mcp_logs"),
      data:  { tab_panel: "mcp_logs", right_pane: "" }
    ) do
      turbo_frame(id: "mcp-log-detail") do
        div(class: "py-24 text-center") do
          p(class: "text-5xl font-light text-foreground/20") { "←" }
          p(class: "mt-4 text-sm text-foreground/40") { "Select a log entry to inspect." }
        end
      end
    end
  end

  def right_pane_class(active:)
    "#{RIGHT_COL}#{active ? '' : ' hidden'}"
  end

  def render_panels
    render Tabs::NotesPanelComponent.new(
      active:      @active_tab == "notes",
      project_id:  @project["id"],
      notes:       non_source_notes,
      unavailable: @notes_unavailable
    )
    render Tabs::SourceDocsPanelComponent.new(
      active:      @active_tab == "source_docs",
      project_id:  @project["id"],
      notes:       source_doc_notes,
      unavailable: @notes_unavailable
    )
    render Tabs::SearchPanelComponent.new(
      active:              @active_tab == "search",
      project_id:          @project["id"],
      query:               @search_query,
      results:             @search_results,
      unavailable:         @search_unavailable,
      note_paths:          @note_paths,
      active_note_id:      @selected_note&.dig("id"),
      notes:               @notes,
      entity_type_filter:  @entity_type_filter,
      domain_filter:       @domain_filter,
      active_entity_types: @active_entity_types
    )
    render Tabs::OverlaysPanelComponent.new(
      active:            @active_tab == "overlays",
      project:           @project,
      ontologies:        @ontologies,
      unavailable:       @ontologies_unavailable,
      applied_overlays:  @applied_overlays,
      active_overlays:   @active_overlays
    )
    render Tabs::McpPanelComponent.new(
      active:      @active_tab == "mcp",
      project_id:  @project["id"],
      servers:     @mcp_servers,
      unavailable: @mcp_unavailable
    )
    render Tabs::McpLogsPanelComponent.new(
      active:     @active_tab == "mcp_logs",
      project_id: @project["id"]
    )
  end

  def source_doc_notes
    @source_doc_notes ||= @notes.select { |n| n["type"] == Ontology::PAGE }
  end

  def non_source_notes
    @non_source_notes ||= @notes.reject { |n| n["type"] == Ontology::PAGE }
  end

  def overlays_for_selected
    return [] unless @selected_note
    note_id = @selected_note["id"]
    return [] if note_id.nil?

    matched = @notes.select do |n|
      n["type"] == Ontology::CONCEPT_NOTE &&
        n.dig("frontmatter", "sourceNote") == note_id
    end
    return matched if matched.any?
    @notes.select { |n| n["type"] == Ontology::CONCEPT_NOTE }
  end
end
