# frozen_string_literal: true

module Tabs
  # The contents of <turbo-frame id="search-results"> — the container
  # element + its body (initial hint, "no matches", result rows, or the
  # unavailable alert).
  #
  # Mounted in two places:
  #   1. Inline inside SearchPanelComponent on the page-level render (so the
  #      panel works without JS — full page reload via the form's GET submit).
  #   2. As the frame-isolated response from ProjectsController#show when the
  #      Turbo-Frame: search-results header is set (typeahead Stimulus swap).
  class SearchResultsFrameComponent < ApplicationView
    FRAME_ID         = "search-results"
    NOTE_PANE_FRAME  = "note-pane"

    RESULTS_LIST     = "flex flex-col gap-0.5"
    RESULT_ROW       = "py-3.5 px-3 -mx-3 rounded-lg border-l-2 border-transparent transition-all duration-150 hover:bg-foreground/[0.03]"
    RESULT_ROW_ACTIVE = "border-accent bg-foreground/[0.03]"
    RESULT_HEADER    = "flex items-baseline justify-between gap-4"
    RESULT_TITLE     = "text-sm font-medium text-foreground hover:text-accent transition-colors leading-snug"
    RESULT_SCORE     = "flex-shrink-0 font-mono text-[10px] tracking-wider text-foreground/25 tabular-nums"
    RESULT_SNIPPET   = "mt-1.5 text-xs text-foreground/50 leading-relaxed line-clamp-2"
    BREADCRUMB_CLASS = "block text-[9px] uppercase tracking-[0.16em] text-foreground/30 mb-1 font-mono"
    ALERT_WRAP       = "border-l-4 border-accent bg-foreground/5 px-6 py-4 text-sm text-foreground rounded-r-lg"
    EMPTY_WRAP       = "py-16 text-center"
    EMPTY_ICON       = "text-foreground/15 mx-auto mb-4"
    EMPTY_HEAD       = "text-lg font-medium text-foreground/40 tracking-tight"
    EMPTY_SUB        = "mt-2 text-xs text-foreground/30"
    HINT_WRAP        = "py-16 text-center"
    HINT_ICON        = "text-foreground/12 mx-auto mb-4"
    HINT_HEAD        = "text-lg font-medium text-foreground/35 tracking-tight"
    HINT_SUB         = "mt-2 text-xs text-foreground/30 font-light"

    MARK_RE = /<mark>(.*?)<\/mark>/m

    # eager_src defaults to false: when the controller renders this component
    # directly (frame-isolated response), the frame must NOT carry a src or
    # Turbo will loop fetching itself. When mounted inline by the search
    # panel on a fresh page load, eager_src: true seeds an initial fetch so
    # browser back / refresh / direct deep-links repopulate the frame.
    def initialize(project_id:, query:, results:, unavailable:, note_paths: {}, eager_src: false, active_note_id: nil, entity_type_label: nil, domain_label: nil)
      @project_id        = project_id
      @query             = query.to_s
      @results           = results || []
      @unavailable       = unavailable
      @note_paths        = note_paths || {}
      @eager_src         = eager_src
      @active_note_id    = active_note_id.to_s
      @entity_type_label = entity_type_label
      @domain_label      = domain_label
    end

    def view_template
      attrs = { id: FRAME_ID }
      attrs[:src] = frame_src if @eager_src && frame_src
      turbo_frame(**attrs) do
        if @unavailable
          render_unavailable
        elsif @entity_type_label && @results.any?
          render_facet_results(@entity_type_label)
        elsif @domain_label && @results.any?
          render_facet_results(@domain_label)
        elsif @query.strip.empty? && @entity_type_label.nil? && @domain_label.nil?
          render_initial_hint
        elsif @results.empty?
          render_no_matches
        else
          render_results
        end
      end
    end

    private

    # Eager-load src for the search-results frame on direct page load.
    # Returns nil for blank queries so the frame's src attribute is omitted
    # entirely (no fetch on first paint).
    def frame_src
      return nil if @query.strip.empty?
      "/projects/#{ERB::Util.url_encode(@project_id.to_s)}?tab=search&q=#{ERB::Util.url_encode(@query)}"
    end

    def render_initial_hint
      div(class: HINT_WRAP) do
        p(class: HINT_HEAD) { whitespace }
      end
    end

    def render_no_matches
      div(class: EMPTY_WRAP) do
        svg(
          class: EMPTY_ICON, xmlns: "http://www.w3.org/2000/svg",
          width: "32", height: "32", viewBox: "0 0 24 24",
          fill: "none", stroke: "currentColor", stroke_width: "1.5",
          stroke_linecap: "round", stroke_linejoin: "round"
        ) do |s|
          s.circle(cx: "12", cy: "12", r: "10")
          s.line(x1: "8", y1: "15", x2: "16", y2: "15")
          s.line(x1: "9", y1: "9", x2: "9.01", y2: "9")
          s.line(x1: "15", y1: "9", x2: "15.01", y2: "9")
        end
        p(class: EMPTY_HEAD) { plain("No matches found") }
        p(class: EMPTY_SUB)  { plain("Try different keywords or check your spelling") }
      end
    end

    def render_unavailable
      div(role: "alert", class: ALERT_WRAP) { plain("Search unavailable — Brain is currently down. Try again later.") }
    end

    def render_facet_results(_label)
      div(class: RESULTS_LIST) do
        @results.each { |result| render_result(result) }
      end
    end

    def render_results
      div(class: RESULTS_LIST) do
        @results.each { |result| render_result(result) }
      end
    end

    def render_result(result)
      note_id = result["note_id"].to_s
      return if note_id.empty?

      title   = result["title"].to_s
      score   = result["score"]
      snippet = result["snippet"].to_s
      path    = @note_paths[note_id].to_s
      active  = !@active_note_id.empty? && note_id == @active_note_id

      row_class = active ? "#{RESULT_ROW} #{RESULT_ROW_ACTIVE}" : RESULT_ROW
      div(data: { search_result: note_id }, class: row_class) do
        if @note_paths.key?(note_id) && !path.empty?
          span(class: BREADCRUMB_CLASS, data: { search_path: "" }) { plain(path) }
        end
        div(class: RESULT_HEADER) do
          a(
            href:  "/notes/#{note_id}",
            class: RESULT_TITLE,
            data:  { turbo_frame: NOTE_PANE_FRAME }
          ) { plain(title) }
          span(class: RESULT_SCORE) { plain(Kernel.format("%.3f", score)) } unless score.nil?
        end
        p(class: RESULT_SNIPPET) { render_snippet(snippet) }
      end
    end

    # Renders the snippet so that <mark>...</mark> remains live HTML while
    # everything else is escaped. Walks segments and emits real Phlex `mark`
    # tags — never `unsafe_raw`.
    def render_snippet(snippet)
      cursor = 0
      snippet.scan(MARK_RE) do
        match = Regexp.last_match
        emit_text(snippet[cursor...match.begin(0)])
        mark(class: "bg-accent/10 text-accent/80 not-italic rounded-sm px-0.5") { emit_text(match[1]) }
        cursor = match.end(0)
      end
      emit_text(snippet[cursor..])
    end

    def emit_text(text)
      return if text.nil? || text.empty?
      plain(text)
    end
  end
end
